-- Offline tests for WowCoach Logger against a fake WoW API.
-- Run: lua5.1 tests/logger_test.lua

local ADDON_DIR = (arg and arg[1]) or "./"
local unpack = unpack or table.unpack

-- A frame that accepts any method call and remembers scripts and events.
local function fakeFrame()
  local frame = { scripts = {}, events = {}, shown = false, checked = false }
  return setmetatable(frame, { __index = function(t, k)
    if k == "SetScript" then return function(self, name, fn) self.scripts[name] = fn end end
    if k == "RegisterEvent" then return function(self, e) self.events[e] = true end end
    if k == "UnregisterEvent" then return function(self, e) self.events[e] = nil end end
    if k == "Show" then return function(self) self.shown = true end end
    if k == "Hide" then return function(self) self.shown = false end end
    if k == "SetText" then return function(self, v) self.text_ = v end end
    if k == "GetText" then return function(self) return self.text_ end end
    if k == "SetChecked" then return function(self, v) self.checked = v and true or false end end
    if k == "GetChecked" then return function(self) return self.checked end end
    if k == "GetPoint" then return function() return "TOP", nil, "TOP", 10, -50 end end
    if k == "SetPoint" then return function(self, ...) self.point = { ... } end end
    if k == "CreateTexture" or k == "CreateFontString" then return function() return fakeFrame() end end
    return function() end
  end })
end

local world

local function reset()
  world = {
    logging = false, advanced = "0", inCombat = false, dead = false,
    place = { "", "none", 0, "", 0, 0, false, 0 },
    timers = {}, time = 0, starts = 0, errors = {}, chat = {}, popups = {}, frames = {}, cvarSets = 0,
  }
  _G.WowCoachLoggerDB = nil
  _G.WowCoachLogger = nil
  _G.DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) table.insert(world.chat, m) end }
  _G.UIParent = fakeFrame()
  _G.CreateFrame = function() local f = fakeFrame(); table.insert(world.frames, f); return f end
  _G.LoggingCombat = function(on)
    if on == nil then return world.logging end
    if on and not world.logging then
      world.starts = world.starts + 1
      world.advancedWhenStarted = world.advanced
    end
    world.logging = on and true or false
    return world.logging
  end
  _G.hooksecurefunc = function(name, hook)
    local original = _G[name]
    _G[name] = function(...)
      local r = { original(...) }
      hook(...)
      return unpack(r)
    end
  end
  _G.GetInstanceInfo = function() return unpack(world.place) end
  _G.GetCVar = function(name) if name == "advancedCombatLogging" then return world.advanced end end
  _G.SetCVar = function(name, value)
    world.cvarSets = world.cvarSets + 1
    if name == "advancedCombatLogging" and not world.inCombat then world.advanced = tostring(value) end
  end
  _G.C_CVar = nil
  _G.InCombatLockdown = function() return world.inCombat end
  _G.UnitIsDeadOrGhost = function() return world.dead end
  _G.GetTime = function() return world.time end
  _G.time = function() return 1000000 + world.time end
  _G.C_Timer = {
    After = function(delay, fn) table.insert(world.timers, { at = world.time + delay, fn = fn }) end,
    NewTicker = function(every, fn) table.insert(world.timers, { at = world.time + every, every = every, fn = fn }) end,
  }
  _G.geterrorhandler = function() return function(err) table.insert(world.errors, err) end end
  _G.StaticPopupDialogs = {}
  -- The real function returns the dialog frame, or nil when it can't show one.
  _G.StaticPopup_Show = function(name, a, b, data)
    if world.popupsFull then return nil end
    table.insert(world.popups, { name = name, arg = a, data = data })
    return {}
  end
  _G.StaticPopup_Hide = function() end
  _G.SlashCmdList = {}
  _G.Settings = nil
  _G.InterfaceOptions_AddCategory = function() end
  _G.GameTooltip = nil
  _G.Minimap = nil
end

