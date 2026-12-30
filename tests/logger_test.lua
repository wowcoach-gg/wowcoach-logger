-- Offline tests for WowCoach against a fake WoW API.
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
    if k == "SetEnabled" then return function(self, value) self.enabled = value end end
    if k == "SetHeight" then return function(self, value) self.height = value end end
    if k == "GetHeight" then return function(self) return self.height end end
    if k == "IsShown" then return function(self) return self.shown end end
    if k == "Show" then return function(self) self.shown = true end end
    if k == "Hide" then return function(self) self.shown = false end end
    if k == "SetShown" then return function(self, on) self.shown = on and true or false end end
    if k == "SetText" then return function(self, v) self.text_ = v end end
    if k == "GetStringWidth" then return function(self) return #self.text_ * 7 end end
    if k == "GetText" then return function(self) return self.text_ end end
    if k == "SetChecked" then return function(self, v) self.checked = v and true or false end end
    if k == "GetChecked" then return function(self) return self.checked end end
    if k == "GetPoint" then return function() return "TOP", nil, "TOP", 10, -50 end end
    if k == "SetPoint" then return function(self, ...) self.point = { ... } end end
    if k == "CreateTexture" or k == "CreateFontString" or k == "CreateLine" then return function() return fakeFrame() end end
    return function() end
  end })
end

local world

local function reset()
  world = {
    logging = false, advanced = "0", inCombat = false, dead = false,
    place = { "", "none", 0, "", 0, 0, false, 0 },
    timers = {}, time = 0, starts = 0, errors = {}, chat = {}, popups = {}, frames = {}, cvarSets = 0,
    calls = {}, refused = 0,
  }
  _G.WowCoachDB = nil
  _G.WowCoach = nil
  _G.DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) table.insert(world.chat, m) end }
  _G.UIParent = fakeFrame()
  _G.CreateFrame = function() local f = fakeFrame(); table.insert(world.frames, f); return f end
  -- Like the game: 5 calls per 10 seconds, questions included, then nil.
  _G.LoggingCombat = function(on)
    local recent = {}
    for _, at in ipairs(world.calls) do if world.time - at < 10 then table.insert(recent, at) end end
    world.calls = recent
    if #recent >= 5 then world.refused = world.refused + 1; return nil end
    table.insert(recent, world.time)
    if on == nil then return world.logging end
    if on == false and world.rejectStop then return world.logging end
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
  _G.WOW_PROJECT_MAINLINE, _G.WOW_PROJECT_ID, _G.GetDifficultyInfo, _G.LibStub, _G.issecretvalue = nil, nil, nil, nil, nil
  _G.InterfaceOptions_AddCategory = function() end
  _G.OneForAllMinimapCollectorBar = nil
  _G.GameTooltip = nil
  _G.Enum, _G.C_InputInterfaceStyle, _G.InputUtil = nil, nil, nil
  _G.GetMouseButtonClicked = nil
  _G.debugstack = nil
  _G.GetMinimapShape = nil
  _G.IsShiftKeyDown = nil
  _G.Minimap = setmetatable({
    GetWidth = function() return 140 end, GetHeight = function() return 140 end,
    GetCenter = function() return 500, 500 end, GetEffectiveScale = function() return 1 end,
  }, { __index = fakeFrame() })
end

-- Runs fn as if it was called from the given stack (innermost line first).
local OWN_LINES = "[Interface/AddOns/WowCoach/Core.lua]:700: in function <...>\n[C]: in function 'LoggingCombat'\n"
local function from(stack, fn)
  _G.debugstack = function() return OWN_LINES .. stack end
  fn()
  _G.debugstack = nil
end
local VIGIL = "[Interface/AddOns/Vigil/Vigil.lua]:1443: in function <...>\n"
local CHAT = "[Interface/AddOns/Blizzard_ChatFrameBase/Mainline/ChatFrame.lua]:5000: in function <...>\n"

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
  _G.WowCoachDB = saved
  _G.WowCoachCharDB = charSaved
  local ns = {}
  for _, file in ipairs({ "Core.lua", "Options.lua" }) do
    local chunk = assert(loadfile(ADDON_DIR .. file))
    chunk("WowCoach", ns)
  end
  local WCL = ns.WCL
  WCL.fire = function(event, ...) WCL.eventFrame.scripts.OnEvent(WCL.eventFrame, event, ...) end
  WCL.fire("ADDON_LOADED", "WowCoach")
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
  assert(chatHas("you left, so recording stopped. The Deadmines, 30 min, 1 boss kill, 1 wipe, you died once."), "recap")
end)

test("Wetlands exit: a second zone change does not reset the two-minute timer", function()
  local WCL = load({ indicator = true })
  enter("party", "Excavation Site: Wetlands", 2998)
  WCL.fire("PLAYER_ENTERING_WORLD")
  advance(1611)
  leave()
  WCL.fire("PLAYER_ENTERING_WORLD")
  advance(97)
  world.place[1] = "Stranglethorn Vale"
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(7)
  assert(world.logging and WCL.stopPending)
  assert(chatHas("recording will stop in 2:00"))
  assert(WCL:StatusText():find("Stops in 0:16", 1, true))
  WCL:UpdateIndicatorText()
  assert(WCL.indicator.text.text_:find("0:16", 1, true))
  advance(15)
  assert(world.logging)
  advance(1)
  assert(not world.logging and not WCL.stopPending)
end)

test("recaps stay free of upload prompts", function()
  local WCL = load()
  for i = 1, 4 do
    enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
    advance(600)
    leave(); WCL.fire("ZONE_CHANGED_NEW_AREA"); advance(120)
  end
  assert(not chatHas("Upload") and not chatHas("wowcoach.gg"))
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
  local ask = popups("WOWCOACH_ASK")[1]
  StaticPopupDialogs.WOWCOACH_ASK.OnCancel(nil, ask.data, "clicked")
  for _ = 1, 6 do advance(1800); WCL.fire("PLAYER_DEAD"); WCL.fire("PLAYER_ALIVE") end
  assert(#popups("WOWCOACH_ASK") == 1, "not asked again after 3 hours inside")
  assert(not world.logging)
end)

test("a fresh run of the same dungeon records again", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  SlashCmdList.WOWCOACH("stop")
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(11 * 60); WCL.fire("ZONE_CHANGED_NEW_AREA")
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.logging, "recording the new run")
end)