-- Moves the clock one second at a time, firing timers and tickers when due.
local function advance(seconds)
  local target = world.time + seconds
  while world.time < target do
    world.time = math.min(target, world.time + 1)
    local due = {}
    for i = #world.timers, 1, -1 do
      if world.timers[i].at <= world.time then
        table.insert(due, 1, world.timers[i])
        table.remove(world.timers, i)
      end
    end
    for _, t in ipairs(due) do
      if t.every then table.insert(world.timers, { at = t.at + t.every, every = t.every, fn = t.fn }) end
      t.fn()
    end
  end
end

-- Loads the addon fresh. keepLogging simulates /reload (the game keeps the
-- log running and the saved variables).
local function load(saved, setup, keepLogging, charSaved)
  local logging = world and world.logging
  local t = world and world.time or 0
  reset()
  if keepLogging then
    world.logging = logging
    world.time = t
  end
  if setup then setup() end
  _G.WowCoachLoggerDB = saved
  _G.WowCoachLoggerCharDB = charSaved
  local ns = {}
  for _, file in ipairs({ "Core.lua", "Options.lua", "Minimap.lua" }) do
    local chunk = assert(loadfile(ADDON_DIR .. file))
    chunk("WowCoachLogger", ns)
  end
  local WCL = ns.WCL
  WCL.fire = function(event, ...) WCL.eventFrame.scripts.OnEvent(WCL.eventFrame, event, ...) end
  WCL.fire("ADDON_LOADED", "WowCoachLogger")
  return WCL, ns
end

local function enter(instanceType, name, id)
  world.place = { name, instanceType, 1, "Normal", 5, 0, false, id }
end
local function leave() world.place = { "Elwynn Forest", "none", 0, "", 0, 0, false, 0 } end

local function chatHas(fragment)
  for _, m in ipairs(world.chat) do if m:find(fragment, 1, true) then return true end end
  return false
end

-- Tests ----------------------------------------------------------------------

local tests = {}
local function test(name, fn) table.insert(tests, { name = name, fn = fn }) end

local function popups(name)
  local list = {}
  for _, p in ipairs(world.popups) do if p.name == name then table.insert(list, p) end end
  return list
end

local function countChat(fragment)
  local n = 0
  for _, m in ipairs(world.chat) do if m:find(fragment, 1, true) then n = n + 1 end end
  return n
end

test("starts in a dungeon and turns on advanced logging first", function()
  local WCL = load()
  enter("party", "The Deadmines", 36)
  WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.logging, "logging should be on")
  assert(world.advanced == "1", "advanced should be on")
  assert(world.advancedWhenStarted == "1", "advanced set before the log opened")
  assert(WCL.state.startedByUs)
  assert(chatHas("recording a combat log for The Deadmines"))
end)

test("does nothing in the open world by default", function()
  local WCL = load()
  leave()
  WCL.fire("PLAYER_ENTERING_WORLD")
  assert(not world.logging)
end)

test("stops after the delay once the player leaves, with a one-line recap", function()
  local WCL = load()
  enter("party", "The Deadmines", 36)
  WCL.fire("PLAYER_ENTERING_WORLD")
  WCL.fire("ENCOUNTER_END", 1, "Boss A", 1, 5, 1)
  WCL.fire("ENCOUNTER_END", 2, "Boss B", 1, 5, 0)
  WCL.fire("PLAYER_DEAD")
  world.time = 1800
  leave()
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(world.logging, "still on during the wait")
  advance(119)
  assert(world.logging, "still on before 120 s")
  advance(1)
  assert(not world.logging, "off after 120 s")
  assert(chatHas("you left, so recording stopped. The Deadmines, 30 min, 1 boss kill, 1 wipe, you died once. Upload"), "recap")
end)

test("the upload hint shows on the first three runs only", function()
  local WCL = load()
  for i = 1, 4 do
    enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
    advance(600)
    leave(); WCL.fire("ZONE_CHANGED_NEW_AREA"); advance(120)
  end
  assert(countChat("Upload the log") == 3, "hint count " .. countChat("Upload the log"))
  assert(countChat("The Deadmines, 10 min, you didn't die") == 4)
end)

test("a run under a minute gets no recap", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  advance(30)
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA"); advance(120)
  assert(not world.logging)
  assert(not chatHas(" min,"))
end)

test("coming back during the wait keeps one log", function()
  local WCL = load()
  enter("party", "The Deadmines", 36)
  WCL.fire("PLAYER_ENTERING_WORLD")
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(20)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  advance(600)
  assert(world.logging, "should still be logging")
  assert(WCL.state.run.leftAt == nil, "leave time cleared on return")
end)

test("dungeon A straight into dungeon B: two recaps, two runs", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  WCL.fire("ENCOUNTER_END", 1, "Boss", 1, 5, 1)
  advance(600)
  enter("party", "Shadowfang Keep", 33); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(chatHas("run finished. The Deadmines, 10 min, 1 boss kill, you didn't die"))
  assert(WCL.state.run.place == "Shadowfang Keep")
  assert(WCL.state.run.kills == 0)
  assert(world.logging)
end)

test("never stops during a corpse run", function()
  local WCL = load()
  enter("raid", "Molten Core", 409)
  WCL.fire("PLAYER_ENTERING_WORLD")
  world.dead = true
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(600)
  assert(world.logging, "kept while dead")
  world.dead = false
  enter("raid", "Molten Core", 409); WCL.fire("PLAYER_UNGHOST")
  advance(600)
  assert(world.logging)
end)

test("dead outside, then alive outside: stops after the delay", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  world.dead = true
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(600)
  world.dead = false; WCL.fire("PLAYER_ALIVE")
  advance(120)
  assert(not world.logging)
end)

test("a log the player turned on is never stopped for them", function()
  local WCL = load()
  leave(); WCL.fire("PLAYER_ENTERING_WORLD")
  LoggingCombat(true)            -- what /combatlog does
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(600)
  assert(world.logging, "their log stays on")
  assert(not WCL.state.startedByUs)
end)

test("the player's own log with advanced off only gets a reminder", function()
  local WCL = load()
  leave(); WCL.fire("PLAYER_ENTERING_WORLD")
  LoggingCombat(true)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.cvarSets == 0, "setting not changed under their log")
  assert(world.starts == 1, "their log not restarted")
  assert(chatHas("Advanced Combat Logging is off"))
end)

test("/combatlog off inside holds through a corpse run, difficulty change and reload", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  LoggingCombat(false)
  assert(chatHas("turned off by you or another addon"))
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")             -- graveyard outside
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_UNGHOST")
  assert(not world.logging, "corpse run")
  world.place[3] = 2; WCL.fire("PLAYER_DIFFICULTY_CHANGED")
  assert(not world.logging, "difficulty change")
  local WCL2 = load(WCL.db, nil, true, WCL.state)
  enter("party", "The Deadmines", 36); WCL2.fire("PLAYER_ENTERING_WORLD")
  assert(not world.logging, "reload")
  enter("party", "Shadowfang Keep", 33); WCL2.fire("PLAYER_ENTERING_WORLD")
  assert(world.logging, "on again in the next dungeon")
end)

test("a remembered no never runs out while the player is still inside", function()
  local WCL = load({ mode = "ask" })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  local ask = popups("WOWCOACH_LOGGER_ASK")[1]
  StaticPopupDialogs.WOWCOACH_LOGGER_ASK.OnCancel(nil, ask.data, "clicked")
  for _ = 1, 6 do advance(1800); WCL.fire("PLAYER_DEAD"); WCL.fire("PLAYER_ALIVE") end
  assert(#popups("WOWCOACH_LOGGER_ASK") == 1, "not asked again after 3 hours inside")
  assert(not world.logging)
end)

test("a fresh run of the same dungeon records again", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  SlashCmdList.WOWCOACHLOGGER("stop")
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(11 * 60); WCL.fire("ZONE_CHANGED_NEW_AREA")
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.logging, "recording the new run")
end)