test("back in the same dungeon soon after a stop: not recorded, and told why once", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  SlashCmdList.WOWCOACH("stop")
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
  local ask = popups("WOWCOACH_ASK")[1]
  assert(ask and ask.arg == "The Deadmines")
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(#popups("WOWCOACH_ASK") == 1, "asked only once")
  StaticPopupDialogs.WOWCOACH_ASK.OnCancel(nil, ask.data, "clicked")
  StaticPopupDialogs.WOWCOACH_ASK.OnHide({ data = ask.data })
  WCL.fire("PLAYER_ALIVE")
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_UNGHOST")
  assert(not world.logging)
  assert(#popups("WOWCOACH_ASK") == 1, "not asked again after a corpse run")
end)

test("Escape on the ask popup means not now: not asked again this visit", function()
  local WCL = load({ mode = "ask" })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  local ask = popups("WOWCOACH_ASK")[1]
  assert(StaticPopupDialogs.WOWCOACH_ASK.noCancelOnEscape)
  StaticPopupDialogs.WOWCOACH_ASK.OnHide({}, ask.data)   -- Escape only hides it
  assert(WCL.askingKey == nil)
  assert(chatHas("not recording for now"))
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(#popups("WOWCOACH_ASK") == 1)
  assert(WCL.state.declined == nil, "not stored as a no")
  enter("party", "Shadowfang Keep", 33); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(#popups("WOWCOACH_ASK") == 2, "asked in the next instance")
end)

test("a popup that can't show leaves nothing stuck", function()
  local WCL = load({ mode = "ask" })
  world.popupsFull = true
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(WCL.askingKey == nil)
  world.popupsFull = false
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(#popups("WOWCOACH_ASK") == 1)
end)

test("ask mode yes starts logging", function()
  local WCL = load({ mode = "ask" })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  local ask = popups("WOWCOACH_ASK")[1]
  StaticPopupDialogs.WOWCOACH_ASK.OnAccept(nil, ask.data)
  assert(world.logging)
end)

test("a late yes after leaving does nothing", function()
  local WCL = load({ mode = "ask" })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  local ask = popups("WOWCOACH_ASK")[1]
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  StaticPopupDialogs.WOWCOACH_ASK.OnAccept(nil, ask.data)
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
  SlashCmdList.WOWCOACH("mode off")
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
    indicatorPoint = { "NOWHERE", "TOP", 1, 2 } })
  assert(WCL.db.mode == "auto")
  assert(WCL.db.stopDelay == 120)
  assert(WCL.db.dungeons == true)
  assert(type(WCL.state) == "table")
  assert(WCL.db.indicatorPoint == nil)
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
  SlashCmdList.WOWCOACH("start")
  assert(world.logging)
  assert(chatHas("recording a combat log."), "no zone name in the open world")
  assert(not WCL.state.startedByUs)
  advance(3600); WCL.fire("ZONE_CHANGED_NEW_AREA"); advance(3600)
  assert(world.logging)
  SlashCmdList.WOWCOACH("start")
  assert(chatHas("already recording"))
end)

test("slash stop inside is respected for this visit", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  SlashCmdList.WOWCOACH("  STOP ")
  assert(not world.logging)
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(not world.logging)
  SlashCmdList.WOWCOACH("stop")
  assert(chatHas("not recording."))
end)

test("slash mode and status work", function()
  local WCL = load()
  SlashCmdList.WOWCOACH("mode ask")
  assert(WCL.db.mode == "ask")
  SlashCmdList.WOWCOACH("status")
  assert(chatHas("Idle. This location isn't selected."))
  SlashCmdList.WOWCOACH("mode nonsense")
  assert(WCL.db.mode == "ask")
end)

test("welcome shows once; Escape does not open options", function()
  local WCL = load()
  leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(5)
  WCL.fire("PLAYER_ENTERING_WORLD"); advance(5)
  assert(#popups("WOWCOACH_WELCOME") == 1)
  assert(WCL.db.welcomed)
  local dialog = StaticPopupDialogs.WOWCOACH_WELCOME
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
  local WCL = load({ indicator = true })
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
  SlashCmdList.WOWCOACH("start")
  assert(StaticPopupDialogs.WOWCOACH_ASK, "popups still defined")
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
  SlashCmdList.WOWCOACH("start")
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
  SlashCmdList.WOWCOACH("start")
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
  SlashCmdList.WOWCOACH("status")
  assert(chatHas("Records automatically in dungeons, raids, stops 2 minutes after you leave. Advanced Combat Logging is off."))
  SlashCmdList.WOWCOACH("help")
  assert(chatHas("Key Bindings"))
  SlashCmdList.WOWCOACH("bogus")
  assert(chatHas("unknown command"))
end)

test("the key binding starts and stops recording", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.logging)
  WowCoach_Toggle()
  assert(not world.logging)
  WowCoach_Toggle()
  assert(world.logging)
  assert(BINDING_NAME_WOWCOACH_TOGGLE)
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
  advance(5)
  world.logging = false               -- e.g. a namespaced API the hook didn't see
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(not world.logging, "not restarted")
  assert(chatHas("turned off by you or another addon"))
end)

test("remembered answers belong to one character", function()
  local WCL = load()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  SlashCmdList.WOWCOACH("stop")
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
  local WCL = load({ indicator = true })
  leave(); WCL.fire("PLAYER_ENTERING_WORLD")
  LoggingCombat(true)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  advance(65)
  WCL:UpdateIndicator()
  assert(WCL.indicator.text:GetText() == "WowCoach: REC 1:05", tostring(WCL.indicator.text:GetText()))
end)

test("status in mode off reads right", function()
  load({ mode = "off" })
  SlashCmdList.WOWCOACH("status")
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
  assert(#popups("WOWCOACH_WELCOME") == 1)
end)

test("the minimap button opens the plan on a click and the options on a right-click", function()
  local WCL, ns = load()
  local b, plan = WCL.minimapDot, 0
  assert(b.shown)
  ns.PlanUI = { Click = function() plan = plan + 1 end, Command = function() return false end, ClickText = function() return "raid plan" end }
  b.scripts.OnClick(b, "LeftButton"); assert(plan == 1 and #world.chat == 0)
  b.scripts.OnClick(b, "RightButton"); assert(plan == 1 and chatHas("status | start"))
  _G.IsShiftKeyDown = function() return true end
  b.scripts.OnClick(b, "LeftButton"); assert(plan == 1 and world.logging, "Shift-click records")
  b.scripts.OnClick(b, "LeftButton"); assert(plan == 1 and not world.logging, "and stops")
  _G.IsShiftKeyDown = nil
  -- The same in the game's own addon menu, also if it doesn't say which button.
  world.chat = {}
  WowCoach_OnCompartmentClick("WowCoach", "LeftButton"); assert(plan == 2)
  WowCoach_OnCompartmentClick("WowCoach"); assert(plan == 3 and #world.chat == 0)
  WowCoach_OnCompartmentClick("WowCoach", "RightButton"); assert(plan == 3 and chatHas("status | start"))
  local lines = {}
  _G.GameTooltip = fakeFrame(); GameTooltip.AddLine = function(_, text) table.insert(lines, text) end
  b.scripts.OnEnter(b); assert(table.concat(lines, "|"):find("Click: raid plan|Shift-click to start or stop recording. Right-click for options.", 1, true), table.concat(lines, "|"))
  WowCoach_OnCompartmentEnter("WowCoach", b); assert(lines[#lines] == "Right-click: options", lines[#lines])
  WowCoach_OnCompartmentLeave(); assert(not GameTooltip.shown)
end)

test("a game without a minimap still loads, and a click never fails without the plan window", function()
  local WCL = load(nil, function() _G.Minimap = nil end)
  assert(not WCL.minimapDot)
  WowCoach_OnCompartmentClick("WowCoach", "LeftButton"); assert(chatHas("status | start"))
end)

local function off() LoggingCombat(false) end
local function on() LoggingCombat(true) end
local function deadmines(saved)
  local WCL = load(saved)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  return WCL
end

test("another addon stops our log: back on once, same run, then left alone", function()
  local WCL = deadmines()
  WCL.fire("ENCOUNTER_END", 1, "Boss", 1, 5, 1)
  from(VIGIL, off)
  assert(not world.logging, "not inside their call")
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(not world.logging, "an event doesn't jump the wait")
  advance(1)
  assert(world.logging and WCL.state.startedByUs, "back on, ours")
  assert(WCL.state.run.kills == 1, "same run")
  assert(countChat("Vigil turned combat logging off, so WowCoach turned it back on") == 1)
  advance(15)
  from(VIGIL, off)
  advance(60); WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(not world.logging, "no fight")
  assert(countChat("so WowCoach is leaving it off here") == 1)
  enter("party", "Shadowfang Keep", 33); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.logging)
  advance(15)
  from(VIGIL, off); advance(1)
  assert(world.logging, "one more try in a new instance")
end)

test("another addon's own log ending mid-dungeon is taken over", function()
  local WCL = load()
  enter("party", "The Deadmines", 36)
  from(VIGIL, on)
  WCL.fire("PLAYER_ENTERING_WORLD")
  assert(not WCL.state.startedByUs)
  assert(WCL:StatusText() == "Recording (Vigil turned it on).", WCL:StatusText())
  advance(15)
  from(VIGIL, off); advance(1)
  assert(world.logging and WCL.state.startedByUs)
  assert(chatHas("turned it back on"))
end)

test("another addon stopping the log as we leave is not undone", function()
  local WCL = deadmines()
  from(VIGIL, off)
  leave(); WCL.fire("PLAYER_ENTERING_WORLD")
  advance(60)
  assert(not world.logging)
  assert(world.starts == 1)
end)

test("the player's stop is never undone: /combatlog, another addon's command or button", function()
  for _, case in ipairs({ { CHAT }, { VIGIL .. CHAT }, { VIGIL, "LeftButton" } }) do
    local WCL = deadmines()
    if case[2] then _G.GetMouseButtonClicked = function() return case[2] end end
    from(case[1], off)
    advance(60); WCL.fire("ZONE_CHANGED_NEW_AREA")
    assert(not world.logging and world.starts == 1)
    assert(chatHas("/wowcoach start"))
  end
end)

test("/wowcoach stop holds even if another addon then toggles logging", function()
  local WCL = deadmines()
  SlashCmdList.WOWCOACH("stop")
  advance(15)
  from(VIGIL, on); from(VIGIL, off)
  advance(60); WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(not world.logging)
end)

test("/wowcoach stop during the wait cancels turning it back on", function()
  local WCL = deadmines()
  from(VIGIL, off)
  SlashCmdList.WOWCOACH("stop")
  advance(60); WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(not world.logging)
end)

test("hover countdown refreshes without polling the combat log or interrupting drag", function()
  local WCL = load()
  enter("party", "The Deadmines", 36)
  WCL.fire("PLAYER_ENTERING_WORLD")
  advance(30)
  leave()
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  local dot = WCL.minimapDot
  _G.GetCursorPosition = function() return 500, 600 end
  local tip = fakeFrame()
  GameTooltip = tip
  tip.IsOwned = function(_, owner) return owner == dot end
  local lines = {}
  tip.AddLine = function(_, text) lines[text] = true end
  dot.scripts.OnEnter(dot)
  local calls = #world.calls
  advance(1)
  dot.scripts.OnUpdate(dot, 1)
  assert(lines["Recording. Stops in 1:59."])
  assert(#world.calls == calls)
  dot.scripts.OnDragStart(dot)
  dot.scripts.OnLeave(dot)
  assert(dot.scripts.OnUpdate)
  dot.scripts.OnDragStop(dot)
  assert(not dot.scripts.OnUpdate)
end)

test("the player's own log ending in a chosen place is said, even with chat off", function()
  local WCL = load({ chat = false })
  enter("party", "The Deadmines", 36)
  from(CHAT, on); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(WCL:StatusText() == "Recording (you turned it on).")
  off()
  assert(countChat("logging was turned off by you or another addon") == 1)
end)

test("minimap dot: grey outside, red while recording, amber when it should be", function()
  local WCL = load()
  local dot = WCL.minimapDot
  leave(); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(dot.shown and dot.state == "idle")
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(dot.state == "recording")
  off()
  assert(dot.state == "missing")
  advance(15)
  _G.IsShiftKeyDown = function() return true end
  dot.scripts.OnClick(dot, "LeftButton")
  assert(world.logging and dot.state == "recording", "click starts")
  dot.scripts.OnClick(dot, "LeftButton")
  assert(not world.logging and dot.state == "missing", "click stops")
  SlashCmdList.WOWCOACH("mode off")
  assert(dot.state == "idle", "nothing expected with automatic recording off")
  WCL.db.minimap = false; WCL:Notify()
  assert(not dot.shown)
end)

test("minimap dot drags, remembers its angle and survives a missing minimap", function()
  local WCL = load({ minimapAngle = 0 / 0 })
  assert(WCL.db.minimapAngle == 160)
  local dot = WCL.minimapDot
  _G.GetCursorPosition = function() return 500, 600 end
  dot.scripts.OnDragStart(dot); dot.scripts.OnUpdate(dot); dot.scripts.OnDragStop(dot)
  assert(WCL.db.minimapAngle == 90 and dot.scripts.OnUpdate == nil)
  local WCL2 = load(nil, function() _G.Minimap = nil end)
  assert(WCL2.minimapDot == nil and not chatHas("could not"))
  WCL2:Notify(); WCL2:PlaceMinimapDot()
end)

-- The controller interface: any popup or window we open gets us blocked.
local function controller()
  _G.Enum = { InputDeviceInterfaceType = { Gamepad = 1 } }
  _G.C_InputInterfaceStyle = { GetCurrentStyle = function() return 1 end }
  _G.Settings = {
    RegisterCanvasLayoutCategory = function() return { ID = 7 } end,
    RegisterAddOnCategory = function() end,
    OpenToCategory = function() world.settingsOpened = true end,
  }
end

test("controller interface: the welcome is a chat line, shown once", function()
  local WCL = load(nil, controller)
  leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(10)
  WCL.fire("PLAYER_ENTERING_WORLD"); advance(10)
  assert(#world.popups == 0)
  assert(countChat("WowCoach is ready") == 1 and WCL.db.welcomed)
end)

test("controller interface: ask mode asks in chat, once per visit", function()
  local WCL = load({ mode = "ask" }, controller)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD"); advance(5)
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(#world.popups == 0 and not world.logging)
  assert(countChat("record The Deadmines?") == 1)
  assert(WCL.minimapDot.state == "missing")
  _G.IsShiftKeyDown = function() return true end
  WCL.minimapDot.scripts.OnClick(WCL.minimapDot, "LeftButton")
  assert(world.logging)
end)

test("controller interface: options are never opened from our code", function()
  local WCL = load(nil, controller)
  SlashCmdList.WOWCOACH("")
  WCL.minimapDot.scripts.OnClick(WCL.minimapDot, "RightButton")
  WowCoach_OnCompartmentClick()
  assert(not world.settingsOpened)
  assert(countChat("Options > AddOns > WowCoach") == 3)
  _G.C_InputInterfaceStyle.GetCurrentStyle = function() return 0 end
  SlashCmdList.WOWCOACH("")
  assert(world.settingsOpened, "mouse and keyboard still opens them")
end)

-- Uses up the game's limit, as a busy addon would.
local function useUpLimit() while LoggingCombat() ~= nil do end end

test("one click on the dot starts a log without hitting the game's limit", function()
  local WCL = load()
  leave(); WCL.fire("PLAYER_ENTERING_WORLD")
  local dot = WCL.minimapDot
  dot.scripts.OnEnter(dot)
  _G.IsShiftKeyDown = function() return true end
  dot.scripts.OnClick(dot, "LeftButton")
  assert(world.logging and dot.state == "recording")
  assert(world.refused == 0 and #world.calls <= 3, "calls " .. #world.calls)
  assert(not chatHas("could not turn"))
end)

test("a busy event stretch inside a dungeon stays under the limit", function()
  local WCL = deadmines()
  for _ = 1, 60 do
    advance(1); WCL.fire("ZONE_CHANGED_NEW_AREA"); WCL.fire("UPDATE_INSTANCE_INFO"); WCL:Notify()
  end
  assert(world.refused == 0 and world.logging and WCL.state.startedByUs)
end)

test("over the limit on entering: starts a little later and still owns the log", function()
  local WCL = load()
  advance(20); useUpLimit()
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(not world.logging)
  assert(countChat("Trying again in") == 1)
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(12)
  assert(world.logging and WCL.state.startedByUs)
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA"); advance(125)
  assert(not world.logging, "and it stops after leaving")
end)

test("over the limit while a log runs: unknown is not off", function()
  local WCL = deadmines()
  advance(20); useUpLimit()
  WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(WCL:IsLogging() and WCL.state.startedByUs and WCL.minimapDot.state == "recording")
  assert(not chatHas("turned off"))
end)

test("a rejected automatic stop keeps the run until a confirmed stop", function()
  local WCL = deadmines()
  advance(600); leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  world.rejectStop = true
  advance(120)
  assert(world.logging and WCL.state.startedByUs and WCL.state.run)
  assert(chatHas("still recording") and not chatHas("recording stopped"))
  world.rejectStop = false
  SlashCmdList.WOWCOACH("stop")
  assert(not world.logging and countChat("The Deadmines, 10 min") == 1)
end)

test("a rejected manual stop does not mark the instance as skipped", function()
  local WCL = deadmines()
  advance(30)
  world.rejectStop = true
  SlashCmdList.WOWCOACH("stop")
  assert(world.logging and WCL.state.startedByUs and not WCL.state.manualOff)
  assert(not chatHas("stays off") and chatHas("still recording"))
end)

test("over the limit when it's time to stop: stops a little later", function()
  local WCL = deadmines()
  advance(600); leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(119); useUpLimit(); advance(1)
  assert(world.logging)
  advance(12)
  assert(not world.logging and not WCL.state.startedByUs)
  assert(countChat("you left, so recording stopped. The Deadmines, 10 min") == 1)
end)

test("over the limit: a start by hand in the open world waits, and stop cancels it", function()
  local WCL = load()
  leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(20)
  useUpLimit()
  SlashCmdList.WOWCOACH("start")
  advance(12)
  assert(world.logging and not WCL.state.startedByUs, "the player's log")
  SlashCmdList.WOWCOACH("stop"); advance(20); useUpLimit()
  SlashCmdList.WOWCOACH("start"); SlashCmdList.WOWCOACH("stop")
  advance(30)
  assert(not world.logging)
end)

test("over the limit when stopping by hand: stops later and stays off", function()
  local WCL = deadmines()
  advance(20); useUpLimit()
  SlashCmdList.WOWCOACH("stop")
  advance(12); WCL.fire("ZONE_CHANGED_NEW_AREA"); advance(20)
  assert(not world.logging)
end)

test("another addon's refused call doesn't cost us our log", function()
  local WCL = deadmines()
  advance(20); useUpLimit()
  from(VIGIL, off)
  advance(30); WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(world.logging and WCL.state.startedByUs and world.starts == 1)
end)

test("the badge is off unless chosen", function()
  local WCL = deadmines()
  assert(world.logging and not WCL.indicator.shown)
end)

test("Retail: modern settings, Mythic+ only and a single raid difficulty", function()
  local opened
  local WCL = load({ dungeons = false, raids = false }, function()
    WOW_PROJECT_MAINLINE, WOW_PROJECT_ID = 1, 1
    GetDifficultyInfo = function(id)
      if id == 8 then return "Mythic Keystone", "party" end
      if id == 16 then return "Mythic", "raid" end
    end
    C_CVar = { GetCVar = GetCVar, SetCVar = SetCVar }
    Settings = {
      RegisterCanvasLayoutCategory = function() return { GetID = function() return 123 end } end,
      RegisterAddOnCategory = function() end,
      OpenToCategory = function(id) opened = id end,
    }
  end)
  WCL:OpenOptions()
  assert(opened == 123)
  WCL:SetRule("party:difficulty:8", "auto")
  WCL:SetRule("raid:difficulty:16", "ask")
  enter("party", "Dungeon", 123)
  WCL.fire("PLAYER_ENTERING_WORLD")
  assert(not world.logging)
  world.place[3], world.place[4] = 8, "Mythic Keystone"
  WCL.fire("CHALLENGE_MODE_START")
  assert(world.logging and world.advanced == "1")
  advance(30); leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(120)
  assert(not world.logging)
  enter("raid", "Raid", 456)
  world.place[3], world.place[4] = 16, "Mythic"
  WCL.fire("PLAYER_ENTERING_WORLD")
  assert(WCL.askingKey and not world.logging)
end)

test("Forever: specific rules override instance then difficulty, manual mode wins", function()
  local WCL = load({mode = "off"}, function()
    WOW_PROJECT_MAINLINE, WOW_PROJECT_ID = 1, 18
    GetDifficultyInfo = function() error("Retail only") end
  end)
  enter("party", "Excavation Site: Wetlands", 2998)
  WCL.fire("PLAYER_ENTERING_WORLD")
  WCL:SetRule("party:difficulty:1", "auto")
  WCL:SetRule("party:2998", "off")
  WCL:SetRule("party:2998/1", "ask")
  assert(not world.logging and not WCL.askingKey)
  WCL:Slash("mode auto")
  assert(WCL.askingKey)
  WCL:SetRule("party:2998/1", nil)
  assert(not WCL.askingKey and not world.logging)
  WCL:SetRule("party:2998", nil)
  assert(world.logging)
end)

test("ready check warns once, respects explicit declines and disabled reminders", function()
  local WCL = load({ mode = "ask" })
  enter("raid", "Raid", 123); WCL.fire("PLAYER_ENTERING_WORLD")
  WCL.fire("READY_CHECK"); WCL.fire("READY_CHECK")
  assert(countChat("ready check:") == 1)
  WCL:AnswerAsk({key = WCL.askingKey}, false)
  advance(31); WCL.fire("READY_CHECK")
  assert(countChat("ready check:") == 1)
  WCL.db.readyReminder = false
  WCL.state.declined = nil
  WCL.fire("READY_CHECK")
  assert(countChat("ready check:") == 1)
end)

test("broker display reflects recording, leaving and stopping", function()
  local broker
  local WCL = load(nil, function()
    LibStub = function() return {NewDataObject = function(_, _, obj) broker = obj; return obj end} end
  end)
  WCL.fire("PLAYER_LOGIN")
  assert(broker.text == "Off")
  enter("party", "Dungeon", 1); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(broker.text == "REC")
  advance(60); leave(); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(broker.text == "Stopping")
  advance(120); assert(broker.text == "Off")
end)

test("a refused exit stop retries once and respects a return to the dungeon", function()
  for _, back in ipairs({false, true}) do
    local WCL = deadmines()
    advance(180); leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
    world.rejectStop = true; advance(120)
    world.rejectStop = false
    if back then enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD") end
    advance(12)
    assert(world.logging == back)
  end
end)

test("restricted encounter outcome is skipped without breaking recording", function()
  local WCL = deadmines()
  issecretvalue = function() return true end
  WCL.fire("ENCOUNTER_END", 1, "Boss", 1, 5, 1)
  assert(world.logging and WCL.state.run.kills == 0 and WCL.state.run.wipes == 0)
end)

test("exit prompt hands the log to the player without changing future defaults", function()
  local WCL = load({askToKeep = true})
  enter("party", "Dungeon", 1); WCL.fire("PLAYER_ENTERING_WORLD")
  advance(90); leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  local data = popups("WOWCOACH_KEEP")[1].data
  StaticPopupDialogs.WOWCOACH_KEEP.OnAccept(nil, data)
  advance(130)
  assert(world.logging and not WCL.state.startedByUs and not WCL.stopPending)
  assert(WCL.db.stopDelay == 120 and WCL.db.stopWhen == "leave")
  WCL:Slash("stop")
  assert(not world.logging)
end)

test("an old keep prompt cannot affect another countdown", function()
  local WCL = deadmines()
  advance(80); leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  local old = WCL.stopToken
  enter("party", "The Deadmines", 36); WCL.fire("ZONE_CHANGED_NEW_AREA")
  leave(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  WCL:KeepRecording(old)
  advance(120)
  assert(not world.logging)
end)

test("settings search and buttons target only the matching rule", function()
  local WCL = load({visited = { ["party:1"] = "First", ["raid:2"] = "Second" }})
  WCL.optionsPanel:Show()
  WCL:RefreshOptions()
  for _, f in ipairs(world.frames) do
    if f.scripts.OnTextChanged then f:SetText("seCond"); f.scripts.OnTextChanged(f) end
  end
  for _, f in ipairs(world.frames) do
    if f.shown and f:GetText() == "Ask" then f.scripts.OnClick(f); break end
  end
  assert(WCL.db.rules["raid:2"] == "ask" and not WCL.db.rules["party:1"])
end)

local function findControl(field, value)
  for _, f in ipairs(world.frames) do
    if rawget(f, field) == value then return f end
  end
  error("missing control " .. tostring(value))
end

test("tabs switch, empty rules hide search, one page hides pagination", function()
  local WCL = load()
  assert(WCL:StatusText() == "Idle. Waiting for a dungeon or raid.")
  WCL.optionsPanel:Show()
  WCL:RefreshOptions()
  local search
  for _, f in ipairs(world.frames) do if f.scripts.OnTextChanged then search = f end end
  local rules = findControl("caption", "Instance Rules")
  local back = findControl("text_", "Back")
  rules.scripts.OnClick()
  assert(rules:GetText():find("ffffd25c") and not search.shown and not back.shown)
  WCL.db.visited["party:1"] = "One"
  WCL:RefreshOptions()
  assert(search.shown and not back.shown)
  for n = 2, 5 do WCL.db.visited["party:" .. n] = tostring(n) end
  WCL:RefreshOptions()
  assert(back.shown and not back.enabled)
  findControl("text_", "Next").scripts.OnClick()
  assert(back.enabled)
  findControl("caption", "Display").scripts.OnClick()
  assert(rules:GetText() == "Instance Rules")
  findControl("caption", "Recording").scripts.OnClick()
  assert(WCL.db.stopDelay == 120)
end)

test("manual stop disables delay and prompt without erasing preferences", function()
  local WCL = load({askToKeep = true})
  WCL.optionsPanel:Show()
  WCL:RefreshOptions()
  local delay = findControl("value", 120)
  local prompt
  for _, f in ipairs(world.frames) do
    if rawget(f, "label") and f.label:GetText():find("Ask if") then prompt = f end
  end
  assert(delay.enabled and prompt.enabled)
  findControl("value", "never").scripts.OnClick()
  assert(not delay.enabled and not prompt.enabled and WCL.db.askToKeep)
  findControl("value", "leave").scripts.OnClick()
  assert(delay.enabled and prompt.enabled and delay.checked)
  findControl("value", 0).scripts.OnClick()
  assert(not prompt.enabled and WCL.db.askToKeep)
end)

test("OneForAll restore hint is only shown when it owns the button", function()
  local WCL = load()
  OneForAllMinimapCollectorBar = fakeFrame()
  GameTooltip = fakeFrame()
  local count = 0
  GameTooltip.AddLine = function(_, line)
    if line:find("Shift + Alt", 1, true) then count = count + 1 end
  end
  WCL.minimapDot.GetParent = function() return Minimap end
  WCL:ShowDotTooltip()
  assert(count == 0)
  WCL.minimapDot.GetParent = function() return OneForAllMinimapCollectorBar end
  WCL:ShowDotTooltip()
  assert(count == 1 and not world.logging)
end)

-- Everything the game loads, in the order of the .toc, with the real plan window.
test("the whole addon: a click opens the plan window, a pasted plan is read and kept, recording goes on", function()
  local kept = { "UnitName", "UnitClass", "GetBuildInfo", "GetCursorPosition", "WowCoachPlanDB", "UISpecialFrames" }
  local before = {}
  for _, key in ipairs(kept) do before[key] = _G[key] end
  local WCL, ns = load()
  _G.UnitName = function() return "Test", "Player" end
  _G.UnitClass = function() return "Warrior", "WARRIOR" end
  _G.GetBuildInfo = function() return "1.60.1", "1", "", 16001 end
  _G.WowCoachPlanDB, _G.UISpecialFrames = nil, {}
  local files = {}
  for line in io.lines(ADDON_DIR .. "WowCoach.toc") do
    local file = line:match("^([%w]+%.lua)%s*$")
    if file then files[#files + 1] = file end
  end
  assert(table.concat(files, " ") == "Core.lua Options.lua Plan.lua PlanMaps.lua PlanWindow.lua PlanEditor.lua Pad.lua", table.concat(files, " "))
  for i = 3, #files do assert(loadfile(ADDON_DIR .. files[i]))("WowCoach", ns) end

  local dot = WCL.minimapDot
  dot.scripts.OnClick(dot, "LeftButton")
  local main = ns.PlanUI.main
  assert(main and main.shown, "a click opens the plan: " .. table.concat(world.chat, " / "))
  local text = "WC1~1~1~Test Boss~1.1.1.1~Boss,0,0,E;Tank,0,8,T;Group,0,-14,HMR~-30,-30;30,-30;30,30;-30,30~Pull,0:00,,;Move,1:00,Go left,,3:-14:5~1,T1,2,Hold the boss,,T"
  text = text .. "~" .. ns.Plan.Check(text)
  main.paste:SetText((text:gsub("Hold", "Hald"))); main.paste.scripts.OnTextChanged(main.paste)
  assert(not ns.PlanUI.plan, "a damaged plan is refused")
  main.paste:SetText(text); main.paste.scripts.OnTextChanged(main.paste)
  assert(ns.PlanUI.plan and ns.PlanUI.plan.boss == "Test Boss" and WowCoachPlanDB.text == text)
  assert(not main.plans.shown, "a good plan closes the list")
  assert(WowCoachPlanDB.plans["1"].text == text and WowCoachPlanDB.plans["1"].boss == "Test Boss", "kept for next week")
  -- Next week: one click on the saved plan opens it again.
  ns.PlanUI.plan = nil
  ns.PlanUI:ShowPlans(true)
  main.plans.cards[1].scripts.OnClick()
  assert(ns.PlanUI.plan.text == text and not main.plans.shown)
  -- The second moment moves the group.
  main.steps.cells[3].scripts.OnClick()
  assert(main.now:GetText():find("Move", 1, true) and main.mapNote:GetText():find("Group: go about 15 yards", 1, true), main.mapNote:GetText())
  -- Everybody in one place is one marker with all of them, not three on top of
  -- each other; apart again, each group has its own.
  local stack = "WC1~2~1~Stack Boss~2.3.4.5~Boss,0,0,E;Tank,0,8,T;Close,0,-14,HM;Far,20,-14,R~~All in,0:10,,,2:5:5+3:5:5+4:5:5~"
  assert(ns.PlanUI:Open(stack .. "~" .. ns.Plan.Check(stack)))
  local function counts()
    local out = {}
    for _, d in ipairs(main.map.dots) do
      local n = d.count.shown and d.count:GetText()
      if n and n ~= "" then out[#out + 1] = n .. " " .. d.text:GetText() end
    end
    table.sort(out)
    return table.concat(out, "|")
  end
  ns.PlanUI:Refresh()
  assert(counts() == "2 Tank|5 Far|7 Close", counts())
  main.steps.cells[2].scripts.OnClick()
  assert(counts() == "14 Tank, Close, Far", counts())
  -- The website lets groups land a yard or two beside each other: still one.
  stack = "WC1~2~1~Stack Boss~2.3.4.5~Boss,0,0,E;Tank,0,8,T;Close,0,-14,HM;Far,90,-14,R~~All in,0:10,,,2:5:5+3:7:5+4:7:5~"
  local plan = assert(ns.PlanUI:Open(stack .. "~" .. ns.Plan.Check(stack)))
  main.map:Draw(plan, nil, plan.moments[1])
  assert(counts() == "14 Tank, Close, Far", counts())
  main.map:Draw(plan, plan.spots[3], plan.moments[1])
  assert(counts() == "14 You, Tank, Close", counts())
  -- With places to go to, every number on the map is one of them.
  main.map:Draw(plan, plan.spots[3], nil, { { number = 1, x = 0, y = 8 }, { number = 2, x = 1, y = 8 } })
  assert(counts() == "1 |2 ", counts())
  -- Your own card opens wholly in front of the window, which goes dark; a click
  -- beside the card closes it.
  local layers = {}
  main.own.scripts.OnClick()
  local card = ns.PlanUI.card
  card.SetFrameStrata = function(_, name) layers[#layers + 1] = name end
  card.shown = false
  main.own.scripts.OnClick()
  assert(card.shown and main.veil.shown and layers[#layers] == "FULLSCREEN", tostring(layers[#layers]))
  main.veil.scripts.OnClick()
  assert(not card.shown)
  card.scripts.OnHide()
  assert(not main.veil.shown, "bright again")
  main.shown = false
  ns.PlanUI:ShowDraft()
  assert(card.shown and layers[#layers] == "DIALOG", "alone it stays below the game's own questions")
  card.shown, main.shown = false, true
  -- The leader changes the plan: every change is on the plan's own text.
  local UI, P = ns.PlanUI, ns.Plan
  local pasted = "WC1~2~1~Edit Boss~2.3.4.5~Boss,0,0,E;Tank,0,8,T;Close,0,-14,HM;Far,20,-14,R~~First,0:10,Stack up,,;Second,,,,2:9:9~1,T1,0,Hold it,,,,,b,;1,T1,0,Turn it,,,,,1,;2,-,0,Free job,,,,,,;2,H1,0,Heal,,,,,,"
  pasted = pasted .. "~" .. P.Check(pasted)
  assert(UI:Open(pasted)); UI:Refresh()
  local mine = "Zed Last"
  UI.raid = { UI.raid[1], { name = "Abe First", class = "MAGE", role = "R", rank = 0 }, { name = mine, class = "MAGE", role = "R", rank = 0 } }
  UI.names = { J3 = mine }
  main.edit.scripts.OnClick()
  assert(UI.editing and main.editor.shown and main.map.hold)
  local mouse = { 0, 0 }
  main.map.Cursor = function(map) return map.x1 + mouse[1] / map.scale, map.y1 + mouse[2] / map.scale, mouse[1], mouse[2] end
  local function drag(x1, y1, x2, y2)   -- in yards
    local map = main.map
    local function to(x, y) mouse[1], mouse[2] = (x - map.x1) * map.scale, (y - map.y1) * map.scale end
    to(x1, y1); UI:Press("LeftButton")
    for i = 1, 5 do to(x1 + (x2 - x1) * i / 5, y1 + (y2 - y1) * i / 5); UI:Pull() end
    UI:Release()
  end
  -- What the raid has is never changed by dragging on the leader's screen.
  UI.mine = { plan = UI.plan, names = {}, from = { id = "x" } }
  drag(20, -14, 30, -20)
  assert(UI.plan.home.R.x == 30 and UI.plan.home.R.y == -20 and UI.mine.plan.home.R.x == 20, "Setup: its usual place")
  UI.mine = nil
  main.steps.cells[2].scripts.OnClick()
  drag(0, 8, 12, 3)
  local first = UI.plan.moments[1]
  assert(first.moves[UI.plan.home.T].x == 12 and UI.plan.home.T.y == 8, "a moment: only then")
  drag(12, 3, 0, 8)
  assert(not next(UI.plan.moments[1].moves), "back home is no move")
  UI.pen = 2; UI:Tool("A"); drag(-10, -10, -4, 2)
  UI:Tool("C"); drag(5, 5, 9, 5)
  UI:Tool("M", 3); drag(1, 1, 1, 1); drag(2, 2, 2, 2)
  local marks = UI.plan.marks
  assert(#marks == 3 and marks[1].kind == "A" and marks[1].color == 2 and marks[1].at[4] == 2 and marks[2].at[3] == 4 and marks[3].at[1] == 2, "one sign of a kind")
  UI:Tool("L"); drag(3, 3, 3.1, 3); assert(#UI.plan.marks == 3, "a slip of the hand draws nothing")
  mouse[1], mouse[2] = (-7 - main.map.x1) * main.map.scale, (-4 - main.map.y1) * main.map.scale
  UI:Press("RightButton"); assert(#UI.plan.marks == 2 and UI.plan.marks[1].kind == "C", "a right-click takes the arrow away")
  UI:Undo(); assert(#UI.plan.marks == 3)
  -- Drawings move whole, words also by their ends; a click on words changes them.
  local before = UI.plan.text
  UI:Tool("move"); drag(-10, -10, -8, -13)
  assert(table.concat(UI.plan.marks[1].at, " ") == "-8 -13 -2 -1", table.concat(UI.plan.marks[1].at, " "))
  drag(9, 5, 11, 6); assert(table.concat(UI.plan.marks[2].at, " ") == "7 6 4", "a circle keeps its size")
  drag(-8, -13, -9000, -13); assert(UI.plan.marks[1].at[1] == -P.MAX_YARDS and UI.plan.marks[1].at[3] == 6 - P.MAX_YARDS, "whole at the edge")
  UI:Undo(); UI:Undo(); UI:Undo(); assert(UI.plan.text == before)
  local box = main.editor.under.write
  box.ClearFocus = function(e) e.scripts.OnEditFocusLost() end
  local function type(text) box.scripts.OnEditFocusGained(); box:SetText(text); box:ClearFocus() end
  UI:Tool("T"); drag(-20, 14, -20, 14); type("Stack over here")
  local said = UI.plan.marks[4]
  assert(said.text == "Stack over here" and said.at[1] == -20)
  local beside = -20 + 40 / main.map.scale
  drag(beside, 14, beside + 3, 12)
  said = UI.plan.marks[4]
  assert(#UI.plan.marks == 4 and said.at[1] == -17 and said.at[2] == 12 and said.text == "Stack over here", "words move")
  drag(-17, 12, -17, 12); assert(box:GetText() == "Stack over here"); type("Spread")
  assert(#UI.plan.marks == 4 and UI.plan.marks[4].text == "Spread" and UI.plan.marks[4].at[1] == -17, "words change")
  drag(-17, 12, -17, 12); type(""); assert(#UI.plan.marks == 3, "no words, no drawing")
  -- Notes: one click from the plan to the box of the phase in view.
  UI:Edit(false); assert(main.addNote.shown and main.addNote.label:GetText() == "Edit notes")
  local note, focused = main.editor.moment.note, false
  note.SetFocus = function() focused = true end
  main.addNote.scripts.OnClick(); assert(UI.editing and focused and not main.addNote.shown)
  note.ClearFocus = function(e) e.scripts.OnEditFocusLost() end
  note.scripts.OnEditFocusGained(); note:SetText("Totems ~ down;\nthen spread"); note:ClearFocus()
  assert(UI.plan.moments[1].note:find("Totems") and UI.plan.moments[1].note:find("then spread"), UI.plan.moments[1].note)
  assert(table.concat(UI:CardLines(UI.plan, {}, "Me"), " "):find("then spread"), "raiders read it on their card")
  UI:Undo(); UI:Tool("move")
  -- Words. What is still being typed counts when the leader clicks elsewhere.
  local title = main.editor.moment.title
  title.scripts.OnEditFocusGained(); title:SetText("Go ~ | now;,")
  title.ClearFocus = function(e) e.scripts.OnEditFocusLost() end
  main.steps.cells[3].scripts.OnClick()
  assert(UI.plan.moments[1].title == "Go ~  now;,", UI.plan.moments[1].title)
  -- The first moment goes with its jobs and drawings; the open job keeps its name.
  main.steps.cells[2].scripts.OnClick()
  UI:Change(function(doc) P.Edit.RemoveMoment(doc, 1) end)
  assert(#UI.plan.moments == 1 and #UI.plan.jobs == 2 and #UI.plan.marks == 0 and UI.names.J1 == mine and UI.plan.moments[1].moves[UI.plan.home.T].x == 9)
  UI:Undo(); assert(#UI.plan.jobs == 4 and UI.plan.jobs[2].seat == "T1" and #UI.plan.marks == 3)
  -- One of a person's two jobs goes to somebody else; the other stays.
  UI:Change(function(doc) P.Edit.SetSeat(doc, 1, "T2") end)
  assert(UI.plan.jobs[1].seat == "T2" and UI.plan.jobs[2].seat == "T1")
  local three = P.Edit.Open(pasted)
  P.Edit.AddJob(three, 1); three.jobs[5][2], three.jobs[5][9] = "T1", "1"
  P.Edit.SetSeat(three, 1, "-")
  assert(three.jobs[1][9] == "b" and three.jobs[2][9] == "" and three.jobs[5][9] == "2", "the other two stay one person")
  assert(UI:Change(function() return "No." end) == nil and UI.plan.jobs[1].seat == "T2", "a refused change changes nothing")
  -- The same text pasted again opens the changed plan; Start over is the pasted one.
  local changed = UI.plan.text
  UI:CopyOut(); assert(main.editor.out.line:GetText() == changed)
  assert(UI:Open(pasted).text == changed, "nobody's work is lost")
  UI:StartOver(); assert(UI.plan.text == pasted)
  UI:Undo(); assert(UI.plan.text == changed)
  -- A copied line is a plan for anybody, drawings and all, also in pieces.
  local waiting, got = {}, nil
  for _, part in ipairs(P.Pack(UI.plan, { T1 = "Me" }, "11000000000aaaaaaaa")) do got = P.Take(waiting, "You", part, 1) end
  assert(got.text == changed and #got.marks == 3 and got.marks[1].kind == "A")
  local f10 = changed:match("^(.*)~[^~]*~%x+$")
  for _, bad in ipairs({ "1,A,1,0:0,", "9,M,1,0:0,", "1,M,9,0:0,", "1,A,6,0:0:1:1,", "1,X,1,0:0,", "1,C,1,0:0:0,", "1,T,1,0:0,", "1,A,1,0:0:9999:1,", "1,M,1,0:0,words", "1,T,1,0:0," .. ("x"):rep(41), (("1,M,1,0:0,;"):rep(41):sub(1, -2)) }) do
    assert(not P.Read(f10 .. "~" .. bad .. "~" .. P.Check(bad)), bad)
  end
  assert(not P.Read(changed:sub(1, -2) .. (changed:sub(-1) == "0" and "1" or "0")), "a damaged drawing")
  main.edit.scripts.OnClick(); assert(not UI.editing and not main.editor.shown and not main.map.hold)
  -- The small map in a fight: only if it is switched on, and only for this boss.
  UI:ShowPull(2); assert(not UI.pull)
  WowCoachPlanDB.pull = true
  UI:ShowPull(2); assert(not UI.pull, "nothing was sent")
  local none = UI.mine
  UI.mine = { plan = UI.plan, names = UI.names }
  UI:ShowPull(3); assert(not UI.pull)
  UI:ShowPull(2); assert(UI.pull.shown)
  UI:FightEnded(); assert(not UI.pull.shown)
  UI.mine = none
  -- Lines on their way wait for the end of a fight or of the game's lock, and a
  -- newer plan takes their place.
  local waits, sent, how, locked = {}, {}, nil, true
  local timer = _G.C_Timer
  _G.C_Timer = { After = function(_, fn) waits[#waits + 1] = fn end }
  local function tick() local fn = table.remove(waits, 1); if fn then fn() end end
  local function send(line) if locked then return "wait" end; sent[#sent + 1] = line end
  local held = 0
  UI:Queue({ "a", "b" }, send, function(x) how = x end, nil, function() held = held + 1 end)
  tick(); tick()
  assert(held == 1 and #sent == 0 and not how and UI.held, "it waits")
  locked = false; tick()
  UI.encounter = true; tick(); assert(#sent == 1 and UI.held, "and in a fight")
  UI.encounter = false; tick(); tick()
  assert(table.concat(sent) == "ab" and how == "all" and not UI.sending)
  locked, how = true, nil
  UI:Queue({ "old" }, send, function() how = "old" end, nil, function() end)
  UI:Queue({ "new" }, send, function() how = "new" end, nil, function() end)
  locked = false; for _ = 1, 6 do tick() end
  assert(sent[3] == "new" and #sent == 3 and how == "new", "only the newer one")
  locked = true
  UI:Queue({ "chat" }, send, function(x) how = x end)
  assert(how == "fight" and not UI.sending, "chat lines never come later by themselves")
  _G.C_Timer = timer
  -- With the controller interface the options open in a window of our own, never
  -- in the game's. The plan stays open behind it.
  world.settingsOpened = false
  _G.Settings = { OpenToCategory = function() world.settingsOpened = true end }
  local pad = WCL.UsesGamepadUI
  WCL.UsesGamepadUI = function() return true end
  SlashCmdList.WOWCOACH("")
  local settings = ns.settingsWindow
  assert(settings and settings.shown and not world.settingsOpened and countChat("Options > AddOns") == 0)
  settings:Hide(); UI:Show(); main.logging.scripts.OnClick()
  assert(settings.shown and main.shown and main.veil.shown and #WCL.optionPages == 2 and not world.settingsOpened)
  main.veil.scripts.OnClick(); assert(not settings.shown)
  WCL.UsesGamepadUI, _G.Settings = pad, nil
  -- The recording state, live, and the way to the logging settings.
  UI:Show(); assert(main.recording:GetText() == "Not recording")
  WCL:Slash("start"); assert(world.logging and main.recording:GetText() == "Recording")
  WCL:Slash("stop"); assert(main.recording:GetText() == "Not recording")
  -- A controller. What lies straight ahead comes before what is nearer but aside.
  local Pad = ns.Pad
  local list = { { f = "aside", at = { 40, 20, 60, 30 } }, { f = "ahead", at = { 120, 0, 140, 10 } }, { f = "above", at = { 0, 50, 20, 60 } } }
  assert(Pad.Nearest(list, { 0, 0, 20, 10 }, 1, 0).f == "ahead" and Pad.Nearest(list, { 0, 0, 20, 10 }, 0, 1).f == "above")
  assert(Pad.Nearest(list, { 0, 0, 20, 10 }, -1, 0) == nil and Pad.Nearest(list, { 0, 0, 20, 10 }, 0, -1) == nil)
  -- Which presses the game keeps: all but the D-pad until that was used, and all
  -- without a window, in a fight or with a trigger held.
  UI:Show()
  local pad, passes, pressed, fighting, trigger = Pad.frame, nil, {}, false, false
  pad.SetPropagateKeyboardInput = function(_, on) passes = on end
  local keep = { InCombatLockdown = InCombatLockdown, IsKeyDown = IsKeyDown }
  _G.InCombatLockdown = function() return fighting end
  _G.IsKeyDown = function() return trigger end
  local window, rootOf, press, paint = main, Pad.Root, Pad.Press, Pad.Paint
  Pad.Root = function() return window end
  Pad.Press = function(_, button) pressed[#pressed + 1] = button end
  Pad.Paint = function() end
  local function ours(button)
    pad.scripts.OnGamePadButtonDown(pad, button)
    local got = passes == false
    pad.scripts.OnGamePadButtonUp(pad, button)
    return got
  end
  Pad.using = false
  assert(not ours("PAD1") and not ours("PADLSHOULDER") and #pressed == 0)
  assert(ours("PADDDOWN") and #pressed == 0, "the first press only shows where you are")
  assert(ours("PAD1") and ours("PAD2") and #pressed == 2 and not ours("PADLTRIGGER") and not ours("PADFORWARD"))
  trigger = true; assert(not ours("PADDUP")); trigger = false
  window = nil; assert(not ours("PADDUP")); window = main
  pad.scripts.OnEvent(pad, "PLAYER_REGEN_DISABLED"); fighting = true
  assert(not pad.shown and not Pad.using)
  passes = "left"; assert(not ours("PADDUP") and passes == "left", "never touched in a fight")
  Pad.Root, Pad.Press, Pad.Paint = rootOf, press, paint
  _G.InCombatLockdown, _G.IsKeyDown = keep.InCombatLockdown, keep.IsKeyDown
  main:Hide(); UI:Show()
  dot.scripts.OnClick(dot, "LeftButton")
  assert(not main.shown, "a second click closes it")
  assert(not world.logging)
  _G.IsShiftKeyDown = function() return true end
  dot.scripts.OnClick(dot, "LeftButton")
  assert(world.logging and dot.state == "recording" and not main.shown, "Shift-click only records")
  SlashCmdList.WOWCOACH("stop")
  assert(not world.logging, "the other commands still arrive")
  for _, key in ipairs(kept) do _G[key] = before[key] end
end)

-- All files first, then the game says the addon is loaded, as in a real start.
local function start(build)
  local before = _G.GetBuildInfo
  _G.GetBuildInfo = function() return "", "", "", build end
  _G.UnitName, _G.UnitClass = function() return "Test", "Player" end, function() return "Warrior", "WARRIOR" end
  _G.GameTooltip = fakeFrame()
  local lines, ns = {}, {}
  GameTooltip.AddLine = function(_, line) table.insert(lines, line) end
  _G.WowCoachDB, _G.WowCoachCharDB, _G.WowCoachPlanDB = nil, nil, nil
  for _, file in ipairs({ "Core.lua", "Options.lua", "Plan.lua", "PlanWindow.lua" }) do assert(loadfile(ADDON_DIR .. file))("WowCoach", ns) end
  local planEvents = ns.PlanUI.eventFrame
  planEvents.UnregisterAllEvents = function(self) self.events = {} end
  ns.WCL.eventFrame.scripts.OnEvent(ns.WCL.eventFrame, "ADDON_LOADED", "WowCoach")
  _G.GetBuildInfo = before
  return ns, planEvents, lines
end

test("Retail has no raid plans yet: a click records, and nothing of the planner runs", function()
  reset()
  local ns, planEvents, lines = start(120107)
  local WCL, dot = ns.WCL, ns.WCL.minimapDot
  assert(not ns.PlanUI and not next(planEvents.events))
  dot.scripts.OnClick(dot, "LeftButton"); assert(world.logging)
  dot.scripts.OnClick(dot, "LeftButton"); assert(not world.logging)
  WCL:ShowDotTooltip()
  local tip = table.concat(lines, "|")
  assert(tip:find("|Click to start or stop recording.", 1, true) and not tip:find("raid plan", 1, true), tip)
  world.chat = {}; SlashCmdList.WOWCOACH("help"); assert(not chatHas("plan"))
  world.chat = {}; SlashCmdList.WOWCOACH("plan"); assert(chatHas("unknown command"))
end)

test("Forever keeps the planner: a click opens it and Shift-click records", function()
  reset()
  local ns, planEvents, lines = start(16001)
  local WCL, dot = ns.WCL, ns.WCL.minimapDot
  assert(ns.PlanUI and planEvents.events.CHAT_MSG_ADDON)
  dot.scripts.OnClick(dot, "LeftButton"); assert(ns.PlanUI.main.shown and not world.logging)
  -- Its own close button, without the game's code for closing windows.
  ns.PlanUI.main.close.scripts.OnClick(); assert(not ns.PlanUI.main.shown)
  WCL:ShowDotTooltip()
  assert(table.concat(lines, "|"):find("|Click: raid plan|Shift-click to start or stop recording.", 1, true))
  SlashCmdList.WOWCOACH("help"); assert(chatHas("/wowcoach plan"))
end)

test("every boss has the game's picture under the plan, in the right place", function()
  local ns = {}
  assert(loadfile(ADDON_DIR .. "PlanMaps.lua"))("WowCoach", ns)
  local Maps, count = ns.PlanMaps, 0
  for encounter in pairs(Maps.bosses) do
    count = count + 1
    -- About what the leader's window shows of a large room.
    local pieces, light = Maps.Pieces(encounter, -80, -55, 80, 55)
    assert(pieces and light > 0.3 and light < 0.9, "no picture for " .. encounter)
    assert(Maps.PlaceName(encounter))
    local covered = 0
    for _, p in ipairs(pieces) do
      covered = covered + p[4] * p[5]
      for i = 6, 9 do assert(p[i] >= 0 and p[i] <= 1, "outside the file at " .. encounter) end
    end
    assert(covered > 0.9 * 160 * 110)
  end
  assert(count == 22, count)
  -- Council of Thorns: tile 22,41 begins 309.33 yards west and 249.01 north of the plan's middle.
  local p = Maps.Pieces(3347, -10, -10, 10, 10)[1]
  assert(p[1] == 7268900 and math.abs(p[6] - 299.33 / 533.3333) < 0.0001 and math.abs(p[8] - 239.01 / 533.3333) < 0.0001)
  assert(not Maps.Pieces(1, -10, -10, 10, 10) and not Maps.PlaceName(1), "an unknown boss keeps the outline")
  assert(not Maps.Pieces(1084, 900, 900, 1000, 1000), "outside the picture keeps the outline")
end)

-- The fixes from the review before the first release ------------------------------

test("no answer from the game at login: nothing is decided or claimed before it says", function()
  local WCL = load(nil, function() for i = 1, 5 do world.calls[i] = 0 end; world.logging = true end)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD", true)
  assert(not WCL.state.startedByUs and world.starts == 0)
  advance(20)
  assert(world.logging and not WCL.state.startedByUs, "a log that was already running isn't ours")
end)

test("a log that ended with the last session is never talked about as if it ran", function()
  local WCL = deadmines()
  local saved = _G.WowCoachCharDB
  assert(saved.startedByUs or saved.state)
  WCL = load(_G.WowCoachDB, function() leave(); for i = 1, 5 do world.calls[i] = 0 end end, false, saved)
  WCL.fire("PLAYER_ENTERING_WORLD", false, true)
  assert(not chatHas("recording will stop"))
  advance(20); assert(not WCL.state.startedByUs and not WCL.state.run and not chatHas("recording will stop"))
end)

test("a reload in the middle of the countdown goes on with what was left", function()
  local WCL = deadmines()
  leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(100)
  assert(world.logging)
  WCL = load(_G.WowCoachDB, function() leave() end, true, _G.WowCoachCharDB)
  WCL.fire("PLAYER_ENTERING_WORLD", false, true); advance(30)
  assert(not world.logging, "120 seconds in all, not from the start again")
end)

test("the recap counts neither bosses nor minutes outside", function()
  local WCL = deadmines()
  advance(300); leave(); WCL.fire("PLAYER_ENTERING_WORLD")
  advance(60); WCL.fire("ENCOUNTER_END", 9, "World boss", 1, 40, 1)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(WCL.state.run.kills == 0 and WCL.state.run.away == 60)
  advance(300)
  assert(WCL:RecapText():find("10 min", 1, true), WCL:RecapText())
end)

test("ask mode: the log of the last dungeon doesn't run on into the next", function()
  local WCL = deadmines()
  WCL.db.mode = "ask"
  enter("party", "Shadowfang Keep", 33); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(not world.logging)
end)

test("a rule that isn't one is dropped, a fight closes the settings", function()
  local WCL, ns = load({ rules = { a = "never", b = 5, [3] = "auto" } })
  assert(WCL.db.rules.b == nil and WCL.db.rules[3] == nil)
  ns.settingsWindow = fakeFrame(); ns.settingsWindow.shown = true
  WCL.fire("PLAYER_REGEN_DISABLED"); assert(not ns.settingsWindow.shown)
end)

local function limit() for i = 1, 5 do world.calls[i] = world.time end end

test("consent: the open world and a place that asks, also when the game refuses or waits", function()
  local WCL = deadmines()
  WCL.db.openWorld, WCL.db.mode = true, "ask"
  for key in pairs(WCL.CONTEXT_SETTING) do WCL.db[WCL.CONTEXT_SETTING[key]] = true end
  leave(); WCL.fire("PLAYER_ENTERING_WORLD"); assert(not world.logging, "the open world asks too")
  -- Refused: it tries again and doesn't count as a yes.
  WCL = deadmines(); WCL.db.mode = "ask"; world.rejectStop = true
  enter("party", "Shadowfang Keep", 33); WCL.fire("PLAYER_ENTERING_WORLD")
  for _ = 1, 20 do WCL.fire("ZONE_CHANGED_NEW_AREA"); advance(5) end
  assert(world.logging and #popups("WOWCOACH_ASK") == 0 and countChat("WoW is still recording") == 1 and not (WCL.state.run and WCL.state.run.key:find("33")))
  world.rejectStop = false; advance(15); assert(not world.logging and #popups("WOWCOACH_ASK") > 0)
  -- It had to wait, and the player is back where they said yes.
  WCL = deadmines(); WCL.db.mode = "ask"; limit()
  enter("party", "Shadowfang Keep", 33); WCL.fire("PLAYER_ENTERING_WORLD")
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD"); advance(30)
  assert(world.logging and world.starts == 1, "not stopped")
end)

test("a stop by hand holds: before the first answer, over a reload, after a fight", function()
  local WCL = load(nil, function() limit() end)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  WCL:Slash("stop"); advance(60); assert(world.starts == 0 and not world.logging)
  WCL = deadmines(); limit(); WCL:Slash("stop"); assert(world.logging)
  WCL = load(_G.WowCoachDB, function() enter("party", "The Deadmines", 36) end, true, _G.WowCoachCharDB)
  WCL.fire("PLAYER_ENTERING_WORLD", false, true); advance(30)
  assert(not world.logging, "a reload doesn't forget it")
  WCL = load(nil, function() world.inCombat = true end)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD"); assert(WCL.advancedPending)
  limit(); WCL:Slash("stop"); world.inCombat = false; WCL.fire("PLAYER_REGEN_ENABLED"); advance(40)
  assert(not world.logging and world.starts == 1, "not restarted for the advanced setting")
end)

test("a countdown that ended while the game was busy is still over after a reload", function()
  local WCL = deadmines()
  leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(119); limit(); advance(3); assert(world.logging)
  WCL = load(_G.WowCoachDB, function() leave() end, true, _G.WowCoachCharDB)
  WCL.fire("PLAYER_ENTERING_WORLD", false, true); advance(13); assert(not world.logging)
end)

test("nothing is decided before the game says whether this is a new login", function()
  local WCL = deadmines({ stopDelay = 0 })
  WCL = load(_G.WowCoachDB, function() leave() end, true, _G.WowCoachCharDB)
  WCL.fire("PLAYER_ALIVE"); assert(world.logging)
  WCL.fire("PLAYER_ENTERING_WORLD", true); advance(30); assert(world.logging, "somebody else's log")
end)

test("a corpse run through a recorded open world is one run, one timer and no lecture", function()
  local WCL = deadmines()
  WCL.db[WCL.CONTEXT_SETTING.none] = true
  advance(100); world.dead = true; leave(); WCL.fire("PLAYER_ENTERING_WORLD"); assert(WCL.state.run)
  world.dead = false; enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(WCL.state.run and world.starts == 1)
  advance(50); enter("party", "Shadowfang Keep", 33); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.time - WCL:RecordingSince() >= 150, "the log goes on, and so does its time")
  leave(); WCL.fire("PLAYER_ENTERING_WORLD"); WCL:Slash("stop"); world.chat = {}
  for _ = 1, 4 do WCL.fire("ZONE_CHANGED_NEW_AREA") end
  assert(countChat("not recording") <= 1)
  local state = WCL.ValidState({ run = { key = "a", started = 1, kills = 0, wipes = 0, deaths = 0, away = {} } })
  assert(not state.run)
end)

test("a log is never claimed on an old answer", function()
  -- The second half of a restart had to wait, and somebody else started one.
  local WCL = load(nil, function() world.inCombat, world.advanced = true, "0" end)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(world.logging and WCL.advancedPending)
  advance(20); for i = 1, 4 do world.calls[i] = world.time end
  world.inCombat = false; WCL.fire("PLAYER_REGEN_ENABLED"); assert(not world.logging, "off, and waiting for on")
  world.logging = true; advance(30)
  assert(not WCL.state.startedByUs); leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(200); assert(world.logging)
  -- A question the game didn't answer isn't an answer.
  WCL = load(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(20); limit()
  WCL.fire("ZONE_CHANGED_NEW_AREA"); assert(WCL.limitedUntil)
  advance(WCL.limitedUntil - world.time - 1); world.logging = true; WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(1.5); enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  advance(40); assert(not WCL.state.startedByUs, "theirs")
end)

test("a stop belongs to the place where it was said", function()
  -- /combatlog in one dungeon, confirmed only in the next.
  local WCL = deadmines(); advance(20); for i = 1, 4 do world.calls[i] = world.time end
  from(CHAT, off); assert(not world.logging)
  enter("party", "Shadowfang Keep", 33); WCL.fire("PLAYER_ENTERING_WORLD"); advance(40); WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(world.logging and not WCL:Remembers("manualOff", "party:33"))
  -- /wowcoach stop while waiting, then outside and a reload.
  WCL = deadmines(); advance(20); limit(); WCL:Slash("stop"); assert(world.logging)
  WCL = load(_G.WowCoachDB, function() leave() end, true, _G.WowCoachCharDB)
  WCL.fire("PLAYER_ENTERING_WORLD", false, true); advance(30); assert(not world.logging)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD"); advance(5); assert(not world.logging)
  -- It took effect before the reload.
  WCL = deadmines(); advance(20); limit(); WCL:Slash("stop"); world.logging = false
  WCL = load(_G.WowCoachDB, function() enter("party", "The Deadmines", 36) end, false, _G.WowCoachCharDB)
  WCL.fire("PLAYER_ENTERING_WORLD", false, true); advance(30); assert(not world.logging)
  -- A long time outside before it: still a new answer.
  WCL = load(nil, function() limit() end, false, { startedByUs = false, outsideAliveAt = 1 })
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD"); WCL:Slash("stop")
  advance(60); WCL.fire("ZONE_CHANGED_NEW_AREA"); assert(world.starts == 0)
  -- The open world's answer doesn't replace the dungeon's.
  WCL = deadmines(); WCL.db[WCL.CONTEXT_SETTING.none] = true; WCL:Slash("stop")
  leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(15); assert(world.logging); WCL:Slash("stop"); assert(not world.logging)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD"); advance(15); assert(not world.logging)
end)

test("another addon's stop never skips the question", function()
  -- "Keep recording": a log brought along is no yes for a place that asks.
  local WCL = deadmines({ stopWhen = "never" }); WCL.db.mode = "ask"
  enter("party", "Shadowfang Keep", 33); WCL.fire("PLAYER_ENTERING_WORLD"); advance(15); assert(world.logging)
  from(VIGIL, off); advance(15)
  assert(not world.logging and #popups("WOWCOACH_ASK") > 0, "asked first")
  -- Said yes here: then it comes back by itself.
  WCL = load({ mode = "ask" }); enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  WCL:AnswerAsk({ key = WCL.askingKey }, true); assert(world.logging); advance(15)
  from(VIGIL, off); advance(5); assert(world.logging)
  -- Stopped before a new login is through: last session's run doesn't come back.
  WCL = load({ mode = "ask" }, function() enter("party", "The Deadmines", 36) end, true, _G.WowCoachCharDB)
  world.logging = true; from(VIGIL, off); advance(5); WCL.fire("PLAYER_ENTERING_WORLD", true); advance(30)
  assert(not world.logging and world.starts == 0)
end)

test("what others did is settled by the game's first answer, where it happened", function()
  local function four() advance(20); for i = 1, 4 do world.calls[i] = world.time end end
  -- Off in one dungeon, and a normal look in the next one finds out first.
  local WCL = deadmines(); advance(20); limit(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(10); from(CHAT, off); assert(not world.logging)
  enter("party", "Shadowfang Keep", 33); WCL.fire("PLAYER_ENTERING_WORLD"); advance(30)
  assert(world.logging and WCL.state.startedByUs and not WCL:Remembers("manualOff", "party:33"))
  -- Another addon's stop, found out by a normal look: undone after the usual wait, and said.
  WCL = deadmines(); advance(20); limit(); WCL.fire("ZONE_CHANGED_NEW_AREA")
  advance(10); from(VIGIL, off); advance(1.5); WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(WCL.reclaimPending and not world.logging); advance(5); assert(world.logging and countChat("turned combat logging off") == 1)
  -- Off by hand and on by another addon before we could look: theirs.
  WCL = deadmines(); four(); from(CHAT, off); assert(WCL.outside)
  world.calls = {}; from(VIGIL, on); advance(12); assert(world.logging and not WCL.state.startedByUs)
  leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(200); assert(world.logging, "theirs goes on")
  -- Commands right after somebody else's call.
  WCL = load(); WCL.fire("PLAYER_ENTERING_WORLD"); four(); from(VIGIL, on); assert(world.logging)
  WCL:Slash("stop"); advance(40); assert(not world.logging, "stopped as soon as it can be")
  WCL = deadmines(); four(); from(CHAT, off); WCL:Slash("start"); advance(40); assert(world.logging and WCL:IsLogging())
  -- The player's stop while our restart waits, and over a reload.
  WCL = load(nil, function() world.inCombat, world.advanced = true, "0" end)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD"); advance(20); limit()
  world.inCombat = false; WCL.fire("PLAYER_REGEN_ENABLED"); advance(10); from(CHAT, off); advance(60)
  assert(not world.logging, "they turned it off")
  WCL = deadmines(); four(); from(CHAT, off); assert(WCL.state.stopSeen)
  WCL = load(_G.WowCoachDB, function() enter("party", "The Deadmines", 36) end, false, _G.WowCoachCharDB)
  WCL.fire("PLAYER_ENTERING_WORLD", false, true); advance(30); assert(not world.logging)
end)

test("others and our own log: reloads, repeated stops, changed settings", function()
  local function four() advance(20); for i = 1, 4 do world.calls[i] = world.time end end
  -- Stopped by hand, started by another addon, then a reload before we know.
  local WCL = deadmines(); four(); from(CHAT, off); world.calls = {}; from(VIGIL, on); assert(WCL.outside)
  WCL = load(_G.WowCoachDB, function() enter("party", "The Deadmines", 36) end, true, _G.WowCoachCharDB)
  WCL.fire("PLAYER_ENTERING_WORLD", false, true); leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(300); assert(world.logging, "theirs")
  -- The same without a reload: we know whose it is.
  WCL = deadmines(); four(); from(CHAT, off); world.calls = {}; from(VIGIL, on); advance(20); WCL.fire("ZONE_CHANGED_NEW_AREA")
  assert(world.logging and WCL.state.externalBy and not WCL.state.run)
  -- They change to "ask me" before an addon's stop is undone.
  WCL = deadmines(); advance(20); from(VIGIL, off); assert(WCL.reclaimPending); WCL.db.mode = "ask"; advance(10); assert(not world.logging)
  -- "/combatlog" and "/wowcoach stop" for the same log: the second is done with it.
  WCL = deadmines(); four(); from(CHAT, off); WCL:Slash("stop"); advance(60); assert(not WCL.state.stopAsked)
  advance(300); from(VIGIL, on); assert(world.logging); WCL.fire("ZONE_CHANGED_NEW_AREA"); advance(30); assert(world.logging, "not ours to stop")
  -- Another addon switches off what the player already switched off.
  WCL = deadmines(); four(); from(CHAT, off); from(VIGIL, off); advance(60); assert(not world.logging)
  -- "start" right after a reload.
  WCL = deadmines(); four(); from(CHAT, off); _G.WowCoachDB.mode = "off"
  WCL = load(_G.WowCoachDB, function() enter("party", "The Deadmines", 36); limit() end, false, _G.WowCoachCharDB)
  WCL.fire("PLAYER_ENTERING_WORLD", false, true); WCL:Slash("start"); advance(60); assert(world.logging and world.starts == 1)
  -- A restart that waits with its first half while the player says "only by hand".
  WCL = load({ stopWhen = "never" }, function() world.inCombat, world.advanced = true, "0" end)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD"); advance(20); limit()
  world.inCombat = false; WCL.fire("PLAYER_REGEN_ENABLED"); WCL.db.mode = "off"; advance(60); assert(world.starts == 1)
  -- An addon stops the log as the player comes in for a new visit.
  WCL = load({ mode = "ask", stopWhen = "never" }); enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  WCL:AnswerAsk({ key = WCL.askingKey }, true); leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(1200)
  enter("party", "The Deadmines", 36); from(VIGIL, off); advance(10); assert(not world.logging, "asked first")
end)

test("a stop that is confirmed late: whose log, and whose word counts", function()
  local function four() advance(20); for i = 1, 4 do world.calls[i] = world.time end end
  -- An addon's stop works, its start is refused: the run goes on as ours.
  local WCL = deadmines(); four(); local run = WCL.state.run; assert(run)
  from(VIGIL, off); from(VIGIL, on); assert(not world.logging); advance(40)
  assert(world.logging and WCL.state.startedByUs and WCL.state.run == run, "the same run")
  -- An addon's stop is refused, then the player's works: it stays off.
  WCL = deadmines(); advance(20); limit(); from(VIGIL, off); assert(world.logging)
  world.calls = {}; from(CHAT, off); assert(not world.logging); advance(60); assert(not world.logging, "the player's word")
end)

test("a yes is for one place and one visit", function()
  local ask = "WOWCOACH_ASK"
  local function yes(WCL) WCL:AnswerAsk({ key = WCL.askingKey }, true); assert(world.logging) end
  -- A restart that waits while the player switches to "only by hand".
  local WCL = load({ stopWhen = "never" }, function() world.inCombat, world.advanced = true, "0" end)
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD"); advance(20)
  for i = 1, 4 do world.calls[i] = world.time end
  world.inCombat = false; WCL.fire("PLAYER_REGEN_ENABLED"); assert(not world.logging)
  WCL.db.mode = "off"; advance(60); assert(not world.logging)
  -- The next visit to the same place, with a log that kept running.
  WCL = load({ mode = "ask", stopWhen = "never" }); enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD"); yes(WCL)
  leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(1200); enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD"); advance(15)
  assert(not WCL.state.run.agreed); from(VIGIL, off); advance(15); assert(not world.logging)
  -- A yes in the open world lasts when another addon turns the log off.
  WCL = load({ mode = "ask" }); WCL.db[WCL.CONTEXT_SETTING.none] = true; WCL.fire("PLAYER_ENTERING_WORLD"); yes(WCL)
  advance(15); from(VIGIL, off); advance(5); assert(world.logging)
  -- Another addon's own log ends: now it is time to ask.
  WCL = load({ mode = "ask" }); from(VIGIL, on); enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD"); advance(15)
  assert(#popups(ask) == 0); from(VIGIL, off); advance(5); assert(#popups(ask) > 0 and not world.logging)
  -- Starting outside says nothing about the dungeon.
  WCL = deadmines(); WCL:Slash("stop"); leave(); WCL.fire("PLAYER_ENTERING_WORLD"); WCL:Slash("start"); assert(world.logging)
  assert(WCL:Remembers("manualOff", "party:36"))
  -- Changed to "ask" while another addon's stop is being undone.
  WCL = deadmines(); advance(20); from(VIGIL, off); assert(WCL.reclaimPending); WCL.db.mode = "ask"; advance(15); assert(not world.logging)
  -- Refused in a dungeon and outside: said once each.
  WCL = deadmines(); WCL.db[WCL.CONTEXT_SETTING.none] = true; WCL:Slash("stop"); leave(); WCL.fire("PLAYER_ENTERING_WORLD"); advance(15)
  WCL:Slash("stop"); world.chat = {}
  for _ = 1, 5 do advance(5); WCL.fire("ZONE_CHANGED_NEW_AREA") end
  assert(countChat("not recording") <= 1, countChat("not recording"))
end)

local function planText(ns, body) return body .. "~" .. ns.Plan.Check(body) end

test("plans: who is seated, and which plan counts", function()
  local ns = {}
  assert(loadfile(ADDON_DIR .. "Plan.lua"))("WowCoach", ns)
  local P = ns.Plan
  local now = 1700000000
  -- Two people whose names have the same short check are still two people.
  assert(P.Mark("Jim Moon") ~= P.Mark("Leo Moon"))
  local jim, leo = { id = P.NewId(1, now, "Jim Moon"), rank = 1, by = "Jim Moon" }, { id = P.NewId(1, now, "Leo Moon"), rank = 1, by = "Leo Moon" }
  assert(P.Replaces(jim, leo) ~= P.Replaces(leo, jim), "everybody picks the same one")
  leo.id = jim.id
  assert(P.Replaces(jim, leo) ~= P.Replaces(leo, jim), "also with one id")
  assert(P.GoodId(jim.id, now) and P.GoodId(P.NewId(1, now + 200, "A"), now))
  for _, id in ipairs({ "19999999999aaaaaaaa", "x", "11700000000aaaaaaa", "11700000000AAAAAAAAA" }) do assert(not P.GoodId(id, now), id) end
  assert(not P.Read(planText(ns, "WC1~1.5~1~Boss~1.1.1.1~Boss,0,0,E;All,0,8,THMR~~Pull,0:00,,~")), "a boss is a whole number")
  -- One of two jobs only a mage can do; the mage was seated on the free one.
  local plan = assert(P.Read(planText(ns, "WC1~1~1~Boss~1.1.1.2~Boss,0,0,E;All,0,8,THMR~~Pull,0:00,,~1,R1,0,Any,,;1,R2,0,Sheep,,")))
  plan.jobs[2].classes = { MAGE = true }
  local raid = { { name = "Mage", class = "MAGE", role = "R" }, { name = "Hunter", class = "HUNTER", role = "R" } }
  local names = P.Fill(plan, raid)
  assert(names.R2 == "Mage" and names.R1 == "Hunter")
  names = P.Fill(plan, raid, { R1 = "Mage" })
  assert(names.R1 == "Mage" and not names.R2, "nobody the leader chose moves")
  -- Three seats, and only one way to fill them all.
  local three = assert(P.Read(planText(ns, "WC1~1~1~Boss~1.1.1.3~Boss,0,0,E;All,0,8,THMR~~Pull,0:00,,~1,R1,0,A,,,,MAG+HUN;1,R2,0,B,,,,MAG+ROG;1,R3,0,C,,,,MAG+ROG")))
  raid[3] = { name = "Rogue", class = "ROGUE", role = "R" }
  names = P.Fill(three, raid)
  assert(names.R1 == "Hunter" and names.R2 and names.R3, "somebody seated by the addon makes room")
  names = P.Fill(three, raid, { R1 = "Mage" })
  assert(names.R1 == "Mage" and names.R2 == "Rogue" and not names.R3)
  -- Two open jobs of one person that no role can do together: no error.
  local open = assert(P.Read(planText(ns, "WC1~1~1~Boss~1.1.1.2~Boss,0,0,E;All,0,8,THMR~~Pull,0:00,,~1,-,0,Any,,;1,-,0,Heal,,H")))
  assert(P.RoleFor(open, "J1") == "T" and P.RoleFor(open, "J2") == "H")
  open.jobs[1].seat, open.jobs[1].roles = "J2", "T"
  assert(not P.RoleFor(open, "J2"))
  local put, cannot = P.Put(open, raid, {}, "J2", "Hunter"); assert(put and cannot)
  -- A message box that stays empty never says that a plan is coming.
  local waiting = {}
  local parts = P.Pack(plan, {}, jim.id)
  for i, part in ipairs(parts) do
    if i < #parts then P.Take(waiting, "Jim", part, 1); assert(P.Coming(waiting, 2) and not P.Coming(waiting, 2 + P.WAIT)) end
  end
  assert(P.Take(waiting, "Jim", parts[#parts], 1) and not next(waiting))
end)

test("over the limit: a log somebody else starts while we wait is never ours", function()
  local WCL = load()
  for i = 1, 5 do world.calls[i] = world.time end
  WCL.known, WCL.logging = true, false
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  assert(not world.logging and WCL.retry)
  world.logging = true   -- a call our hook couldn't see the answer of
  advance(25)
  assert(world.starts == 0 and not WCL.state.startedByUs)
end)

test("over the limit: switched to Ask while we wait, so it asks", function()
  local WCL = load()
  for i = 1, 5 do world.calls[i] = world.time end
  WCL.known, WCL.logging = true, false
  enter("party", "The Deadmines", 36); WCL.fire("PLAYER_ENTERING_WORLD")
  WCL.db.mode = "ask"; advance(25)
  assert(not world.logging and #popups("WOWCOACH_ASK") > 0)
end)

-- A raid of three around the player, with the game's messages in world.sent.
local function inRaid(fn)
  reset()
  local keep = {}
  local function set(key, value) keep[#keep + 1] = { key, _G[key] }; _G[key] = value end
  local raid = { "Test Player", "Lea Der", "Rai Der" }
  world.sent, world.grouped, world.rank, world.sendAnswer = {}, true, { 0, 2, 0 }, 0
  set("C_ChatInfo", {
    RegisterAddonMessagePrefix = function() return 0 end,
    SendAddonMessage = function(_, m) if world.sendAnswer == 0 then table.insert(world.sent, m) end; return world.sendAnswer end,
    SendChatMessage = function(m) table.insert(world.sent, "chat " .. m) end,
    InChatMessagingLockdown = function() return world.locked or false end,
  })
  set("IsInGroup", function() return world.grouped end)
  set("IsInRaid", function() return world.grouped end)
  set("GetRaidRosterInfo", function(i) if world.grouped and raid[i] then return raid[i], world.rank[i], 1, 60, "Mage", "MAGE", "", true end end)
  set("UnitIsUnit", function(a) return a == "raid1" end)
  set("UnitIsGroupLeader", function() return world.rank[1] == 2 end)
  set("UnitIsGroupAssistant", function() return world.rank[1] == 1 end)
  set("UnitExists", function() return false end)
  set("GetServerTime", function() return 1700000000 + world.time end)
  set("UnitName", nil); set("UnitClass", nil)
  local ns, events = start(16001)
  local UI, P = ns.PlanUI, ns.Plan
  _G.UnitName = function(unit) if unit == "player" then return "Test", "Player" end local i = tonumber(tostring(unit):match("%d+")); return i and raid[i] end
  _G.UnitClass = function() return "Mage", "MAGE" end
  local text = planText(ns, "WC1~1~1~Test Boss~1.1.1.2~Boss,0,0,E;Tank,0,8,T;Group,0,-14,HMR~-30,-30;30,-30;30,30;-30,30~Pull,0:00," .. ("Stand still "):rep(14) .. "ok,;Move,1:00," .. ("Go left "):rep(20) .. "ok,,3:-14:5~1,R1,3,Kick,Then rest,,;2,R1,0,Run,,,,,,20:5;1,R2,0,Watch,,")
  local fire = function(event, ...) events.scripts.OnEvent(events, event, ...) end
  local function count(pattern) local n = 0; for _, m in ipairs(world.sent) do if m:find(pattern) then n = n + 1 end end return n end
  local ok, err = pcall(fn, UI, P, text, fire, count, ns)
  for i = #keep, 1, -1 do _G[keep[i][1]] = keep[i][2] end
  assert(ok, err)
end

test("sending: only to the group it was meant for, by who may, and repeats have a limit", function()
  inRaid(function(UI, P, text, fire, count)
    world.rank = { 2, 0, 0 }
    fire("GROUP_ROSTER_UPDATE"); UI:Show(); assert(UI:Open(text)); UI:Refresh()
    -- One piece goes out, then the game's lock holds the rest.
    local function begin()
      world.sent, world.locked = {}, false
      UI:Send(); if not UI.sending then UI:Send() end
      world.locked = true; advance(4)
      assert(UI.sending and UI.held and count("^P:") == 1, "the game's lock is respected")
    end
    -- Leaving in the middle: nothing goes on into the next group.
    begin()
    world.grouped = false; fire("GROUP_ROSTER_UPDATE"); assert(not UI.sending and not UI.out)
    world.locked, world.grouped = false, true
    fire("GROUP_ROSTER_UPDATE"); advance(30); assert(count("^P:") == 1)
    -- The same if one raid follows on the other.
    begin()
    fire("GROUP_LEFT", 1); assert(not UI.sending); world.locked = false
    fire("GROUP_ROSTER_UPDATE"); advance(30); assert(count("^P:") == 1)
    -- Demoted while it waits.
    begin()
    world.rank[1], world.locked = 0, false; advance(5)
    assert(count("^P:") == 1 and not UI.sending and UI.main.status:GetText():find("Only the raid leader", 1, true), UI.main.status:GetText())
    world.sent = {}
    world.rank[1] = 2
    UI:Send(); if not UI.sending then UI:Send() end
    advance(10); local parts = #UI.mine.parts
    assert(count("^P:") == parts, count("^P:") .. " of " .. parts)
    -- Two who ask one after the other get one repeat.
    advance(20)
    UI:OnMessage("WOWCOACHPLAN", "N:" .. UI.mine.from.id .. ":1", "RAID", "Rai-Der"); advance(4)
    assert(count("^P:") == parts + 1)
    UI:OnMessage("WOWCOACHPLAN", "N:" .. UI.mine.from.id .. ":1", "RAID", "Lea-Der"); advance(4)
    assert(count("^P:") == parts + 1)
    -- One raider who asks and asks gets a few repeats, not an endless one.
    for _ = 1, 100 do UI:OnMessage("WOWCOACHPLAN", "N:" .. UI.mine.from.id .. ":1", "RAID", "Rai-Der"); advance(6) end
    assert(count("^P:") <= parts + 14, count("^P:"))
    local before = count("^P:"); UI:OnMessage("WOWCOACHPLAN", "Q", "RAID", "Lea-Der"); advance(20)
    assert(count("^P:") > before, "somebody else still gets one")
    -- Who asks, or leaves, has no card right now.
    UI:OnMessage("WOWCOACHPLAN", "G:" .. UI.mine.from.id, "RAID", "Rai-Der"); assert(UI.mine.have["Rai Der"])
    UI:OnMessage("WOWCOACHPLAN", "Q", "RAID", "Rai-Der"); assert(not UI.mine.have["Rai Der"])
    UI.mine.have["Gone Der"] = true; fire("GROUP_ROSTER_UPDATE"); assert(not UI.mine.have["Gone Der"] and UI.mine.have["Test Player"])
    -- After our own reload somebody who comes late still gets it.
    local id = UI.mine.from.id
    UI.mine = nil; fire("PLAYER_ENTERING_WORLD", false, true)
    assert(UI.mine and UI.mine.from.id == id and #UI.mine.parts == parts, "kept over a reload")
    UI.mine = nil; world.time = world.time + 30000; fire("PLAYER_ENTERING_WORLD", false, true); assert(not UI.mine, "not the next day")
    world.time = world.time - 30000
    UI.mine = nil; world.rank[1] = 0; fire("PLAYER_ENTERING_WORLD", false, true); assert(not UI.mine, "not without the right to send")
    world.rank[1] = 2; fire("GROUP_LEFT", 1); fire("PLAYER_ENTERING_WORLD", false, true); assert(not UI.mine, "nor in another group")
  end)
end)

test("receiving: a plan from the future, a second copy, a card that isn't cut", function()
  inRaid(function(UI, P, text, fire, count)
    local function send(id, names, from)
      for _, part in ipairs(P.Pack(P.Read(text), names, id)) do UI:OnMessage("WOWCOACHPLAN", part, "RAID", from or "Lea-Der") end
    end
    fire("GROUP_ROSTER_UPDATE")
    send("19999999999aaaaaaaa", {}); assert(not UI.mine, "nobody can block every later plan")
    send(P.NewId(1, GetServerTime(), "Rai Der"), {}, "Rai-Der"); assert(not UI.mine, "only who may")
    send(P.NewId(1, GetServerTime(), "Lea Der"), { R1 = "Test Player", R2 = "Test" })
    assert(not UI.mine, "one person in two seats")
    -- Demoted a moment ago, and we didn't hear of it yet.
    local parts = P.Pack(P.Read(text), {}, P.NewId(1, GetServerTime(), "Lea Der"))
    for i, part in ipairs(parts) do
      if i == #parts then world.rank[2] = 0 end
      UI:OnMessage("WOWCOACHPLAN", part, "RAID", "Lea-Der")
    end
    assert(not UI.mine); world.rank[2] = 2; fire("GROUP_ROSTER_UPDATE")
    -- The answer doesn't get out: the next copy of the plan is a reason to say it again.
    world.sendAnswer = 5
    local id = P.NewId(2, GetServerTime(), "Lea Der")
    send(id, { R1 = "Test Player" }); advance(5)
    assert(UI.mine and UI.card.shown and count("^G:") == 0)
    world.sendAnswer = 0; UI.card:Hide(); advance(10)
    send(id, { R1 = "Test Player" }); advance(5)
    assert(count("^G:") == 1 and not UI.card.shown, "without opening the card again")
    -- The words of the card: whole sentences, and all of them.
    UI:ShowMine()
    local words = UI.card.jobs:GetText()
    assert(words:find("Kick. Then rest", 1, true) and words:find("Stand still", 1, true) and words:find("Go left", 1, true), words)
    -- A place of your own on the map is "You"; your group is only your group.
    local function labels(step)
      UI.card.step = step; UI.card:Step(0)
      local out = {}
      for _, d in ipairs(UI.card.map.dots) do if d.text.shown and d.text:GetText() ~= "" then out[#out + 1] = d.text:GetText() end end
      table.sort(out); return table.concat(out, "|")
    end
    assert(labels(1):find("You", 1, true) and not labels(1):find("Group", 1, true), labels(1))
    assert(labels(2):find("Group", 1, true) and labels(2):find("You", 1, true) and not labels(2):find("Run", 1, true), labels(2))
    -- Many words: the card stops growing and scrolls.
    UI.card.jobs.GetStringHeight = function() return 900 end
    UI:ShowMine()
    local card = UI.card
    assert(card.height == 640 and card.over > 0 and card.more.shown)
    for _ = 1, 40 do card:Scroll(1) end
    assert(card.scrolled == card.over and not card.more.shown and not card:Scroll(1))
  end)
end)

test("an ordinary raider's own draft is not on the small map, and saved lists have an end", function()
  inRaid(function(UI, P, text, fire)
    fire("GROUP_ROSTER_UPDATE"); UI:Show(); assert(UI:Open(text)); UI:Refresh()
    WowCoachPlanDB.pull = true
    UI:ShowPull(1); assert(not UI.pull)
    world.rank = { 2, 0, 0 }; UI:ShowPull(1); assert(not UI.pull, "a leader's neither")
    UI:Send(); if not UI.sending then UI:Send() end
    advance(15); UI:ShowPull(1); assert(UI.pull and UI.pull.shown)
    for i = 100, 180 do WowCoachPlanDB.plans[tostring(i)] = { text = "x", boss = "x", at = i }; WowCoachPlanDB.last[tostring(i)] = {} end
    UI:Open(text)
    local plans, last = 0, 0
    for _ in pairs(WowCoachPlanDB.plans) do plans = plans + 1 end
    for _ in pairs(WowCoachPlanDB.last) do last = last + 1 end
    assert(plans == 60 and last <= 60 and WowCoachPlanDB.plans["1"] and WowCoachPlanDB.plans["180"] and not WowCoachPlanDB.plans["100"])
  end)
end)

test("sending: nothing old after a reload, in another group, or for ever", function()
  inRaid(function(UI, P, text, fire, count)
    local plan = P.Read(text)
    local function msg(m, who) UI:OnMessage("WOWCOACHPLAN", m, "RAID", who or "Lea-Der") end
    local function id(n) return P.NewId(n, GetServerTime(), "Lea Der") end
    fire("GROUP_ROSTER_UPDATE")
    -- The confirmation of a plan doesn't go to the next group.
    for _, m in ipairs(P.Pack(plan, {}, id(1))) do msg(m) end
    fire("GROUP_LEFT", 1); fire("GROUP_ROSTER_UPDATE"); advance(5); assert(count("^G:") == 0)
    -- The game's lock lasts: the timer for missing pieces ends.
    world.locked = true; msg(P.Pack(plan, {}, id(2))[1]); advance(1500); assert(not next(UI.wants))
    world.locked = false; advance(30); assert(count("^Q") > 0, "then it asks for the whole plan")
    -- Nobody asks somebody who can't send any more.
    msg(P.Pack(plan, {}, id(3))[1]); assert(next(UI.wants)); world.rank[2] = 0
    fire("GROUP_ROSTER_UPDATE"); advance(40); assert(count("^N:") == 0 and not next(UI.wants))
    -- Ours was replaced: a reload doesn't bring it back.
    world.rank = { 2, 1, 0 }; fire("GROUP_ROSTER_UPDATE")
    UI:Show(); assert(UI:Open(text)); UI:Refresh(); UI:Send(); if not UI.sending then UI:Send() end
    advance(15); assert(UI.mine.parts and WowCoachPlanDB.sent)
    -- Forever asking gets a limited number of repeats.
    world.sent = {}
    for i = 1, 250 do msg("N:" .. UI.mine.from.id .. ":1", i % 2 == 0 and "Rai-Der" or "Lea-Der"); UI.mine.asks = {}; advance(1) end
    assert(count("^P:") > 5 and count("^P:") <= 20, count("^P:"))
    for _, m in ipairs(P.Pack(plan, {}, id(4))) do msg(m) end
    assert(UI.mine.from.by == "Lea Der" and not WowCoachPlanDB.sent)
  end)
end)

test("places to go to are marked where they are, with every number readable", function()
  inRaid(function(UI, P, text)
    UI:Show(); assert(UI:Open(text)); UI:Refresh()
    local map = UI.main.map
    local function look(xs)
      local moves, marked, badges, seen = {}, {}, {}, 0
      for i, x in ipairs(xs) do moves[i] = { number = i, x = x, y = 0 } end
      map:Draw(UI.plan, nil, nil, moves)
      for _, d in ipairs(map.dots) do
        if d.dot.shown then
          local px, py = d.dot.point[4], d.dot.point[5]
          assert(px > 0 and px < 640)
          local said = d.count.shown and tostring(d.count:GetText()) or ""
          for _ in said:gmatch("%d+") do seen = seen + 1 end
          if said ~= "" then
            for _, b in ipairs(badges) do assert((b[1] - px) ^ 2 + (b[2] - py) ^ 2 >= 22 ^ 2, "numbers cover each other") end
            badges[#badges + 1] = { px, py }
          end
          for i, m in ipairs(moves) do
            local x, y = map.at(m)
            if (x - px) ^ 2 + (y - py) ^ 2 < 50 then marked[i] = true end
          end
        end
      end
      assert(#marked == #xs and seen == #xs, #marked .. " places, " .. seen .. " numbers")
      return #badges
    end
    look({ -20, -18, -16, -14, 14, 16, 18, 20 })
    -- The same on a raider's card, where the map is small.
    UI:ShowDraft(); local big = map
    map = UI.card.map; assert(look({ -2, 2, 65 }) == 3)
    -- The numbers stand on their own sides of the boss.
    map:Draw(UI.plan, nil, nil, { { number = 1, x = -2, y = 0 }, { number = 2, x = 2, y = 0 }, { number = 3, x = 0, y = 65 } })
    local at = {}
    for _, d in ipairs(map.dots) do if d.count.shown and d.count:GetText() ~= "" then at[d.count:GetText()] = d.dot.point[4] end end
    local boss = map.at({ x = 0, y = 0 })
    assert(at["1"] < boss - 20 and at["2"] > boss + 20, at["1"] .. " " .. boss .. " " .. at["2"])
    map = big
    look({ 5, 5.1, 5.2 })   -- the same to the eye: one marker, all numbers
    -- Two sides of the boss are never one place, also on the small map.
    map.scale = nil
    assert(look({ -3, 3, 40 }) == 3)
  end)
end)

test("jobs: everybody who can is used, one person stands in one place, chat says when", function()
  local ns = {}; assert(loadfile(ADDON_DIR .. "Plan.lua"))("WowCoach", ns); local P = ns.Plan
  local function read(moments, jobs, spots)
    return assert(P.Read(planText(ns, "WC1~1~1~Test Boss~0.0.0.2~" .. (spots or "Boss,0,0,E;All,0,8,THMR") .. "~~" .. moments .. "~" .. jobs)))
  end
  local function person(name, class, offline) return { name = name, class = class, role = "R", offline = offline } end
  -- Three people, three jobs, and two have to move for the third.
  local plan = read("Pull,,,", "1,R1,0,One,,R,,MAG+HUN;1,R2,0,Two,,R,,HUN+WLK;1,-,0,Three,,R,,MAG")
  do
    local names = P.Fill(plan, { person("a", "MAGE"), person("b", "HUNTER"), person("c", "WARLOCK") })
    assert(names.R1 and names.R2 and names.J3 == "a", tostring(names.J3))
  end
  -- Nobody offline gets a new job by a swap.
  plan = read("Pull,,,", "1,R1,0,One,,;1,R2,0,Two,,")
  local names = P.Put(plan, { person("off", "HUNTER", true), person("on", "MAGE"), person("free", "WARLOCK") }, { R1 = "off", R2 = "on" }, "R1", "on")
  assert(names.R1 == "on" and names.R2 == "free", tostring(names.R2))
  -- Two jobs of one person at one moment.
  local doc = P.Edit.Open(read("Pull,,,", "1,R1,0,One,,,,,,-10:0;1,R2,0,Two,,,,,,10:0").text)
  P.Edit.SetSeat(doc, 2, "R1"); plan = assert(P.Read(P.Edit.Text(doc)))
  assert(plan.jobs[1].at.x == -10 and plan.jobs[2].at.x == -10)
  doc = P.Edit.Open(read("Pull,,,", "1,R1,0,One,,,,,,-10:0;1,R2,0,Two,,,,,,10:0").text)
  P.Edit.SetSeat(doc, 1, "R2"); assert(P.Read(P.Edit.Text(doc)).jobs[1].at.x == 10, "the place they already had")
  P.Edit.MovePerson(doc, 2, 5, 5); plan = assert(P.Read(P.Edit.Text(doc)))
  assert(plan.jobs[1].at.x == 5 and plan.jobs[2].at.x == 5)
  -- Yards are from the enemy that is named, and a moment says when it is.
  plan = read("Wave,0:10,,;Wave,0:40,,", "1,R1,0,Kick,,,,,,20:0;2,R1,0,Kick,,", "Left,20,0,E;Right,-20,0,E;All,0,8,THMR")
  local chat = table.concat(P.ChatLines(plan, { R1 = "a" }), "\n")
  assert(chat:find("Wave (0:10): Kick = a (about 0 yards from Left)", 1, true) and chat:find("Wave (0:40): Kick", 1, true), chat)
  -- Small steps: the number is never far from the place it means.
  local moments, jobs = {}, {}
  for i = 1, 6 do moments[i], jobs[i] = "M" .. i .. ",,,", i .. ",R1,0,Go,,,,,," .. (i + 1) .. ":0" end
  local at = {}
  for _, to in ipairs(P.Moves(read(table.concat(moments, ";"), table.concat(jobs, ";")), "R1", "R", true)) do
    at[to.number] = at[to.number] or to.x
    assert(math.abs(at[to.number] - to.x) < 2, to.number)
  end
end)

test("sending: the same order for all, counts after a reload, pieces lost in a pause", function()
  inRaid(function(UI, P, text, fire, count, ns)
    local plan = P.Read(text)
    local function msg(m, who) UI:OnMessage("WOWCOACHPLAN", m, "RAID", who or "Lea-Der") end
    -- A rank that changed on the way decides nothing.
    local a, b = { id = P.NewId(1, 1700000000, "Lea Der"), by = "Lea Der", rank = 2 }, { id = P.NewId(1, 1700000000, "Rai Der"), by = "Rai Der", rank = 1 }
    local first = P.Replaces(a, b); a.rank, b.rank = 1, 2; assert(P.Replaces(a, b) == first)
    fire("GROUP_ROSTER_UPDATE")
    local id = P.NewId(1, GetServerTime(), "Lea Der")
    for _, m in ipairs(P.Pack(plan, {}, id)) do msg(m) end
    advance(5); assert(count("^G:") == 1); msg("G:" .. id, "Test-Player")
    UI.card.ok.scripts.OnClick(); world.sent = {}
    -- The sender reloaded and asks: everybody says again what they have.
    msg("Q"); msg("Q"); advance(10); assert(count("^R:") == 1 and count("^G:") == 0)
    -- Leaving ends "your job" too.
    fire("GROUP_LEFT", 1); UI:Command("myjob"); assert(not UI.card.shown); fire("GROUP_ROSTER_UPDATE")
    -- A piece asked for while ours waits for the end of a fight.
    world.rank = { 2, 1, 0 }; fire("GROUP_ROSTER_UPDATE"); UI:Show(); assert(UI:Open(text)); UI:Refresh()
    UI:Send(); if not UI.sending then UI:Send() end
    local out = UI.out
    msg("N:" .. out.from.id .. ":1"); assert(out.missed[1])
    advance(30); assert(count("^P:%w+:1:") == 2, "sent again")
    -- Demoted after the last piece: it did go out.
    world.sent = {}; UI:Send(); if not UI.sending then UI:Send() end
    out = UI.out
    local parts = #P.Pack(out.plan, out.names, out.from.id)
    for _ = 1, 400 do if count("^P:" .. out.from.id) >= parts then break end advance(0.1) end
    world.rank[1] = 0; advance(5); assert(UI.mine == out)
    world.rank[1] = 2
    -- The count follows who leaves.
    msg("R:" .. out.from.id, "Rai-Der"); UI.main:Show(); UI:ShowHave()
    local said = UI.main.status:GetText(); assert(said:find("1 pressed", 1, true), said)
    local name = GetRaidRosterInfo
    _G.GetRaidRosterInfo = function(i) if i ~= 3 then return name(i) end end
    fire("GROUP_ROSTER_UPDATE"); _G.GetRaidRosterInfo = name
    assert(UI.main.status:GetText():find("0 pressed", 1, true), UI.main.status:GetText())
    -- A new login: maybe another group.
    assert(WowCoachPlanDB.sent); fire("PLAYER_ENTERING_WORLD", true, false); assert(not WowCoachPlanDB.sent)
  end)
end)

test("editing: roles take their jobs along, lines stay apart, a job keeps its person", function()
  inRaid(function(UI, P, text, fire, count, ns)
    assert(loadfile(ADDON_DIR .. "PlanEditor.lua"))("WowCoach", ns)
    local function open(spots, moments, jobs)
      WowCoachPlanDB = nil; UI:Show()
      local plan = assert(UI:Open(planText(ns, "WC1~1~1~Test Boss~0.0.0.2~" .. spots .. "~~" .. moments .. "~" .. jobs))); UI:Refresh()
      return plan
    end
    open("Boss,0,0,E;Stack,0,8,THMR;Far,0,-20,", "Wave,,,", "1,R1,2,Go,,;1,R2,3,Stay,,")
    UI:Change(function(doc) P.Edit.SetRole(doc, 3, "R") end)
    assert(P.SpotOf(UI.plan, "R1").label == "Far" and P.SpotOf(UI.plan, "R2").label == "Far")
    UI:Change(function(doc) P.Edit.Set(doc.moments[1], 3, "Soak group 1\n2 healers stay out") end)
    assert(UI.plan.moments[1].note == "Soak group 1 2 healers stay out", UI.plan.moments[1].note)
    -- Text saved before with two places for one person at one moment.
    local plan = open("Boss,0,0,E;All,0,8,THMR", "Wave,,,", "1,R1,0,A,,,,,,-10:0;1,R1,0,B,,,,,,30:0")
    assert(plan.jobs[1].at.x == -10 and plan.jobs[2].at.x == -10)
    -- The only person of an open job goes with it to a seat, and Undo keeps a later choice.
    open("Boss,0,0,E;All,0,8,THMR", "Wave,,,", "1,-,0,One,,")
    UI:Pick("J1", "Rai Der"); UI:Change(function(doc) P.Edit.SetSeat(doc, 1, "R1") end)
    assert(UI.names.R1 == "Rai Der", tostring(UI.names.R1))
    UI:Pick("R1", "Lea Der"); UI:Undo(); assert(UI.names.J1 == "Lea Der", tostring(UI.names.J1))
    -- Long times stay different in chat.
    plan = open("Boss,0,0,E;All,0,8,THMR", "Wave,When the boss reaches 75%,,;Wave,When the boss reaches 25%,,", "1,R1,0,Kick,,;2,R1,0,Kick,,")
    local chat = table.concat(P.ChatLines(plan, {}), "\n"); assert(chat:find("75%%") and chat:find("25%%"), chat)
    -- A raider reads the time too.
    assert(UI:CardLines(plan, { R1 = "Test Player" }, "Test Player")[1]:find("75%%"))
    -- The same words for two groups are two jobs.
    local two = open("Boss,0,0,E;Left,-10,0,THMR;Right,10,0,", "Wave,,,", "1,-,2,Soak,,;1,-,3,Soak,,")
    UI:Pick("J1", "Lea Der"); UI:Pick("J2", "Rai Der")
    UI:Change(function(doc) P.Edit.RemoveJob(doc, 1) end); UI:StartOver()
    assert(UI.names.J2 == "Rai Der" and UI.names.J1 ~= "Rai Der", tostring(UI.names.J1))
  end)
end)

test("groups: nothing crosses over, counts are true, wishes in a fight come true after it", function()
  inRaid(function(UI, P, text, fire, count, ns)
    assert(loadfile(ADDON_DIR .. "PlanEditor.lua"))("WowCoach", ns)
    local plan = P.Read(text)
    local function msg(m, who) UI:OnMessage("WOWCOACHPLAN", m, "RAID", who or "Lea-Der") end
    local function recv(n, names) for _, m in ipairs(P.Pack(plan, names or {}, P.NewId(n, GetServerTime(), "Lea Der"))) do msg(m) end end
    fire("GROUP_ROSTER_UPDATE")
    -- The confirmation that waited for the end of a fight, and another group.
    recv(1); world.inCombat = true; fire("PLAYER_REGEN_DISABLED"); advance(3); assert(UI.owed)
    UI:Command("myjob"); world.inCombat = false; fire("PLAYER_REGEN_ENABLED"); assert(UI.card.shown, "their card, as they asked")
    fire("GROUP_LEFT", 1); fire("GROUP_ROSTER_UPDATE"); advance(5); assert(count("^G:") == 0)
    -- The leader's own preview doesn't answer for an old plan either.
    recv(2, { R1 = "Test Player" }); UI:Show(); assert(UI:Open(text)); UI.names = { R1 = "Test Player" }
    fire("GROUP_LEFT", 1); UI:ShowDraft(); assert(not UI.card.planId); UI.card:Hide()
    fire("GROUP_ROSTER_UPDATE")
    -- Two reloads of the sender: two answers.
    recv(3); advance(5); world.sent = {}
    msg("Q:1"); msg("Q:1"); advance(8); msg("Q:2"); advance(8); assert(count("^G:") == 2, count("^G:"))
    -- Our second question isn't the same as the first, so a lost answer comes again.
    local had = UI.mine.restored; UI.mine.restored = true
    world.sent = {}; UI:Ask(); advance(200); local asked = {}; UI.mine.restored = had
    for _, m in ipairs(world.sent) do if m:find("^Q:") then asked[#asked + 1] = m end end
    assert(#asked == 2 and asked[1] ~= asked[2], table.concat(asked, " "))
    -- Two plans close together, then a fight: only the one that counts is confirmed.
    advance(200); local random = math.random; math.random = function() return 0.9 end; recv(4, { R1 = "Test Player" }); advance(1)
    math.random = function() return 0.1 end; recv(5, { R2 = "Test Player" }); math.random = random; world.inCombat = true; fire("PLAYER_REGEN_DISABLED"); advance(0.4); advance(5)
    assert(UI.owed and UI.owed:find(UI.mine.id, 1, true)); world.sent = {}
    world.inCombat = false; fire("PLAYER_REGEN_ENABLED"); advance(5); assert(count("^G:" .. UI.mine.id) == 1 and count("^G:") == 1)
    -- Nobody writes counts into the chat of a leader whose window is closed.
    world.rank = { 2, 1, 0 }; fire("GROUP_ROSTER_UPDATE"); UI:Show(); UI:Open(text); UI:Refresh()
    UI:Send(); if not UI.sending then UI:Send() end
    advance(15); msg("G:" .. UI.mine.from.id); assert(UI.counted)
    UI.main:Hide(); local said = #world.chat
    for _ = 1, 5 do fire("GROUP_ROSTER_UPDATE") end
    assert(#world.chat == said)
    -- Whoever asks for the plan again has none right now.
    UI.main:Show(); UI:ShowHave(); assert(UI.main.status:GetText():find("2 of 3", 1, true)); msg("Q:9")
    assert(UI.main.status:GetText():find("1 of 3", 1, true))
    -- An older repeat that waits doesn't swallow what the new plan is asked for.
    UI:Send(); if not UI.sending then UI:Send() end
    local out = UI.out; msg("N:" .. out.from.id .. ":1"); advance(30); assert(count("^P:" .. out.from.id .. ":1:") == 2)
    -- Posted, and somebody leaves in the last moment: next week as it was posted.
    local names = {}; for seat, name in pairs(UI.names) do names[seat] = name end
    UI:Post(); if not UI.sending then UI:Post() end
    local lines = #P.ChatLines(UI.plan, UI.names, function(n) return n end); world.last = nil
    for _ = 1, 400 do if count("^chat") >= lines then break end advance(0.1) end
    UI.names = {}; advance(5)
    for seat, name in pairs(names) do assert(WowCoachPlanDB.last["1"][seat] == name) end
    -- A card over a drag: the map shows the plan again, and no list stays open.
    UI:Refresh(); UI:Edit(true); UI.main.editor.seats:Show()
    UI.press = { points = {}, moved = true, group = 1, x = 0, y = 0 }; local drawn
    local draw = UI.main.map.Draw; UI.main.map.Draw = function(m, shown, ...) drawn = shown; return draw(m, shown, ...) end
    advance(400); recv(4); assert(UI.card.shown and drawn == UI.plan and not UI.press)
    UI.card:Hide(); UI.main.editor.seats:Show(); advance(5); recv(5, { R1 = "Test Player" })
    assert(UI.card.shown and not UI.main.editor.seats.shown)
    -- Another group: no count of the last one.
    UI:ShowHave(); UI.counted = true; UI.main.status:SetText("3 of 3 have the plan"); fire("GROUP_LEFT", 1)
    assert(UI.main.status:GetText() == "")
    assert(UI.token and #UI.token > 0)
  end)
end)

test("the last review: seats, groups and names that stay right", function()
  inRaid(function(UI, P, text, fire, count, ns)
    assert(loadfile(ADDON_DIR .. "PlanEditor.lua"))("WowCoach", ns)
    local function open(spots, jobs, moments, keep)
      if not keep then WowCoachPlanDB = nil end
      UI:Show()
      local plan = assert(UI:Open(planText(ns, "WC1~1~1~Test Boss~0.2.0.3~" .. spots .. "~~" .. (moments or "Wave,,,") .. "~" .. jobs))); UI:Refresh()
      return plan
    end
    -- An open job for healers, done by somebody the game calls a damage dealer.
    local plan = open("Boss,0,0,E;West,-20,0,TMH;East,20,0,R", "1,-,0,Dispel,,H")
    assert(P.PlaceOf(plan, "J1", "R", true).label == "West" and P.PlaceOf(plan, "R1", "R", true).label == "East")
    -- A group of its own survives a role that comes and goes.
    open("Boss,0,0,E;West,-20,0,THMR;East,20,0,", "1,R1,2,A,,;1,R2,3,B,,")
    for _, to in ipairs({ 3, 2 }) do UI:Change(function(doc) P.Edit.SetRole(doc, to, "R") end) end
    assert(P.SpotOf(UI.plan, "R1").label == "West" and P.SpotOf(UI.plan, "R2").label == "East")
    -- A job moves to a seat somebody else had: also after opening the plan again.
    for _, seats in ipairs({ { "R1", "R2" }, { "R2", "R1" }, { "R1", "R3" }, { "R3", "R1" }, { "R3", "R2" } }) do
      open("Boss,0,0,E;All,0,8,THMR", "1," .. seats[1] .. ",0,Kick,,;1," .. seats[2] .. ",0,Soak,,")
      UI:Pick(seats[1], "Lea Der"); UI:Pick(seats[2], "Rai Der")
      UI:Change(function(doc) P.Edit.RemoveJob(doc, 2) end); UI:Change(function(doc) P.Edit.SetSeat(doc, 1, seats[2]) end)
      assert(UI.names[seats[2]] == "Lea Der"); UI:Open(UI.plan.text); assert(UI.names[seats[2]] == "Lea Der", seats[2])
    end
    -- A hidden second place doesn't come back when the first job goes.
    open("Boss,0,0,E;All,0,8,THMR", "1,R1,0,A,,,,,,-10:0;1,R1,0,B,,,,,,30:0")
    UI:Change(function(doc) P.Edit.RemoveJob(doc, 1) end); assert(UI.plan.jobs[1].at.x == -10)
    -- Chat says which side.
    plan = open("Boss,0,0,E;All,0,8,THMR;West,-10,0,;East,10,0,", "1,-,3,Soak,,;1,-,4,Soak,,")
    local chat = table.concat(P.ChatLines(plan, {}), "\n"); assert(chat:find("(West)", 1, true) and chat:find("(East)", 1, true), chat)
    -- Start over after dragging the group: the job keeps its person.
    open("Boss,0,0,E;All,0,8,THMR;West,-10,0,", "1,-,3,Soak,,")
    UI:Pick("J1", "Lea Der"); UI:Change(function(doc) P.Edit.MoveGroup(doc, 3, 0, -12, 0) end); UI:StartOver()
    assert(UI.names.J1 == "Lea Der" and WowCoachPlanDB.last["1"].J1 == "Lea Der")
    -- Your own place isn't averaged with another group's.
    plan = open("Boss,0,0,E;Left,-4,0,THM;Right,4,0,R;Far,0,65,", "1,R1,2,Soak,,")
    UI:ShowCard(plan, { R1 = "Test Player" }, "Test Player", nil)
    local map, right = UI.card.map, false
    for _, d in ipairs(map.dots) do
      if d.dot.shown and tostring(d.text:GetText()):find("You", 1, true) then right = math.abs(d.dot.point[4] - map.at({ x = -4, y = 0 })) < 1 end
    end
    assert(right); UI.card:Hide()
    plan = open("Boss,0,0,E;Left,-4,0,THM;Right,4,0,R;Far,0,65,", "1,R1,3,Soak,,")
    UI:ShowCard(plan, { R1 = "Test Player" }, "Test Player", nil); right = false
    for _, d in ipairs(map.dots) do
      if d.dot.shown and tostring(d.text:GetText()):find("You", 1, true) then right = math.abs(d.dot.point[4] - map.at({ x = 4, y = 0 })) < 1 end
    end
    assert(right, "also when the other group comes first"); UI.card:Hide()
    -- The note says when as well.
    plan = open("Boss,0,0,E;All,0,8,THMR", "1,R1,0,A,,", "Curse,0:20,,;Curse,1:10,Everyone stack,")
    assert(table.concat(UI:CardLines(plan, {}, "Test Player"), "\n"):find("Curse 1:10", 1, true))
    -- Two new moments change places: the fields belong to the one that is selected.
    UI:Edit(true); UI:Change(function(doc) P.Edit.AddMoment(doc, 2) end); UI:Change(function(doc) P.Edit.AddMoment(doc, 3) end)
    UI.view = 5; UI:Refresh(); local drawn; local refresh = UI.Refresh
    UI.Refresh = function(...) drawn = true; return refresh(...) end
    UI:Shift(-1); UI.Refresh = refresh; assert(UI.view == 4 and drawn); UI:Edit(false)
    -- Undo to a wider plan while editing: every group is on the map.
    open("Boss,0,0,E;West,-40,0,THM;East,40,0,R", "1,R1,0,A,,")
    open("Boss,0,0,E;All,0,8,THMR", "1,R1,0,A,,", nil, true)
    UI:Edit(true); UI:Undo()
    local x = UI.main.map.at({ x = -40, y = 0 }); assert(x > 0 and x < 640, x); UI:Edit(false)
    -- A refused send leaves last week's names alone.
    world.rank = { 2, 1, 0 }; fire("GROUP_ROSTER_UPDATE")
    open("Boss,0,0,E;All,0,8,THMR", "1,R1,0,A,,"); WowCoachPlanDB.last["1"] = { R1 = "Gone Player" }
    world.sendAnswer = 1; UI:Send(); if not UI.sending then UI:Send() end
    advance(30); assert(WowCoachPlanDB.last["1"].R1 == "Gone Player"); world.sendAnswer = 0
    -- Leaving with the window closed says nothing empty.
    UI:Send(); if not UI.sending then UI:Send() end
    advance(15); UI:ShowHave(); assert(UI.counted); UI.main:Hide(); local said = #world.chat
    fire("GROUP_LEFT", 1); for i = said + 1, #world.chat do assert(not tostring(world.chat[i]):find("|r $"), "an empty line") end
    -- Joining during a loading screen: the old group's plan doesn't count.
    assert(UI.mine and UI.mine.over); fire("PLAYER_ENTERING_WORLD", false, false); assert(UI.mine == nil)
    -- Two requests in one fight: both happen.
    world.inCombat = true; fire("PLAYER_REGEN_DISABLED"); local ran = {}
    local command = UI.Command; UI:Command("plancheck"); UI:Command("plan"); UI:Command("plan")
    UI.Command = function(_, c) ran[#ran + 1] = c end
    world.inCombat = false; fire("PLAYER_REGEN_ENABLED"); UI.Command = command
    assert(table.concat(ran, ",") == "plancheck,plan", table.concat(ran, ","))
  end)
end)

test("roles, chat and names after the fifth review", function()
  inRaid(function(UI, P, text, fire, count, ns)
    assert(loadfile(ADDON_DIR .. "PlanEditor.lua"))("WowCoach", ns)
    local function open(spots, jobs, moments, boss)
      WowCoachPlanDB = nil; UI:Show()
      local plan = assert(UI:Open(planText(ns, "WC1~" .. (boss or 1) .. "~1~Test Boss~0.2.0.3~" .. spots .. "~~" .. (moments or "Wave,,,") .. "~" .. jobs))); UI:Refresh()
      return plan
    end
    local function role(to, r) UI:Change(function(doc) P.Edit.SetRole(doc, to, r) end) end
    local function where(seat) return P.SpotOf(UI.plan, seat).label end
    -- Healers come and go: the ranged player's job still follows the ranged group.
    open("Boss,0,0,E;West,-20,0,TMR;East,20,0,H", "1,R1,2,Kick,,"); role(2, "H"); role(3, "R"); assert(where("R1") == "East")
    open("Boss,0,0,E;West,-20,0,THM;East,20,0,R", "1,R1,3,Kick,,"); role(3, "H"); role(2, "R"); assert(where("R1") == "West")
    -- A group for one job alone: over a changed note, a reload and Undo.
    open("Boss,0,0,E;West,-20,0,THMR;East,20,0,", "1,R1,2,A,,;1,R2,3,B,,"); role(3, "R")
    UI:Change(function(doc) P.Edit.Set(doc.jobs[2], 5, "First cast") end)
    assert(UI:Open(UI.plan.text)); role(2, "R"); assert(where("R1") == "West" and where("R2") == "East")
    -- Chat names the one place the card names.
    local function chat(plan) return table.concat(P.ChatLines(plan, { R1 = "Ari" }), "\n") end
    local said = chat(open("Boss,0,0,E;All,0,8,THMR;West,-10,0,;East,10,0,", "1,R1,3,Kick,,;1,R1,4,Soak,,"))
    assert(said:find("Kick = Ari (West), Soak = Ari (West)", 1, true), said)
    said = chat(open("Boss,0,0,E;All,0,8,THMR;West,-10,0,", "1,R1,3,Kick,,;1,R1,0,Soak,,,,,,20:0"))
    assert(not said:find("West", 1, true), said)
    -- Also to which side: on a real map the compass, else where on the drawing.
    ns.PlanMaps = ns.PlanMaps or assert(loadfile(ADDON_DIR .. "PlanMaps.lua"))("WowCoach", {})
    local two = "1,R1,0,A,,,,,,-10:0;1,R2,0,B,,,,,,0:10"
    said = chat(open("Boss,0,0,E;All,0,8,THMR", two, nil, 3346))
    assert(said:find("10 yards west of Boss", 1, true) and said:find("10 yards south of Boss", 1, true), said)
    said = chat(open("Boss,0,0,E;All,0,8,THMR", two))
    assert(said:find("10 yards from Boss, left on the map", 1, true) and said:find("10 yards from Boss, bottom on the map", 1, true), said)
    -- Long times stay whole; if they can't, the lines have a number.
    local long = "After the second set of adds dies and both tanks have swapped back to their first targets at boss health "
    said = chat(open("Boss,0,0,E;All,0,8,THMR", "1,R1,0,A,,;2,R1,0,A,,", "Wave," .. long .. "35%,,;Wave," .. long .. "30%,,"))
    assert(said:find("35%)", 1, true) and said:find("30%)", 1, true), said)
    said = chat(open("Boss,0,0,E;All,0,8,THMR", "1,R1,0,A,,;2,R1,0,A,,", ("Wave "):rep(8) .. "," .. long .. long .. "35%,,;" .. ("Wave "):rep(8) .. "," .. long .. long .. "30%,,"))
    assert(said:find("#1: ", 1, true) and said:find("#2: ", 1, true), said)
    for line in said:gmatch("[^\n]+") do assert(#line <= P.CHAT_SIZE) end
    said = chat(open("Boss,0,0,E;All,0,8,THMR", "1,R1,0,Kick,,", ("Title "):rep(15) .. "," .. ("when "):rep(16) .. "35%,,"))
    assert(said:find("35%): Kick = Ari", 1, true), said)
    -- Whole headings never make a plan too long to post.
    local rows, jobs = {}, {}
    for i = 1, 8 do
      rows[i] = ("Title "):rep(6) .. "," .. ("when "):rep(34) .. ",Go now,"
      for _, seat in ipairs({ "R1", "R2", "R3", "H1" }) do jobs[#jobs + 1] = i .. "," .. seat .. ",0,Kick it now,," end
    end
    assert(#P.ChatLines(open("Boss,0,0,E;All,0,8,THMR", table.concat(jobs, ";"), table.concat(rows, ";")), {}) <= 25)
    -- Very many moves: groups that stay where the moment above sent them are not told one by one, but only if all of it is too long.
    local function moving(label, small)
      local spots, rows = { "Boss,0,0,E" }, {}
      for i = 1, 11 do spots[i + 1] = label .. " " .. i .. "," .. i .. ",20," .. (i == 1 and "THMR" or "") end
      for m = 1, 8 do
        local moves = {}
        for i = 1, 11 do moves[i] = (i + 1) .. ":" .. i .. ":-" .. (m > 1 and m < 5 and 40 or 20 + m) end
        -- Less than a yard from its own place, to one side and to the other.
        if small then moves[11] = "12:" .. (m % 2 == 0 and "10:20" or "11:21"); spots[12] = "Few,10.5,20.5," end
        rows[m] = "Wave " .. m .. ",,,," .. table.concat(moves, "+")
      end
      return P.ChatLines(open(table.concat(spots, ";"), "1,R1,0,Kick,,", table.concat(rows, ";")), {})
    end
    said = moving("Group"); assert(#said <= P.MAX_LINES and not table.concat(said, "\n"):find("Groups stay", 1, true))
    said = moving("The people of the seventh and eighth group"); assert(#said <= P.MAX_LINES, #said)
    said = table.concat(said, "\n")
    local _, stay = said:gsub("Groups stay where the last moment sent them", ""); assert(stay == 2, stay)
    assert(said:find("Wave 3: Groups stay", 1, true) and said:find("Wave 4: Groups stay", 1, true) and said:find("Wave 5: The people", 1, true), said)
    said = table.concat(moving("The people of the seventh and eighth group", true), "\n")
    assert(not said:find("Groups stay", 1, true), "a small step is a step")
    -- Of two equal jobs only the second has a person: the one that is left is theirs.
    local soak = "1,-,0,Soak,,"
    local from, to = open("Boss,0,0,E;All,0,8,THMR", soak .. ";" .. soak), open("Boss,0,0,E;All,0,8,THMR", soak)
    assert(UI.Carry(from, to, { J2 = "Rai Der" }).J1 == "Rai Der")
    -- The same job for other classes is another job.
    local kinds = "1,-,0,Dispel,,,,DRU;1,-,0,Dispel,,,,MAG"
    from, to = open("Boss,0,0,E;All,0,8,THMR", kinds), open("Boss,0,0,E;All,0,8,THMR", kinds, "Wave,,Now,")
    local got = UI.Carry(from, to, { J2 = "Rai Der" }); assert(got.J2 == "Rai Der" and not got.J1)
    -- A number never covers your own marker.
    local map = UI.main.map
    to = open("Boss,0,0,E;All,0,13,THMR", soak); UI:ShowCard(to, { J1 = "Test Player" }, "Test Player", nil); map = UI.card.map
    map:Draw(to, to.home.T, nil, { { number = 1, x = 0, y = 8 }, { number = 2, x = 0, y = 4 } })
    local you, spots = nil, {}
    for _, d in ipairs(map.dots) do
      if d.dot.shown then
        if tostring(d.text:GetText()):find("You", 1, true) then you = d.dot.point elseif (d.count:GetText() or "") ~= "" then spots[#spots + 1] = d.dot.point end
      end
    end
    assert(you and #spots == 2)
    for _, q in ipairs(spots) do assert((q[4] - you[4]) ^ 2 + (q[5] - you[5]) ^ 2 >= 20 ^ 2, "covered") end; UI.card:Hide()
    -- The first send of a plan, and a job deleted meanwhile: names stay with their jobs.
    world.rank = { 2, 1, 0 }; fire("GROUP_ROSTER_UPDATE")
    local note = ("Stand still "):rep(20)
    open("Boss,0,0,E;All,0,8,THMR", "1,-,0,Kick,,;1,-,0,Soak,,", "Wave,," .. note .. ",;Two,," .. note .. ",;Three,," .. note .. ",;Four,," .. note .. ",;Five,," .. note .. ",;Six,," .. note .. ",")
    UI.names = { J1 = "Test Player", J2 = "Lea Der" }
    UI:Send(); if not UI.sending then UI:Send() end
    assert(UI.sending); UI:Change(function(doc) P.Edit.RemoveJob(doc, 1) end); assert(UI.names.J1 == "Lea Der" and UI.sending)
    advance(60); assert(not UI.sending); UI:Open(UI.plan.text); assert(UI.names.J1 == "Lea Der", tostring(UI.names.J1))
    -- The same after an Undo before the first send.
    local function many() return "Wave,," .. note .. ",;Two,," .. note .. ",;Three,," .. note .. ",;Four,," .. note .. ",;Five,," .. note .. ",;Six,," .. note .. "," end
    local function send() UI:Send(); if not UI.sending then UI:Send() end end
    open("Boss,0,0,E;All,0,8,THMR", "1,-,0,Kick,,;1,-,0,Soak,,", many())
    UI:Change(function(doc) P.Edit.Set(doc.jobs[1], 5, "Now") end); UI:Undo(); UI.names = { J1 = "Test Player", J2 = "Lea Der" }
    send(); advance(2); assert(UI.sending); UI:Change(function(doc) P.Edit.RemoveJob(doc, 1) end)
    advance(60); assert(not UI.sending); UI:Open(UI.plan.text); assert(UI.names.J1 == "Lea Der", tostring(UI.names.J1))
    -- An Undo during the send: nothing is kept for rows that aren't there any more.
    open("Boss,0,0,E;All,0,8,THMR", "1,-,0,Kick,,;1,-,0,Soak,,", many()); UI.names = { J1 = "Test Player", J2 = "Lea Der" }
    send(); UI:Change(function(doc) P.Edit.RemoveJob(doc, 1) end); UI:Undo(); advance(60)
    assert(not UI.sending and (WowCoachPlanDB.last["1"] or {}).J1 ~= "Lea Der")
    -- An Undo after the send, of a change made during it.
    open("Boss,0,0,E;All,0,8,THMR", "1,-,0,Kick,,;1,-,0,Soak,,", many()); UI.names = { J1 = "Test Player", J2 = "Lea Der" }
    UI:Change(function(doc) P.Edit.RemoveJob(doc, 1) end); send(); advance(2); assert(UI.sending)
    UI:Change(function(doc) P.Edit.Set(doc.jobs[1], 5, "Now") end); advance(60); assert(not UI.sending); UI:Undo()
    assert(UI:Open(UI.plan.text)); assert(UI.names.J1 == "Lea Der", tostring(UI.names.J1))
    -- The same when the send fails: last week's names stay.
    open("Boss,0,0,E;All,0,8,THMR", "1,-,0,Soak,,", many()); WowCoachPlanDB.last["1"] = { J1 = "Lea Der" }; UI.names = { J1 = "Test Player" }
    send(); advance(2); assert(UI.sending); UI:Change(function(doc) P.Edit.Set(doc.jobs[1], 5, "Now") end)
    fire("GROUP_LEFT", 1); assert(not UI.sending); fire("GROUP_ROSTER_UPDATE"); UI:Undo(); assert(WowCoachPlanDB.last["1"].J1 == "Lea Der")
    -- A failed send, a second one that works, then Undo of a word changed during the first.
    world.rank = { 2, 1, 0 }; fire("GROUP_ROSTER_UPDATE")
    open("Boss,0,0,E;All,0,8,THMR", "1,-,0,Soak,,", many()); WowCoachPlanDB.last["1"] = { J1 = "Lea Der" }; UI.names = { J1 = "Test Player" }
    send(); advance(2); assert(UI.sending); UI:Change(function(doc) P.Edit.Set(doc.jobs[1], 5, "Now") end)
    fire("GROUP_LEFT", 1); fire("GROUP_ROSTER_UPDATE"); UI.names = { J1 = "Test Player" }; send(); advance(60); assert(not UI.sending)
    assert(WowCoachPlanDB.last["1"].J1 == "Test Player"); UI:Undo(); assert(WowCoachPlanDB.last["1"].J1 == "Test Player")
    -- The same with a moment added instead of a word: no job changed its seat.
    world.rank = { 2, 1, 0 }; fire("GROUP_ROSTER_UPDATE")
    open("Boss,0,0,E;All,0,8,THMR", "1,-,0,Soak,,", many()); WowCoachPlanDB.last["1"] = { J1 = "Lea Der" }; UI.names = { J1 = "Test Player" }
    send(); advance(2); UI:Change(function(doc) P.Edit.AddMoment(doc, 6) end)
    fire("GROUP_LEFT", 1); fire("GROUP_ROSTER_UPDATE"); UI.names = { J1 = "Test Player" }; send(); advance(60); assert(not UI.sending)
    UI:Undo(); assert(WowCoachPlanDB.last["1"].J1 == "Test Player")
    -- Two jobs put on one seat, sent, undone: the other person has theirs again.
    open("Boss,0,0,E;All,0,8,THMR", "1,R1,0,Kick,,;1,R2,0,Soak,,", many()); UI:Pick("R1", "Rai Der"); UI:Pick("R2", "Lea Der")
    UI:Change(function(doc) P.Edit.SetSeat(doc, 2, "R1") end); send(); advance(60); assert(not UI.sending); UI:Undo()
    assert(UI:Open(UI.plan.text)); assert(UI.names.R2 == "Lea Der", tostring(UI.names.R2))
    -- Another plan pasted over it, with other jobs on the same seats, and undone.
    open("Boss,0,0,E;All,0,8,THMR", "1,-,0,Kick,,"); UI:Pick("J1", "Lea Der")
    assert(UI:Open(planText(ns, "WC1~1~1~Test Boss~0.2.0.3~Boss,0,0,E;All,0,8,THMR~~Wave,,,~1,-,0,Soak,,")))
    assert(WowCoachPlanDB.last["1"].J1 ~= "Lea Der"); UI:Undo(); assert(WowCoachPlanDB.last["1"].J1 == "Lea Der")
    -- A job deleted during the send, brought back after it: arrived, then failed.
    for _, arrives in ipairs({ true, false }) do
      world.rank = { 2, 1, 0 }; fire("GROUP_ROSTER_UPDATE")
      open("Boss,0,0,E;All,0,8,THMR", "1,-,0,Kick,,;1,-,0,Soak,,", many())
      WowCoachPlanDB.last["1"] = { J1 = "Old One", J2 = "Old Two" }; UI.names = { J1 = "Rai Der", J2 = "Lea Der" }
      send(); advance(2); assert(UI.sending); UI:Change(function(doc) P.Edit.RemoveJob(doc, 1) end)
      if arrives then advance(60) else fire("GROUP_LEFT", 1); fire("GROUP_ROSTER_UPDATE") end
      assert(not UI.sending); UI:Undo(); local kept = WowCoachPlanDB.last["1"]
      assert(kept.J1 == (arrives and "Rai Der" or "Old One") and kept.J2 == (arrives and "Lea Der" or "Old Two"), kept.J1)
    end
    -- Undone while it is still on its way: the rows of that version count.
    open("Boss,0,0,E;All,0,8,THMR", "1,-,0,Kick,,;1,-,0,Soak,,", many()); UI.names = { J1 = "Rai Der", J2 = "Lea Der" }
    send(); UI:Change(function(doc) P.Edit.RemoveJob(doc, 1) end); UI:Undo(); advance(60)
    assert(WowCoachPlanDB.last["1"].J1 == "Rai Der" and WowCoachPlanDB.last["1"].J2 == "Lea Der")
    -- A choice for another boss meanwhile.
    open("Boss,0,0,E;All,0,8,THMR", "1,-,0,Kick,,;1,-,0,Soak,,", many()); UI.names = { J1 = "Lea Der", J2 = "Rai Der" }
    send(); assert(UI:Open(planText(ns, "WC1~2~1~Other~0.2.0.3~Boss,0,0,E;All,0,8,THMR~~Wave,,,~1,-,0,Kick,,"))); UI:Pick("J1", "Rai Der")
    advance(60); assert(WowCoachPlanDB.last["1"].J1 == "Lea Der")
    -- Somebody picked during the send is the later choice, on any plan.
    open("Boss,0,0,E;All,0,8,THMR", "1,-,0,Kick,,", many()); UI.names = { J1 = "Test Player" }
    send(); UI:Pick("J1", "Rai Der"); advance(60); assert(WowCoachPlanDB.last["1"].J1 == "Rai Der")
    -- A first send the game refuses keeps no names.
    open("Boss,0,0,E;All,0,8,THMR", "1,-,0,Kick,,"); world.sendAnswer = 1; send(); advance(30); world.sendAnswer = 0
    assert(not WowCoachPlanDB.last["1"])
    -- An old count that waited for the end of a fight isn't said any more.
    UI:Send(); if not UI.sending then UI:Send() end
    advance(60); world.inCombat = true; fire("PLAYER_REGEN_DISABLED"); UI:ShowHave(); assert(UI.later)
    fire("GROUP_LEFT", 1); assert(not UI.later); world.inCombat = false; fire("PLAYER_REGEN_ENABLED")
  end)
end)

test("a new place under the same job opens the card", function()
  inRaid(function(UI, P, text, fire, count, ns)
    fire("GROUP_ROSTER_UPDATE")
    local role = "HEALER"
    _G.UnitGroupRolesAssigned = function() return role end
    local plan = assert(P.Read(planText(ns, "WC1~1~1~Test Boss~0.0.0.2~Boss,0,0,E;West,-10,0,H;East,10,0,TMR~~Pull,,,~1,-,0,Soak,,TH;1,R1,0,Kick,,")))
    local function send(n, names) for _, m in ipairs(P.Pack(plan, names, P.NewId(n, GetServerTime(), "Lea Der"))) do UI:OnMessage("WOWCOACHPLAN", m, "RAID", "Lea-Der") end end
    send(1, { J1 = "Test Player", R1 = "Rai Der" }); UI.card:Hide(); advance(5); role = "TANK"
    send(2, { J1 = "Test Player", R1 = "Lea Der" }); local shown = UI.card.shown
    _G.UnitGroupRolesAssigned = nil
    assert(shown)
  end)
end)

test("the same words for another place open the card, and names follow their job", function()
  inRaid(function(UI, P, text, fire, count, ns)
    assert(loadfile(ADDON_DIR .. "PlanEditor.lua"))("WowCoach", ns)
    local head = "WC1~1~1~Test Boss~0.0.0.2~Boss,0,0,E;All,0,8,THMR~~Pull,0:00,,~"
    local soak = P.Read(planText(ns, head .. "1,R1,0,Soak,,,,,,-10:0;1,R2,0,Soak,,,,,,10:0"))
    local function send(n, names)
      for _, m in ipairs(P.Pack(soak, names, P.NewId(n, GetServerTime(), "Lea Der"))) do UI:OnMessage("WOWCOACHPLAN", m, "RAID", "Lea-Der") end
    end
    fire("GROUP_ROSTER_UPDATE")
    send(1, { R1 = "Test Player", R2 = "Rai Der" }); UI.card:Hide(); advance(5)
    send(2, { R2 = "Test Player", R1 = "Rai Der" }); assert(UI.card.shown, "the other side")
    UI.card:Hide(); fire("GROUP_LEFT", 1); fire("GROUP_ROSTER_UPDATE")
    -- Another plan over one where only the names were chosen.
    WowCoachPlanDB = nil; UI:Show()
    UI:Open(planText(ns, head .. "1,-,0,Kick,,;1,-,0,Soak,,")); UI:Refresh()
    UI:Pick("J1", "Rai Der"); UI:Pick("J2", "Lea Der"); local old = UI.plan.text
    assert(UI:Open(planText(ns, head .. "1,-,0,New,,;1,-,0,Kick,,"))); assert(UI.names.J2 == "Rai Der", tostring(UI.names.J2))
    UI:Undo(); assert(UI.plan.text == old and UI.names.J1 == "Rai Der" and UI.names.J2 == "Lea Der")
    -- Posted in chat: those names are the ones for next week.
    world.rank = { 2, 1, 0 }; UI:ReadRaid(); WowCoachPlanDB.last["1"] = nil; UI:Post(); advance(15); assert(WowCoachPlanDB.last["1"].J1 == "Rai Der")
    -- Undo with a choice for a job only another role could do: nobody's role changes.
    UI:Open(planText(ns, head .. "1,-,0,A,,T,,,;1,-,0,B,,TR,,,1")); UI:Refresh()
    UI:Change(function(doc) P.Edit.RemoveJob(doc, 1) end)
    local role = UI:Person("Rai Der").role
    UI:Pick("J1", "Rai Der"); assert(UI:Person("Rai Der").role == role); UI:Undo()
    assert(UI:Person("Rai Der").role == role)
    -- A card in the middle of drawing: the drawing is over.
    UI:Edit(true); UI.press = { points = { { 0, 0 } }, moved = true, x = 0, y = 0 }
    send(3, { R1 = "Test Player" }); assert(UI.press == nil)
    -- No room for another moment: the view stays.
    UI.card:Hide(); UI.view = 2; UI:Refresh()
    local problem = P.Edit.Problem; P.Edit.Problem = function() return "Too long." end
    local add
    for _, f in ipairs(world.frames or {}) do local label = rawget(f, "label") if type(label) == "table" and label:GetText() == "Add moment" then add = f end end
    add.scripts.OnClick(add); assert(UI.view == 2, UI.view)
    P.Edit.Problem = problem
  end)
end)

test("leaving: the old group's card goes, and a new group's plan is always shown", function()
  inRaid(function(UI, P, text, fire, count)
    fire("GROUP_ROSTER_UPDATE")
    local function send(names)
      for _, part in ipairs(P.Pack(P.Read(text), names, P.NewId(1, GetServerTime(), "Lea Der"))) do UI:OnMessage("WOWCOACHPLAN", part, "RAID", "Lea-Der") end
    end
    send({ R1 = "Test Player" }); advance(5)
    local card = UI.card
    assert(card.shown and card.planId)
    fire("GROUP_LEFT", 1); assert(not card.shown and not card.planId)
    fire("GROUP_ROSTER_UPDATE"); world.sent = {}
    card.ok.scripts.OnClick(); assert(count("^R:") == 0)
    send({ R1 = "Test Player", R2 = "Rai Der" }); assert(card.shown, "the same job, another raid")
    -- New words are read from the top.
    card.jobs.GetStringHeight = function() return 900 end
    UI:ShowMine(); for _ = 1, 40 do card:Scroll(1) end; assert(card.scrolled == card.over)
    UI:ShowMine(); assert(card.scrolled == card.over, "the same words stay where they were")
    advance(5); send({ R2 = "Test Player" }); assert(card.scrolled == 0 and card.more.shown)
    -- The small map in a fight stays small.
    WowCoachPlanDB.pull = true; UI:ShowPull(1)
    UI.pull.jobs.GetStringHeight = function() return 1200 end
    UI:ShowPull(1); assert(UI.pull.height == 310, UI.pull.height)
  end)
end)

test("Undo: everybody as before, choices made since stay, also over another plan", function()
  inRaid(function(UI, P, text, fire, count, ns)
    assert(loadfile(ADDON_DIR .. "PlanEditor.lua"))("WowCoach", ns)
    local head = "WC1~1~1~Test Boss~1.1.1.2~Boss,0,0,E;All,0,8,THMR~~Pull,0:00,,~"
    local function open(jobs, names)
      WowCoachPlanDB = nil
      UI:Show(); local plan = assert(UI:Open(planText(ns, head .. jobs))); UI:Refresh()
      UI.names = names; UI:Remember()
      return plan
    end
    local function who() return table.concat({ UI.names.J1 or "-", UI.names.J2 or "-", UI.names.J3 or "-", UI.names.J4 or "-" }, "|") end
    local T, L, R = "Test Player", "Lea Der", "Rai Der"
    -- Four jobs, three people: whoever lost theirs doesn't keep the one they got instead.
    local four = "1,-,0,One,,;1,-,0,Two,,;1,-,0,Three,,;1,-,0,Four,,"
    open(four, { J1 = R, J2 = L, J3 = T })
    UI:Change(function(doc) P.Edit.RemoveJob(doc, 1) end); assert(who() == "Lea Der|Test Player|Rai Der|-", who())
    UI:Undo(); assert(who() == "Rai Der|Lea Der|Test Player|-", who())
    -- Chosen after the change: Undo of the change doesn't take that back.
    UI:Change(function(doc) P.Edit.Set(doc.moments[1], 1, "Pulling") end)
    UI:Pick("J4", R); assert(UI.names.J4 == R)
    UI:Undo(); assert(UI.names.J4 == R and UI.plan.moments[1].title == "Pull", who())
    -- Two jobs of one person: without the first they still have the second.
    local two = "1,-,0,One,,,,,;1,-,0,Two,,,,,1;1,-,0,Three,,,,,"
    open(two, { J1 = R, J3 = L })
    UI:Change(function(doc) P.Edit.RemoveJob(doc, 1) end)
    assert(UI.names.J1 == R and UI.names.J2 == L and WowCoachPlanDB.last["1"].J1 == R, who())
    open(two, { J1 = R, J3 = L })
    UI:Change(function(doc) P.Edit.SetSeat(doc, 1, "R1") end); assert(UI.names.J2 == R and UI.names.R1 ~= R, who())
    open(two, { J1 = T, J3 = R })
    UI:Change(function(doc) P.Edit.SetSeat(doc, 1, "R1") end); assert(UI.names.J2 == T and UI.names.J3 == R, who())
    -- One of two jobs goes to a seat, somebody else gets the other, and back.
    open(two, { J1 = R, J3 = T })
    UI:Change(function(doc) P.Edit.SetSeat(doc, 1, "R1") end); UI:Pick("J2", L); assert(UI.names.J2 == L, who())
    UI:Undo(); assert(UI.names.J1 == L, who())
    -- Start over: a job that isn't the same one forgets its person, for next week too.
    local before = open(four, { J1 = R, J2 = L }).text
    UI:Change(function(doc) P.Edit.RemoveJob(doc, 1) end); UI:StartOver()
    assert(not WowCoachPlanDB.last["1"].J1, "what J1 remembered was Two")
    -- Another plan for the same boss pasted over a changed one.
    open(four, { J1 = R, J2 = L, J3 = T })
    UI:Change(function(doc) P.Edit.Set(doc.moments[1], 1, "Mine") end)
    local own = UI.plan.text
    assert(UI:Open(planText(ns, head .. "1,-,0,Other,,;1,-,0,Else,,"))); UI:Undo()
    assert(UI.plan.text == own and who() == "Rai Der|Lea Der|Test Player|-", who())
    UI:StartOver(); assert(UI.plan.text == before, "back to its own pasted text")
    -- Words on the map end at a whole letter.
    assert(P.Edit.Words(("é"):rep(21)) == ("é"):rep(20))
    -- The check puts the leader's view back.
    UI.view = 2; UI:Refresh(); local shown
    local draw = UI.main.map.Draw
    UI.main.map.Draw = function(m, plan, mine, moment, ...) shown = moment; return draw(m, plan, mine, moment, ...) end
    UI:SelfCheck(); assert(shown and shown.row == 1)
  end)
end)

test("editing: Undo keeps people, a broken drag leaves nothing, typed words survive a fight", function()
  inRaid(function(UI, P, text, fire, count, ns)
    for _, file in ipairs({ "PlanEditor.lua", "Pad.lua" }) do assert(loadfile(ADDON_DIR .. file))("WowCoach", ns) end
    text = planText(ns, "WC1~1~1~Test Boss~1.1.1.2~Boss,0,0,E;Tank,0,8,T;Group,0,-14,HMR~~Pull,0:00,Stand still,;Move,1:00,Go left,~1,-,0,One,,;1,-,0,Two,,;2,-,0,Three,,")
    UI:Show(); assert(UI:Open(text)); UI:Refresh()
    UI.names = { J1 = "Test Player", J2 = "Lea Der", J3 = "Rai Der" }
    WowCoachPlanDB.last["1"] = { J1 = "Test Player", J2 = "Lea Der", J3 = "Rai Der" }
    UI:Edit(true)
    UI:Change(function(doc) P.Edit.RemoveJob(doc, 1) end)
    assert(UI.names.J1 == "Lea Der" and UI.names.J2 == "Rai Der")
    assert(WowCoachPlanDB.last["1"].J1 == "Lea Der" and not WowCoachPlanDB.last["1"].J3, "next week too")
    UI:Undo()
    assert(UI.names.J1 == "Test Player" and UI.names.J2 == "Lea Der" and UI.names.J3 == "Rai Der", tostring(UI.names.J1))
    assert(WowCoachPlanDB.last["1"].J3 == "Rai Der" and WowCoachPlanDB.last["1"].J1 == "Test Player")
    -- Broken off in the middle: the plan on the screen is the saved one again.
    local map, x = UI.main.map, 0
    map.Cursor = function() return x, 8, x, 0 end
    map.Under = function() return 2 end
    UI:Press("LeftButton"); x = 20; UI:Pull()
    assert(UI.plan.spots[1].x == 20)
    fire("PLAYER_REGEN_DISABLED"); UI.main.scripts.OnHide()
    assert(UI.plan.spots[1].x == 0 and not UI.press and not UI.editing)
    -- What was being typed when the fight began.
    UI:Show(); UI:Edit(true); UI.view = 2; UI:Refresh()
    local note = UI.main.editor.moment.note
    note.ClearFocus = function(e) e.scripts.OnEditFocusLost() end
    note.scripts.OnEditFocusGained(); note:SetText("New words")
    world.inCombat = true; UI.main.scripts.OnHide(); world.inCombat = false
    assert(UI.plan.moments[1].note == "New words", UI.plan.moments[1].note)
    -- The line for copying follows the plan.
    UI:Show(); UI:Edit(true); UI:CopyOut()
    UI:Change(function(doc) P.Edit.Set(doc.moments[1], 1, "Other") end)
    assert(UI.main.editor.out.line:GetText() == UI.plan.text)
    -- The controller: the editor's own buttons are found, not the list below it.
    local Pad = ns.Pad
    UI.main.side.shown = true
    local looked = {}
    UI.main.side.GetObjectType = function() looked.side = true return "Frame" end
    UI.main.editor.GetObjectType = function() looked.editor = true return "Frame" end
    UI.main.editor.shown, UI.main.editor.padSkip, UI.main.side.padSkip = true, false, false
    Pad:Collect({ GetChildren = function() return UI.main.side end })
    assert(looked.editor and not looked.side)
    -- While something is dragged only B counts, and it breaks the drag off.
    local touch = { IsVisible = function() return true end }
    map.GetWidth, map.GetHeight = function() return 700 end, function() return 500 end
    Pad.Root = function() return UI.main, function() end end
    Pad:EnterMap(touch)
    map.pad = { 5, 5 }
    x = 0; UI:Press("LeftButton"); x = 20; UI:Pull()
    local turn, turned = Pad.Turn, false
    Pad.Turn = function() turned = true end
    Pad:Press("PADRSHOULDER"); assert(not turned and UI.press)
    Pad.Turn = turn
    Pad:Press("PAD2"); assert(not UI.press and UI.plan.spots[1].x == 0 and not Pad.map)
    -- A card came in while A was held: letting go draws nothing behind it.
    Pad:EnterMap(touch); map.pad = { 5, 5 }; UI:Tool("A")
    x = 0; UI:Press("LeftButton"); x = 60; UI:Pull()
    local drawn = #UI.plan.marks
    Pad.Root = function() return UI.card or fakeFrame(), function() end end
    Pad.eaten.PAD1 = 1; Pad:Up("PAD1"); assert(#UI.plan.marks == drawn and not UI.press and not Pad.map)
    -- With a trigger held the stick is the game's.
    Pad.Root = function() return UI.main, function() end end
    Pad:EnterMap(touch); map.pad = { 100, 100 }; Pad.sticks = { Left = { 1, 0 } }
    local down = _G.IsKeyDown
    UI:Tool("A"); UI:Press("LeftButton")
    _G.IsKeyDown = function() return true end; Pad:Tick(0.25); assert(map.pad[1] == 100 and not UI.press)
    _G.IsKeyDown = function() return false end; Pad:Tick(0.25); assert(map.pad[1] > 100)
    _G.IsKeyDown = down; Pad:LeaveMap(); UI:Tool("move")
    -- A card over the map: the buttons are the card's.
    Pad:EnterMap(touch)
    Pad.Root = function() return UI.card or fakeFrame(), function() end end
    Pad:Tick(0.02); assert(not Pad.map)
    -- The press that opens a window never goes on to the game.
    local passes, cursor = nil, _G.GetCursorPosition
    Pad.frame.SetPropagateKeyboardInput = function(_, on) passes = on end
    Pad.Root = function() return UI.main, function() end end
    local real = Pad.Press
    Pad.using, Pad.Paint = true, function() end
    _G.GetCursorPosition = function() return 0, 0 end
    Pad.Press = function() Pad:Wake() end
    Pad.frame.scripts.OnGamePadButtonDown(Pad.frame, "PAD1"); assert(passes == false)
    Pad.frame.scripts.OnGamePadButtonUp(Pad.frame, "PAD1")
    -- A trigger pressed while a direction is held: no more steps.
    local pressed, keys = 0, _G.IsKeyDown
    Pad.Press = function() pressed = pressed + 1 end
    Pad.mouse = { 0, 0 }
    Pad.held, Pad.wait, Pad.using = "PADDDOWN", 0, true
    _G.IsKeyDown = function() return true end
    Pad:Tick(1); assert(pressed == 0 and not Pad.held)
    _G.IsKeyDown, Pad.Press, _G.GetCursorPosition = keys, real, cursor
  end)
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