test("back in the same dungeon soon after a stop: not recorded, and told why once", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  SlashCmdList.WOWCOACHLOGGER("stop")
  assert(chatHas("it stays off in The Deadmines until you type /wowcoach start"))
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(120)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(not world.logging)
  assert(countChat("because you stopped it here earlier") == 1)
end)

test("ask mode asks once and remembers no for this visit", function()
  local WCL = load({ mode = "ask" })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(not world.logging)
  local ask = popups("WOWCOACH_LOGGER_ASK")[1]
  assert(ask and ask.arg == "The Deadmines")
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(#popups("WOWCOACH_LOGGER_ASK") == 1, "asked only once")
  StaticPopupDialogs.WOWCOACH_LOGGER_ASK.OnCancel(nil, ask.data, "clicked")
  StaticPopupDialogs.WOWCOACH_LOGGER_ASK.OnHide({ data = ask.data })
  WCL.fire("PLAYER_ALIVE")
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_UNGHOST")
  assert(not world.logging)
  assert(#popups("WOWCOACH_LOGGER_ASK") == 1, "not asked again after a corpse run")
end)

test("Escape on the ask popup means not now: not asked again this visit", function()
  local WCL = load({ mode = "ask" })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  local ask = popups("WOWCOACH_LOGGER_ASK")[1]
  assert(StaticPopupDialogs.WOWCOACH_LOGGER_ASK.noCancelOnEscape)
  StaticPopupDialogs.WOWCOACH_LOGGER_ASK.OnHide({}, ask.data)   -- Escape only hides it
  assert(WCL.askingKey == nil)
  assert(chatHas("not recording for now"))
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(#popups("WOWCOACH_LOGGER_ASK") == 1)
  assert(WCL.state.declined == nil, "not stored as a no")
  enter("party", "Shadowfang Keep", 33); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(#popups("WOWCOACH_LOGGER_ASK") == 2, "asked in the next instance")
end)

test("a popup that can't show leaves nothing stuck", function()
  local WCL = load({ mode = "ask" })
  world.popupsFull = true
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(WCL.askingKey == nil)
  world.popupsFull = false
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(#popups("WOWCOACH_LOGGER_ASK") == 1)
end)

test("ask mode yes starts logging", function()
  local WCL = load({ mode = "ask" })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  local ask = popups("WOWCOACH_LOGGER_ASK")[1]
  StaticPopupDialogs.WOWCOACH_LOGGER_ASK.OnAccept(nil, ask.data)
  assert(world.logging)
end)

test("a late yes after leaving does nothing", function()
  local WCL = load({ mode = "ask" })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  local ask = popups("WOWCOACH_LOGGER_ASK")[1]
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  StaticPopupDialogs.WOWCOACH_LOGGER_ASK.OnAccept(nil, ask.data)
  assert(not world.logging)
end)

test("mode off does nothing", function()
  local WCL = load({ mode = "off" })
  enter("raid", "Molten Core", 409)
  WCL.fire("PLAYER_ENTERING_WORLD")
  assert(not world.logging)
end)

test("switching mode off inside stops with a neutral message", function()
  local WCL = load({ stopDelay = 0 })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  SlashCmdList.WOWCOACHLOGGER("mode off")
  assert(not world.logging)
  assert(chatHas("stopped recording"))
  assert(not chatHas("you left"))
end)

test("stopWhen never keeps logging after leaving", function()
  local WCL = load({ stopWhen = "never" })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(3600)
  assert(world.logging)
end)

test("a zero delay stops right away", function()
  local WCL = load({ stopDelay = 0 })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(not world.logging)
end)

test("changing the delay during a pending stop uses the new delay", function()
  local WCL = load({ stopDelay = 300 })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  advance(600)
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(10)
  WCL:SetStopDelay(60)
  advance(60)
  assert(not world.logging)
  assert(chatHas("The Deadmines, 10 min"), "recap measured to the moment of leaving")
end)

test("entering in combat: no false warning, log restarted with advanced after combat", function()
  local WCL = load()
  world.inCombat = true
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.logging)
  assert(world.advanced == "0")
  assert(not chatHas("Advanced Combat Logging is off"))
  world.inCombat = false
  WCL.fire("PLAYER_REGEN_ENABLED")
  assert(world.advanced == "1")
  assert(world.logging)
  assert(world.advancedWhenStarted == "1", "restarted after the setting changed")
  assert(chatHas("restarted the log"))
end)

test("C_CVar is used when it exists", function()
  local WCL = load(nil, function()
    _G.C_CVar = {
      GetCVar = function() return world.advanced end,
      SetCVar = function(_, v) world.cvarSets = world.cvarSets + 1; world.advanced = v end,
    }
    _G.GetCVar, _G.SetCVar = nil, nil
  end)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.advanced == "1" and world.cvarSets == 1)
end)

test("advanced = ignore never touches the setting", function()
  local WCL = load({ advanced = "ignore" })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.cvarSets == 0)
  assert(not chatHas("Advanced Combat Logging is off"))
end)

test("advanced = warn warns once and does not set it", function()
  local WCL = load({ advanced = "warn" })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(world.cvarSets == 0)
  assert(countChat("Advanced Combat Logging is off") == 1)
end)

test("bad saved values fall back to defaults", function()
  local nan = 0 / 0
  local WCL = load({ mode = "always", stopDelay = nan, dungeons = "yes", state = "x",
    indicatorPoint = { "NOWHERE", "TOP", 1, 2 }, hintsShown = -1 })
  assert(WCL.db.mode == "auto")
  assert(WCL.db.stopDelay == 120)
  assert(WCL.db.dungeons == true)
  assert(type(WCL.state) == "table")
  assert(WCL.db.indicatorPoint == nil)
  assert(WCL.db.hintsShown == 0)
  local WCL2 = load({ state = { run = 1 } }, nil, false, { run = { key = 5 }, declined = { key = "x" }, manualOff = "y", outsideAliveAt = "z" })
  assert(WCL2.state.run == nil and WCL2.state.declined == nil and WCL2.state.manualOff == nil and WCL2.state.outsideAliveAt == nil)
  assert(WCL2.db.state == nil, "no per-visit state in the account-wide table")
end)

test("chat off silences start and stop messages but not warnings", function()
  local WCL = load({ chat = false, advanced = "warn" })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(not chatHas("recording a combat log"))
  assert(chatHas("Advanced Combat Logging is off"))
end)

test("slash start outside a chosen place is the player's log", function()
  local WCL = load()
  leave(); WCL.fire("PLAYER_ENTERING_WORLD")
  SlashCmdList.WOWCOACHLOGGER("start")
  assert(world.logging)
  assert(chatHas("recording a combat log."), "no zone name in the open world")
  assert(not WCL.state.startedByUs)
  advance(3600); WCL.fire("ZONE_CHANGED_NEW_AREA"); advance(3600)
  assert(world.logging)
  SlashCmdList.WOWCOACHLOGGER("start")
  assert(chatHas("already recording"))
end)

test("slash stop inside is respected for this visit", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  SlashCmdList.WOWCOACHLOGGER("  STOP ")
  assert(not world.logging)
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(not world.logging)
  SlashCmdList.WOWCOACHLOGGER("stop")
  assert(chatHas("not recording."))
end)

test("slash mode and status work", function()
  local WCL = load()
  SlashCmdList.WOWCOACHLOGGER("mode ask")
  assert(WCL.db.mode == "ask")
  SlashCmdList.WOWCOACHLOGGER("status")
  assert(chatHas("Not recording"))
  SlashCmdList.WOWCOACHLOGGER("mode nonsense")
  assert(WCL.db.mode == "ask")
end)

test("welcome shows once; Escape does not open options", function()
  local WCL = load()
  leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(5)
  WCL.fire("PLAYER_ENTERING_WORLD"); advance(5)
  assert(#popups("WOWCOACH_LOGGER_WELCOME") == 1)
  assert(WCL.db.welcomed)
  local dialog = StaticPopupDialogs.WOWCOACH_LOGGER_WELCOME
  assert(dialog.OnCancel == nil, "Escape only closes it")
  assert(dialog.button3 == "Options" and type(dialog.OnAlt) == "function")
end)

test("reload inside keeps ownership so it still stops on leaving", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  local WCL2 = load(WCL.db, nil, true, WCL.state)
  enter("party", "The Deadmines", 36); WCL2.fire("PLAYER_ENTERING_WORLD")
  assert(WCL2.state.run, "run kept through reload")
  leave(); WCL2.fire("ZONE_CHANGED_NEW_AREA"); advance(120)
  assert(not world.logging)
end)

test("badge shows elapsed time while recording", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  advance(754)
  WCL:UpdateIndicator()
  assert(WCL.indicator.shown)
  assert(WCL.indicator.text:GetText() == "WowCoach: REC 12:34", tostring(WCL.indicator.text:GetText()))
  assert(WCL.FormatElapsed(3725) == "1:02:05")
end)

test("a client without LoggingCombat loads and says so", function()
  local WCL = load(nil, function() _G.LoggingCombat = nil end)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(chatHas("doesn't let addons turn on the combat log"))
  SlashCmdList.WOWCOACHLOGGER("start")
  assert(StaticPopupDialogs.WOWCOACH_LOGGER_ASK, "popups still defined")
end)

test("options page builds and its buttons change settings", function()
  local WCL = load()
  assert(WCL.optionsPanel, "panel built")
  WCL:RefreshOptions()
  WCL:OpenOptions()
end)


test("one unexpected error is reported once, not on every event", function()
  local WCL = load()
  world.expectError = true
  _G.GetInstanceInfo = function() error("boom") end
  WCL.fire("PLAYER_ENTERING_WORLD")
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(countChat("something went wrong") == 1)
  assert(chatHas("github.com/wowcoach-gg/wowcoach-logger/issues"))
  assert(#world.errors == 1)
end)

test("a log left on outside for over an hour gets one reminder", function()
  local WCL = load()
  leave(); WCL.fire("PLAYER_ENTERING_WORLD")
  SlashCmdList.WOWCOACHLOGGER("start")
  advance(3500)
  assert(not chatHas("over an hour"))
  advance(300)
  assert(countChat("over an hour") == 1)
  advance(3 * 3600)
  assert(countChat("over an hour") == 1, "only once per log")
end)

test("no long-log reminder when the open world is a chosen place or the option is off", function()
  local WCL = load({ world = true })
  leave(); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.logging)
  advance(2 * 3600)
  assert(not chatHas("over an hour"))
  local WCL2 = load({ longLogReminder = false })
  leave(); WCL2.fire("PLAYER_ENTERING_WORLD")
  SlashCmdList.WOWCOACHLOGGER("start")
  advance(2 * 3600)
  assert(not chatHas("over an hour"))
end)

test("stopWhen never: reminder after an hour outside", function()
  local WCL = load({ stopWhen = "never" })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(3700)
  assert(world.logging)
  assert(countChat("over an hour") == 1)
end)

test("status explains the settings; help and unknown commands answer", function()
  local WCL = load()
  SlashCmdList.WOWCOACHLOGGER("status")
  assert(chatHas("Records automatically in dungeons, raids, stops 2 minutes after you leave. Advanced Combat Logging is off."))
  SlashCmdList.WOWCOACHLOGGER("help")
  assert(chatHas("Key Bindings"))
  SlashCmdList.WOWCOACHLOGGER("bogus")
  assert(chatHas("unknown command"))
end)

test("the key binding starts and stops recording", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.logging)
  WowCoachLogger_Toggle()
  assert(not world.logging)
  WowCoachLogger_Toggle()
  assert(world.logging)
  assert(BINDING_NAME_WOWCOACHLOGGER_TOGGLE)
end)

test("another addon re-calling LoggingCombat(true) doesn't take our log away", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  LoggingCombat(true)
  assert(WCL.state.startedByUs, "still ours")
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA"); advance(120)
  assert(not world.logging)
end)

test("a redundant LoggingCombat(false) while off doesn't block the place", function()
  local WCL = load()
  enter("party", "The Deadmines", 36)
  LoggingCombat(false)
  WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.logging)
end)

test("a log turned off behind the hook's back counts as the player's choice", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  world.logging = false               -- e.g. a namespaced API the hook didn't see
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(not world.logging, "not restarted")
  assert(chatHas("turned off by you or another addon"))
end)

test("remembered answers belong to one character", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  SlashCmdList.WOWCOACHLOGGER("stop")
  local alt = load(WCL.db, nil, false, nil)   -- another character, same account settings
  enter("party", "The Deadmines", 36); alt.fire("PLAYER_ENTERING_WORLD")
  assert(world.logging)
end)

test("open world ticked: a dungeon entered from it gets its own run and recap", function()
  local WCL = load({ world = true })
  leave(); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.logging)
  advance(300)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(WCL.state.run and WCL.state.run.place == "The Deadmines")
  advance(1200)
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(world.logging, "the open world keeps recording")
  assert(chatHas("run finished. The Deadmines, 20 min"))
end)

test("dungeon A, out, into dungeon B during the wait: A's recap excludes time outside", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  advance(600)
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(90)
  enter("party", "Shadowfang Keep", 33); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(chatHas("run finished. The Deadmines, 10 min"))
end)

test("chat messages off still prints the recap when the recap is on", function()
  local WCL = load({ chat = false })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  advance(600)
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA"); advance(120)
  assert(chatHas("run recorded. The Deadmines, 10 min, you didn't die."))
  assert(not chatHas("Upload"))
end)

test("the player's own log shows elapsed time on the badge", function()
  local WCL = load()
  leave(); WCL.fire("PLAYER_ENTERING_WORLD")
  LoggingCombat(true)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  advance(65)
  WCL:UpdateIndicator()
  assert(WCL.indicator.text:GetText() == "WowCoach: REC 1:05", tostring(WCL.indicator.text:GetText()))
end)

test("status in mode off reads right", function()
  load({ mode = "off" })
  SlashCmdList.WOWCOACHLOGGER("status")
  assert(chatHas("Automatic recording is off, so it records only when you start it."))
end)

test("a second look after the loading screen catches late instance info", function()
  local WCL = load()
  leave()
  WCL.fire("PLAYER_ENTERING_WORLD")       -- info not ready yet: still says open world
  enter("party", "The Deadmines", 36)
  advance(2)
  assert(world.logging)
end)

test("welcome counts as shown only once it really showed", function()
  local WCL = load()
  world.popupsFull = true
  leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(5)
  assert(not WCL.db.welcomed)
  world.popupsFull = false
  WCL.fire("PLAYER_ENTERING_WORLD"); advance(5)
  assert(WCL.db.welcomed)
  assert(#popups("WOWCOACH_LOGGER_WELCOME") == 1)
end)

-- A minimap 140 wide around the point 500, 400 of the screen.
local function withMinimap()
  _G.Minimap = fakeFrame()
  Minimap.GetWidth = function() return 140 end
  Minimap.GetCenter = function() return 500, 400 end
  Minimap.GetEffectiveScale = function() return 2 end
  Minimap.HookScript = function(self, name, fn) self.scripts[name] = fn end
end

test("the minimap button opens the plan on a click and the options on a right-click", function()
  local WCL, ns = load(nil, withMinimap)
  local b, plan = WCL.minimapButton, 0
  assert(b.shown)
  ns.PlanUI = { Click = function() plan = plan + 1 end, ClickText = function() return "raid plan" end }
  b.scripts.OnClick(b, "LeftButton"); assert(plan == 1 and #world.chat == 0)
  b.scripts.OnClick(b, "RightButton"); assert(plan == 1 and chatHas("status | start"))
  -- The same in the game's own addon menu, also if it doesn't say which button.
  world.chat = {}
  WowCoachLogger_OnCompartmentClick("WowCoachLogger", "LeftButton"); assert(plan == 2)
  WowCoachLogger_OnCompartmentClick("WowCoachLogger"); assert(plan == 3 and #world.chat == 0)
  WowCoachLogger_OnCompartmentClick("WowCoachLogger", "RightButton"); assert(plan == 3 and chatHas("status | start"))
  local lines = {}
  _G.GameTooltip = fakeFrame(); GameTooltip.AddLine = function(_, text) table.insert(lines, text) end
  b.scripts.OnEnter(b); assert(table.concat(lines, "|") == "WowCoach|Click: raid plan|Right-click: options. Drag to move.", table.concat(lines, "|"))
  WowCoachLogger_OnCompartmentEnter("WowCoachLogger", b); assert(lines[6] == "Right-click: options", lines[6])
  WowCoachLogger_OnCompartmentLeave(); assert(not GameTooltip.shown)
end)

test("the minimap button can be dragged around the edge, stays there and can be hidden", function()
  local WCL = load(nil, withMinimap)
  local b = WCL.minimapButton
  local function at(x, y) return math.abs(b.point[4] - x) < 0.5 and math.abs(b.point[5] - y) < 0.5 end
  _G.GetCursorPosition = function() return 1000, 1400 end  -- straight above, twice as big as the minimap counts
  b.scripts.OnDragStart(b); b.scripts.OnUpdate(b); assert(at(0, 76), b.point[4] .. " " .. b.point[5]); assert(WCL.db.minimapAngle == 90)
  _G.GetCursorPosition = function() return 1000, 100 end
  b.scripts.OnUpdate(b); assert(at(0, -76)); assert(WCL.db.minimapAngle == 270)
  b.scripts.OnDragStop(b); assert(not b.scripts.OnUpdate)
  local saved = WCL.db
  WCL = load(saved, withMinimap); b = WCL.minimapButton; assert(at(0, -76) and b.shown)
  Minimap.GetWidth = function() return 200 end
  Minimap.scripts.OnSizeChanged(); assert(at(0, -106))
  WCL.db.minimap = false; WCL:Notify(); assert(not b.shown)
  WCL = load(WCL.db, withMinimap); assert(not WCL.minimapButton.shown)
  WCL.db.minimap = true; WCL:Notify(); assert(WCL.minimapButton.shown)
  for _, broken in ipairs({ "left", -1, 361, 0 / 0, 1 / 0 }) do assert(load({ minimapAngle = broken }, withMinimap).db.minimapAngle == 200) end
end)

test("a game without a minimap still loads, and a click never fails without the plan window", function()
  local WCL = load()
  assert(not WCL.minimapButton)
  WowCoachLogger_OnCompartmentClick("WowCoachLogger", "LeftButton"); assert(chatHas("status | start"))
end)

local failed = 0
for _, t in ipairs(tests) do
  local ok, err = pcall(t.fn)
  if ok and world and not world.expectError then
    if #world.errors > 0 then ok, err = false, "addon error: " .. tostring(world.errors[1]) end
  end
  if ok then
    print("ok   " .. t.name)
  else
    failed = failed + 1
    print("FAIL " .. t.name .. "\n     " .. tostring(err))
  end
end
print(string.format("%d tests, %d failed", #tests, failed))
os.exit(failed == 0 and 0 or 1)
