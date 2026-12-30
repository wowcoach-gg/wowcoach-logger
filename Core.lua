-- WowCoach: turns the combat log on where the player wants it and off
-- again when they leave. It never reads the log. This file sends nothing anywhere;
-- PlanWindow.lua sends a raid plan to your group when the leader presses a button.
-- It calls LoggingCombat, may change the advancedCombatLogging setting, and
-- listens to encounter and death events for the end-of-run recap.

local ADDON_NAME, ns = ...
ns = ns or {}

local WCL = {}
ns.WCL = WCL
_G.WowCoach = WCL

WCL.LOGO = "Interface\\AddOns\\WowCoach\\Logo"
WCL.addonName = ADDON_NAME or "WowCoach"

-- Settings ---------------------------------------------------------------

WCL.DEFAULTS = {
  mode = "auto",          -- auto | ask | off
  dungeons = true,
  raids = true,
  battlegrounds = false,
  arenas = false,
  scenarios = false,
  world = false,          -- everywhere outside an instance
  stopWhen = "leave",     -- leave | never
  stopDelay = 120,        -- seconds after leaving before logging stops
  keepWhileDead = true,   -- never stop during a corpse run
  advanced = "enable",    -- enable | warn | ignore
  chat = true,
  recap = true,           -- one line at the end of a run: time, bosses, deaths
  readyReminder = true,
  askToKeep = false,
  longLogReminder = true, -- say so when a log runs an hour outside the chosen places
  minimap = true,         -- the button with the status light at the minimap
  minimapAngle = 160,     -- degrees around the minimap, counterclockwise from the right
  indicator = false,      -- the on-screen badge with the timer
  indicatorLocked = false,
  welcomed = false,
}

WCL.CHOICES = {
  mode = { auto = true, ask = true, off = true },
  stopWhen = { leave = true, never = true },
  advanced = { enable = true, warn = true, ignore = true },
}

WCL.STOP_DELAYS = { 0, 60, 120, 300 }
WCL.REMEMBER_SECONDS = 2 * 60 * 60   -- a "no" or a /combatlog off lasts this long
WCL.MIN_RECAP_SECONDS = 60
WCL.LONG_LOG_SECONDS = 60 * 60
WCL.FRESH_VISIT_SECONDS = 10 * 60    -- this long alive outside starts a fresh visit
WCL.QUERY_SECONDS = 3                -- ask the game for the log's state at most this often
WCL.LIMIT_SECONDS = 11               -- the game's limit on LoggingCombat resets after 10
WCL.RECLAIM_SECONDS = 1              -- wait this long before undoing another addon's stop
WCL.ISSUES_URL = "github.com/wowcoach-gg/wowcoach-logger/issues"

-- Which setting covers which kind of place, by GetInstanceInfo's instanceType.
WCL.CONTEXT_SETTING = {
  party = "dungeons",
  raid = "raids",
  pvp = "battlegrounds",
  arena = "arenas",
  scenario = "scenarios",
  none = "world",
}

local ANCHORS = {
  TOP = true, BOTTOM = true, LEFT = true, RIGHT = true, CENTER = true,
  TOPLEFT = true, TOPRIGHT = true, BOTTOMLEFT = true, BOTTOMRIGHT = true,
}

local function isNumber(v) return type(v) == "number" and v == v end

local function validPoint(p)
  return type(p) == "table" and ANCHORS[p[1]] and ANCHORS[p[2]]
    and isNumber(p[3]) and isNumber(p[4])
end

local function validMemory(m)
  return type(m) == "table" and type(m.key) == "string" and isNumber(m.at)
end

local function validRun(r)
  return type(r) == "table" and type(r.key) == "string" and isNumber(r.started)
    and isNumber(r.kills) and isNumber(r.wipes) and isNumber(r.deaths)
    and (r.place == nil or type(r.place) == "string")
    and (r.leftAt == nil or isNumber(r.leftAt)) and (r.away == nil or isNumber(r.away))
end

local function copyDefaults(saved)
  local db = type(saved) == "table" and saved or {}
  for key, default in pairs(WCL.DEFAULTS) do
    local value = db[key]
    local choices = WCL.CHOICES[key]
    if type(value) ~= type(default) or (choices and not choices[value]) then
      db[key] = default
    end
  end
  if not (isNumber(db.stopDelay) and db.stopDelay >= 0 and db.stopDelay <= 3600) then
    db.stopDelay = WCL.DEFAULTS.stopDelay
  end
  if not isNumber(db.minimapAngle) or math.abs(db.minimapAngle) > 360 then
    db.minimapAngle = WCL.DEFAULTS.minimapAngle
  end
  if not validPoint(db.indicatorPoint) then db.indicatorPoint = nil end
  if type(db.rules) ~= "table" then db.rules = {} end
  if type(db.visited) ~= "table" then db.visited = {} end
  for key, value in pairs(db.visited) do
    if type(key) ~= "string" or type(value) ~= "string" then db.visited[key] = nil end
  end
  for key, value in pairs(db.rules) do
    if type(key) ~= "string" or not WCL.CHOICES.mode[value] then db.rules[key] = nil end
  end
  db.state = nil   -- per-visit state lives per character now (WowCoachCharDB)
  return db
end
WCL.CopyDefaults = copyDefaults

-- Per-character state: who started the log, remembered answers, the current run.
local function validState(saved)
  local state = type(saved) == "table" and saved or {}
  if type(state.startedByUs) ~= "boolean" then state.startedByUs = false end
  if not validMemory(state.declined) then state.declined = nil end
  if not validMemory(state.manualOff) then state.manualOff = nil end
  if not validMemory(state.declinedWorld) then state.declinedWorld = nil end
  if not validMemory(state.manualOffWorld) then state.manualOffWorld = nil end
  if not validRun(state.run) then state.run = nil end
  if not isNumber(state.outsideAliveAt) then state.outsideAliveAt = nil end
  if not isNumber(state.externalStart) then state.externalStart = nil end
  if not isNumber(state.startedAt) then state.startedAt = nil end
  if not isNumber(state.stopDue) then state.stopDue = nil end
  if type(state.externalBy) ~= "string" then state.externalBy = nil end
  if type(state.stopAsked) ~= "string" then state.stopAsked = nil end
  if type(state.stopSeen) ~= "string" then state.stopSeen = nil end
  if state.worldAgreed ~= true then state.worldAgreed = nil end
  return state
end
WCL.ValidState = validState

-- Runtime state -----------------------------------------------------------

WCL.supported = type(LoggingCombat) == "function"
WCL.selfCall = false        -- true while this addon itself calls LoggingCombat
WCL.stopToken = 0           -- bumps to cancel a pending stop
WCL.stopPending = false
WCL.askingKey = nil
WCL.logging = false         -- last known state of the game's combat log
WCL.limitedUntil = nil      -- the game is refusing LoggingCombat calls until then
WCL.retry = nil             -- what to do once it answers again
WCL.outside = nil           -- what others did to the log since the game last answered
WCL.turn = 0                -- counts how often that changed something
WCL.reclaimPending = nil    -- { key, by, run } while waiting to turn a log back on
WCL.reclaimedKey = nil      -- place where we already turned it back on once
WCL.advancedNoticeShown = false
WCL.advancedPending = false -- our log started without it in combat; fix after combat
WCL.listeners = {}

-- Small helpers ----------------------------------------------------------

local PREFIX = "|cff4fc3f7WowCoach|r: "

local function sayAlways(message)
  local frame = DEFAULT_CHAT_FRAME
  if frame and frame.AddMessage then frame:AddMessage(PREFIX .. message) end
end

local function say(message)
  if WCL.db and not WCL.db.chat then return end
  sayAlways(message)
end
WCL.Say = say

-- One unexpected error (a game API that differs in this client, say) is
-- reported once, in chat and to the error handler, instead of on every event.
-- It runs inside xpcall, so error tools such as BugSack still get the stack.
local function onError(err)
  if WCL.errorReported then return end
  WCL.errorReported = true
  sayAlways("|cffff5252something went wrong|r, so automatic logging may not work. Use /combatlog for now, and please report it at " .. WCL.ISSUES_URL .. " : " .. tostring(err))
  local handler = geterrorhandler and geterrorhandler()
  if handler then pcall(handler, err) end
end

local unpackArgs = unpack or table.unpack

local function safe(fn)
  return function(...)
    local n, args = select("#", ...), { ... }
    xpcall(function() return fn(unpackArgs(args, 1, n)) end, onError)
  end
end
WCL.Safe = safe

local function now() return GetTime and GetTime() or 0 end
local function clock() return time and time() or now() end
local function inCombat() return InCombatLockdown and InCombatLockdown() and true or false end

-- Forever's controller interface takes over every game popup and window as it
-- opens, inside the code that opened it. Opened by an addon, its protected
-- calls are blocked ("blocked from an action only available to the Blizzard
-- UI"). So with it on we never open one: chat says it instead.
function WCL:UsesGamepadUI()
  local style = Enum and Enum.InputDeviceInterfaceType
  if style and style.Gamepad and C_InputInterfaceStyle and C_InputInterfaceStyle.GetCurrentStyle then
    return C_InputInterfaceStyle.GetCurrentStyle() == style.Gamepad
  end
  if InputUtil and InputUtil.IsGamepadUIEnabled then return InputUtil.IsGamepadUIEnabled() and true or false end
  local get = (C_CVar and C_CVar.GetCVar) or GetCVar
  local value = get and get("InputDeviceInterfaceStyle")   -- nil where it doesn't exist
  return value == "1" or value == 1
end

function WCL:Notify()
  for _, listener in ipairs(self.listeners) do pcall(listener) end
end

function WCL:OnChange(listener)
  table.insert(self.listeners, listener)
end

-- The game allows 5 LoggingCombat calls per 10 seconds, shared by every addon
-- and /combatlog. Even asking for the state counts, and past the limit it
-- answers nil: not "off", but "unknown, and nothing changed". So the state is
-- remembered here and the game is asked rarely.
function WCL:IsLogging()
  return self.supported and self.logging or false
end

-- One call to the game: true, false, or nil when it's over the limit.
function WCL:CallGame(...)
  if not self.supported then return nil end
  if self.outside and select("#", ...) > 0 then
    -- First find out what somebody else did, then look again: maybe there is
    -- nothing of ours to switch any more.
    self:CallGame()
    self.waitSaid = true
    return nil
  end
  self.unsure = true   -- until it answers, the last answer may be out of date
  if self.limitedUntil and now() < self.limitedUntil then return nil end
  self.selfCall = true
  local ok, result = pcall(LoggingCombat, ...)
  self.selfCall = false
  if not ok or result == nil then
    -- Over the limit, or an error: ask less often the longer that lasts.
    self.unanswered = math.min(3, (self.unanswered or 0) + 1)
    self.limitedUntil = now() + self.LIMIT_SECONDS * self.unanswered
    return nil
  end
  self.limitedUntil, self.unanswered, self.waitSaid = nil, nil, nil
  local on = result and true or false
  if on ~= self.logging then self.outsideSince, self.longLogReminded = nil, false end
  self.logging, self.known, self.unsure = on, true, false
  local outside = self.outside
  if outside then
    self.outside = nil
    self:Resolve(on, outside)
  end
  return on
end

-- Asks the game again, unless it was asked a moment ago.
function WCL:RefreshLogging()
  if self.askedAt and now() - self.askedAt < self.QUERY_SECONDS then return end
  self.askedAt = now()
  if self:CallGame() == nil then self.askedAt = nil end
end

-- True when the log is now the way we want it, false when the game said no,
-- nil when it's over the limit and nothing changed.
function WCL:SetLogging(on)
  local result = self:CallGame(on and true or false)
  if result == nil then return nil end
  return result == (on and true or false)
end

-- Over the limit: do it when the game answers again. Only the latest counts.
function WCL:RetryLater(fn)
  local retry = {}
  local wait = math.max(1, (self.limitedUntil or now()) - now())
  if not self.waitSaid then
    self.waitSaid = true   -- once, until the game answers
    sayAlways("the game limits how often the combat log can be switched. Trying again in " .. math.ceil(wait) .. " seconds.")
  end
  self.retry = retry
  if C_Timer and C_Timer.After then
    C_Timer.After(wait, safe(function()
      if self.retry ~= retry then return end
      self.retry = nil
      fn()
      self:Evaluate()
    end))
  else
    self.retry = nil
  end
  self:Notify()
end

-- Where the player is: the kind of place, its name and a key for the place.
-- Difficulty is left out on purpose: changing it is still the same visit.
function WCL:CurrentPlace()
  local name, instanceType, _, _, _, _, _, instanceID = GetInstanceInfo()
  if type(instanceType) ~= "string" or not self.CONTEXT_SETTING[instanceType] then instanceType = "none" end
  if type(name) ~= "string" then name = nil end
  local key = "world"
  if instanceType ~= "none" then
    key = instanceType .. ":" .. tostring(instanceID or name or "?")
  end
  return instanceType, name, key
end

-- The visit key ignores difficulty so a manual stop survives difficulty changes.
-- Preferences are more specific: this combination, this instance, then the
-- difficulty across this type of content. Manual mode always wins.
local function ruleKeys(kind, key, difficulty)
  if not difficulty or difficulty == 0 then return key end
  return key .. "/" .. difficulty, key, kind .. ":difficulty:" .. difficulty
end

function WCL:Discover(kind, name, key)
  if kind == "none" or not name or name == "" then return end
  local _, _, difficulty, label = GetInstanceInfo()
  local specific, place, group = ruleKeys(kind, key, difficulty)
  local visited = self.db.visited
  visited[key] = name .. " (" .. kind .. ")"
  if group then
    label = label and label ~= "" and label or tostring(difficulty)
    visited[specific] = name .. " / " .. label
    visited[group] = "All " .. self.CONTEXT_SETTING[kind] .. " / " .. label
  end
  self.currentRule = specific
end

function WCL:RecordingMode(kind)
  local db = self.db
  if not db or db.mode == "off" then return "off" end
  if kind ~= "none" then
    local here, _, key = self:CurrentPlace()
    if here == kind then
      local specific, place, group = ruleKeys(kind, key, select(3, GetInstanceInfo()))
      local choice = db.rules[specific] or db.rules[place] or db.rules[group]
      if self.CHOICES.mode[choice] then return choice end
    end
  end
  return db[self.CONTEXT_SETTING[kind]] and db.mode or "off"
end

function WCL:Wants(kind)
  return self:RecordingMode(kind) ~= "off"
end

function WCL:SetRule(key, choice)
  if not self.db.visited[key] or (choice and not self.CHOICES.mode[choice]) then return end
  self.db.rules[key] = choice
  self:Evaluate()
end

function WCL:ReadyCheck()
  if not self.db.readyReminder or not self.supported then return end
  local kind, _, key = self:CurrentPlace()
  if kind == "none" or not self:Wants(kind) then return end
  if self.lastReady and now() - self.lastReady < 30 then return end
  if self:Remembers("manualOff", key) or self:Remembers("declined", key) then return end
  self:RefreshLogging()
  if not self:IsLogging() and not self.retry and not self.limitedUntil then
    self.lastReady = now()
    sayAlways("ready check: logging is off. Type /wowcoach start to record.")
  end
end

function WCL:IsDead()
  return UnitIsDeadOrGhost and UnitIsDeadOrGhost("player") and true or false
end

-- "No" answers and /combatlog off are remembered for a place, through corpse
-- runs and reloads, until the player enters a different instance or two hours pass.
-- The open world has a slot of its own: stopping there says nothing about the
-- dungeon the player came from.
local function slotOf(slot, key) return key == "world" and slot .. "World" or slot end

function WCL:Remember(slot, key, noticed)
  self.state[slotOf(slot, key)] = { key = key, at = clock(), noticed = noticed or nil }
end

function WCL:Remembers(slot, key)
  local m = self.state[slotOf(slot, key)]
  if m == nil or m.key ~= key or clock() - m.at >= self.REMEMBER_SECONDS then return false end
  m.at = clock()
  return true
end

function WCL:ForgetAnswers(key)
  self.state[slotOf("declined", key)], self.state[slotOf("manualOff", key)] = nil, nil
end

-- Remembered answers end when the player enters a different instance, or comes
-- back after a while alive outside (a fresh run of the same dungeon). A corpse
-- run doesn't count: the player is dead the whole way.
function WCL:TrackVisit(instanceType, key)
  local state = self.state
  if instanceType == "none" then
    if self:IsDead() then
      state.outsideAliveAt = nil
    elseif not state.outsideAliveAt then
      state.outsideAliveAt = clock()
    end
    for _, slot in ipairs({ "declined", "manualOff" }) do
      if state[slot] then state[slot].noticed = nil end
    end
    if self.dismissedKey ~= key then self.dismissedKey = nil end
    return
  end
  local fresh = state.outsideAliveAt and clock() - state.outsideAliveAt >= self.FRESH_VISIT_SECONDS
  state.outsideAliveAt, state.worldAgreed = nil, nil
  if fresh and state.run and state.run.key == key then self:FinishRun("run finished") end   -- the last visit's
  for _, slot in ipairs({ "declined", "manualOff" }) do
    local m = state[slot]
    if m and (m.key ~= key or fresh) then state[slot] = nil end
    state[slot .. "World"] = nil
  end
  if self.reclaimedKey and (self.reclaimedKey ~= key or fresh) then self.reclaimedKey = nil end
  if self.dismissedKey and self.dismissedKey ~= key then self.dismissedKey = nil end
end

-- Advanced Combat Logging --------------------------------------------------

function WCL:AdvancedIsOn()
  local value
  if C_CVar and C_CVar.GetCVar then
    value = C_CVar.GetCVar("advancedCombatLogging")
  elseif GetCVar then
    value = GetCVar("advancedCombatLogging")
  end
  return value == "1" or value == 1 or value == true
end

function WCL:SetAdvanced()
  local set = (C_CVar and C_CVar.SetCVar) or SetCVar
  if set then pcall(set, "advancedCombatLogging", "1") end
  return self:AdvancedIsOn()
end

function WCL:WarnAdvanced()
  if self.advancedNoticeShown then return end
  self.advancedNoticeShown = true
  sayAlways("|cffffb74dAdvanced Combat Logging is off.|r Turn it on in the game's options under Network, or the log has no health or positions.")
end

-- Called before a log this addon starts: the setting is read when the log
-- opens, so it has to be right before logging starts, never in the middle.
function WCL:PrepareAdvanced()
  local choice = self.db.advanced
  if choice == "ignore" or self:AdvancedIsOn() then return end
  if choice == "enable" then
    if inCombat() then
      self.advancedPending = true      -- fixed right after combat
      return
    end
    if self:SetAdvanced() then
      say("turned on Advanced Combat Logging, so the log has health and positions.")
      return
    end
  end
  self:WarnAdvanced()
end

-- For a log that is already running with the setting off.
function WCL:CheckRunningAdvanced()
  local choice = self.db.advanced
  if choice == "ignore" or self:AdvancedIsOn() then
    self.advancedPending = false
    return
  end
  if choice == "enable" and self.state.startedByUs then
    if inCombat() then
      self.advancedPending = true
      return
    end
    -- Our own log: restart it so its header says advanced is on.
    self.advancedPending = false
    if self:SetAdvanced() then
      self:RestartLog()
      return
    end
  end
  self.advancedPending = false
  self:WarnAdvanced()   -- the player's own log: only remind them
end

-- Off and on again, so the log's header has the new setting.
-- isOff: ours is off already, and only the second half had to wait. place: where.
function WCL:RestartLog(isOff, place)
  if not self.state.startedByUs then return end
  local kind, _, key = self:CurrentPlace()
  local function later(off) return self:RetryLater(function() self:RestartLog(off, key) end) end
  if place then   -- after a wait: is it still for here, and still what they want?
    local mode, run = self:RecordingMode(kind), self.state.run
    local agreed = key == "world" and self.state.worldAgreed or run and run.key == key and run.agreed
    if place ~= key or not (mode == "auto" or mode == "ask" and agreed) then
      if isOff then self.state.startedByUs, self.state.run = false, nil end
      return self:Evaluate()
    end
  end
  if isOff then
    local on = self:CallGame()
    if on == nil then return later(true) end
    if on then   -- somebody else started one meanwhile: that one is theirs
      self:Disown()
      self.state.externalStart = now()
      return self:Notify()
    end
  elseif self:IsLogging() and self:SetLogging(false) == nil then
    return later(false)
  end
  if self:SetLogging(true) == nil then return later(true) end
  if self:IsLogging() then
    say("turned on Advanced Combat Logging and restarted the log so it has health and positions.")
  end
end

-- Run recap ------------------------------------------------------------------

local function plural(count, one, many)
  return count .. " " .. (count == 1 and one or many)
end

-- agreed: the player said yes in this place.
function WCL:BeginRun(agreed)
  local instanceType, placeName, key = self:CurrentPlace()
  if instanceType == "none" then
    self.state.run = nil
    return
  end
  self.state.run = { key = key, place = placeName, started = now(), away = 0, kills = 0, wipes = 0, deaths = 0, agreed = agreed or nil }
end

-- The recap counts what happens inside. A corpse run belongs to the run.
function WCL:TrackRun(key)
  local run = self.state.run
  if not run then return end
  if run.key == key then
    if run.leftAt then run.away = (run.away or 0) + math.max(0, now() - run.leftAt) end
    run.leftAt = nil
  elseif not run.leftAt and not self:IsDead() then
    run.leftAt = now()
  end
end

function WCL:RunHere()
  local run = self.state.run
  if run and self:IsLogging() and run.key == select(3, self:CurrentPlace()) then return run end
end

-- One line: "The Deadmines, 31 min, 4 boss kills, you died once". Nil for short runs.
function WCL:RecapText()
  local run = self.state.run
  if not run then return nil end
  local seconds = (run.leftAt or now()) - run.started - (run.away or 0)
  if seconds < self.MIN_RECAP_SECONDS then return nil end
  local parts = {
    (run.place and run.place ~= "" and run.place or "Your run") .. ", " .. math.floor(seconds / 60 + 0.5) .. " min",
  }
  if run.kills > 0 then table.insert(parts, plural(run.kills, "boss kill", "boss kills")) end
  if run.wipes > 0 then table.insert(parts, plural(run.wipes, "wipe", "wipes")) end
  if run.deaths == 0 then
    table.insert(parts, "you didn't die")
  elseif run.deaths == 1 then
    table.insert(parts, "you died once")
  else
    table.insert(parts, "you died " .. run.deaths .. " times")
  end
  return table.concat(parts, ", ")
end

function WCL:FinishRun(lead)
  local recap = self.db.recap and self:RecapText() or nil
  self.state.run = nil
  if not self.db.chat then
    -- Chat messages off, recap on: just the recap.
    if recap then sayAlways("run recorded. " .. recap .. ".") end
    return
  end
  local line = lead or "stopped recording"
  if recap then line = line .. ". " .. recap end
  sayAlways(line .. ".")
end

function WCL:OnEncounterEnd(success)
  local run = self:RunHere()
  if not run then return end
  if issecretvalue and issecretvalue(success) then return end
  if success == 1 or success == true then
    run.kills = run.kills + 1
  else
    run.wipes = run.wipes + 1
  end
end

function WCL:OnPlayerDead()
  local run = self:RunHere()
  if run then run.deaths = run.deaths + 1 end
end

-- Starting and stopping ----------------------------------------------------

function WCL:HideKeep()
  if self.keepShown and StaticPopup_Hide then StaticPopup_Hide("WOWCOACH_KEEP") end
  self.keepShown = nil
end

function WCL:KeepRecording(token)
  if not self.stopPending or token ~= self.stopToken or not self.state.startedByUs or not self:IsLogging() then
    return
  end
  local started = self:RecordingSince()
  self:CancelStop()
  if self.state.run then self:FinishRun("run finished") end
  self.state.startedByUs = false
  self.state.externalStart, self.state.externalBy = started or now(), "player"
  sayAlways("recording will continue until you use /wowcoach stop.")
  self:Notify()
end

function WCL:CancelStop()
  self:HideKeep()
  self.stopToken = self.stopToken + 1
  self.stopPending = false
  self.stopAt = nil
  if self.state then self.state.stopDue = nil end
end

-- Returns true when recording, false when the game refused, nil when it has to
-- wait for the game's limit. Options: by = "player" for a start by hand,
-- run = a run to carry on, message = said instead of the usual line.
function WCL:Start(placeName, options)
  options = options or {}
  self:CancelStop()
  self.reclaimPending = nil
  self:HideAsk()
  if self:IsLogging() then return true end
  self:PrepareAdvanced()
  -- Never claim a log that was already running: find out first, also after a
  -- wait, when the player or another addon may have started one meanwhile.
  local off, turn = self.known and not self.unsure and not self.outside, self.turn
  if not off then
    local on = self:CallGame()
    -- It was somebody's choice that it is off: that decides first.
    if self.turn ~= turn and options.by ~= "player" then self:Evaluate() return nil end
    if on then self:Notify() return true end
    off = on == false
  end
  local started
  if off then started = self:SetLogging(true) end
  if started == nil then
    local _, _, key = self:CurrentPlace()
    self:RetryLater(function()
      local instanceType, _, here = self:CurrentPlace()
      local refused = self:Remembers("manualOff", here) or self:Remembers("declined", here)
      if options.by == "player" or (here == key and not refused and (self:RecordingMode(instanceType) == "auto" or (options.agreed and self:Wants(instanceType)))) then
        self:Start(placeName, options)
      end
    end)
    if self.retry and options.by == "player" then self.retry.wish = true end
    return nil
  end
  if not started then
    if options.by ~= "player" then sayAlways("WoW did not start logging. Check /wowcoach status or use /wowcoach start.") end
    self:Notify()
    return false
  end
  self.retry = nil
  self.state.startedByUs, self.startedHere = true, true
  self.state.startedAt = now()
  self.state.externalStart, self.state.externalBy = nil, nil
  local yes = options.agreed or options.by == "player"
  local _, _, key = self:CurrentPlace()
  self:BeginRun(yes)
  if options.run then self.state.run = options.run end
  self.state.worldAgreed = yes and key == "world" or nil
  if options.by == "player" then self:ForgetAnswers(key) end
  -- Started by hand outside the places they chose: they decide when it stops.
  if options.by == "player" and not self:Wants((self:CurrentPlace())) then
    self.state.startedByUs = false
    self.state.run = nil
    self.state.externalStart, self.state.externalBy = now(), "player"
  end
  if options.message then
    sayAlways(options.message)
  elseif placeName and placeName ~= "" then
    say("recording a combat log for " .. placeName .. ".")
  else
    say("recording a combat log.")
  end
  self:Notify()
  return true
end

-- retry: what to do instead of a plain second try when the game makes us wait.
function WCL:Stop(lead, retry)
  local due = self.state.stopDue
  self:CancelStop()
  self.advancedPending = false   -- a log about to end is not restarted
  if self:IsLogging() then
    local stopped = self:SetLogging(false)
    if not stopped then self.state.stopDue = due end   -- still due, also after a reload
    if stopped == nil then
      return self:RetryLater(retry or function() self:Stop(lead) end)
    elseif not stopped then
      self.retry = nil
      if not self.stopRefused then sayAlways("WoW is still recording. Check /wowcoach status or use /wowcoach stop.") end
      self:Notify()
      return false
    end
    self:FinishRun(lead)
  end
  self.retry, self.stopRefused = nil, nil
  self.state.stopDue = nil
  self.state.startedByUs = false
  self.state.externalStart, self.state.externalBy = nil, nil
  self.state.run = nil
  self:Notify()
  return true
end

function WCL:StopCountdown()
  if not self.stopAt then return nil end
  return self.FormatElapsed(math.ceil(self.stopAt - now()))
end

function WCL:ScheduleStop()
  if self.stopPending then return end
  local run = self.state.run
  if run and not run.leftAt and run.key ~= select(3, self:CurrentPlace()) then run.leftAt = now() end
  self.stopToken = self.stopToken + 1
  local token = self.stopToken
  local delay = self.db.stopDelay or 0
  -- A reload in the middle of the countdown goes on where it was.
  if self.state.stopDue then delay = math.min(delay, math.max(1, self.state.stopDue - clock())) end
  if delay <= 0 or not (C_Timer and C_Timer.After) then
    self:FireStop()
    return
  end
  self.stopPending = true
  self.stopAt = now() + delay
  self.state.stopDue = clock() + delay
  say("recording will stop in " .. self:StopCountdown() .. ". Returning to a recorded zone cancels the timer.")
  C_Timer.After(delay, safe(function()
    if token == self.stopToken then self:FireStop() end
  end))
  if self.db.askToKeep then
    if not self:UsesGamepadUI() and StaticPopup_Show then
      self.keepShown = StaticPopup_Show("WOWCOACH_KEEP", nil, nil, { token = token })
    end
    if not self.keepShown then sayAlways("keep recording? Type /wowcoach keep before the timer ends.") end
  end
  self:Notify()
end

function WCL:FireStop(repeated)
  self:HideKeep()
  self.stopPending = false
  self.stopAt = nil
  local instanceType, _, key = self:CurrentPlace()
  if self.db.stopWhen ~= "leave" or self:Wants(instanceType) then return self:Evaluate() end
  if self.db.keepWhileDead and self:IsDead() then return self:Notify() end
  if not (self.state.startedByUs and self:IsLogging()) then return self:Notify() end
  local run = self.state.run
  local stillHere = run and run.key == key
  local result = self:Stop(stillHere and "stopped recording" or "you left, so recording stopped",
    function() self:FireStop(repeated) end)
  if self.retry then self.retry.leaving = true end
  if result == false and not repeated and C_Timer and C_Timer.After then
    -- A refused stop is distinct from throttling. Retry once, and only if
    -- nothing (manual action, new visit, settings change) superseded it.
    local token = self.stopToken
    C_Timer.After(self.LIMIT_SECONDS, safe(function()
      if token == self.stopToken then self:FireStop(true) end
    end))
  end
end

-- Called when the stop delay changes, so a pending stop uses the new value.
function WCL:SetStopDelay(seconds)
  self.db.stopDelay = seconds
  if self.stopPending then
    self:CancelStop()
    self:ScheduleStop()
  end
  self:Notify()
end

-- The prompt for "ask me each time".
function WCL:ShowAsk(placeName, key)
  if self.askingKey == key then return end
  if self:UsesGamepadUI() then
    self.dismissedKey = key   -- asked once per visit
    sayAlways("record " .. (placeName or "here") .. "? Type /wowcoach start or Shift-click the minimap icon.")
    self:Notify()
    return
  end
  if not StaticPopup_Show then return end
  local shown = StaticPopup_Show("WOWCOACH_ASK", placeName or "this instance", nil, { key = key, name = placeName })
  if not shown then return end   -- no free popup slot: try again on the next event
  self.askingKey = key
  self:Notify()
end

function WCL:HideAsk()
  local asking = self.askingKey
  self.askingKey = nil
  if asking and StaticPopup_Hide then StaticPopup_Hide("WOWCOACH_ASK") end
end

-- The popup went away without an answer (Escape, or another popup took its
-- place): don't ask again until the next visit, and say how to record anyway.
function WCL:AskHidden(data)
  if data and self.askingKey == data.key then
    self.askingKey = nil
    self.dismissedKey = data.key
    say("not recording for now. Type /wowcoach start to record here.")
    self:Notify()
  end
end

function WCL:AnswerAsk(data, yes)
  if not data or data.key ~= self.askingKey then return end
  self.askingKey = nil
  local _, _, key = self:CurrentPlace()
  if key ~= data.key then self:Notify() return end
  if yes then
    self:Start(data.name, { agreed = true })
  else
    self:Remember("declined", data.key)
    say("not recording here. Type /wowcoach start if you change your mind.")
    self:Notify()
  end
end

-- Tells the player once per visit why a chosen place isn't being recorded.
function WCL:NoticeBlocked(slot, placeName)
  local m = self.state[slotOf(slot, (select(3, self:CurrentPlace())))]
  if not m or m.noticed then return end
  m.noticed = true
  local why = slot == "manualOff" and "you stopped it here earlier" or "you said no earlier"
  sayAlways("not recording " .. (placeName and ("in " .. placeName .. " ") or "") .. "because " .. why .. ". Type /wowcoach start to record.")
end

-- After loading, the game may be over its limit and not say whether a log is
-- running. Nothing is decided before it answers. True once it has.
function WCL:FirstAnswer()
  local on = self:CallGame()
  if on == nil then
    if not self.asking and C_Timer and C_Timer.After then
      self.asking = true
      C_Timer.After(math.max(1, (self.limitedUntil or now()) - now()), safe(function()
        self.asking = nil
        self:Evaluate()
      end))
    end
    return false
  end
  if not on and not self:IsLogging() then self:Disown() end
  return true
end

-- A log from the place before doesn't run on where the player wants to be asked,
-- or said no. True when it still does for now and nothing else may happen.
function WCL:EndForConsent()
  local result = self:Stop("run finished", function() end)   -- after a wait, look again where we are
  if result == false then
    self.stopRefused = true   -- said once
    local retry = {}
    self.retry = retry
    if C_Timer and C_Timer.After then
      C_Timer.After(self.LIMIT_SECONDS, safe(function()
        if self.retry ~= retry then return end
        self.retry = nil
        self:Evaluate()
      end))
    end
  end
  return not result
end

-- Whatever runs now isn't ours, or nothing runs.
function WCL:Disown()
  local state = self.state
  self.reclaimPending = nil
  local asked = state.stopAsked or state.stopSeen
  if asked then self:Remember("manualOff", asked, true) end   -- it is off: what they asked for
  state.stopSeen, state.worldAgreed = nil, nil
  state.startedByUs, state.run, state.stopDue, state.stopAsked = false, nil, nil, nil
  state.externalStart, state.externalBy = nil, nil
end

-- The one place that decides what to do. Safe to call at any time.
function WCL:Evaluate()
  if not self.db or not self.supported then return end
  -- Before the first loading screen ends nobody knows whether this is a reload
  -- or a new login, and so whose log it is.
  if not self.entered then return self:Notify() end
  if (not self.known or self.state.stopAsked and self.unsure and not self.retry) and not self:FirstAnswer() then return self:Notify() end
  if not self.outside then self.state.stopSeen = nil end
  local instanceType, placeName, key = self:CurrentPlace()
  self.currentRule = nil
  self:Discover(instanceType, placeName, key)
  self:TrackVisit(instanceType, key)
  self:TrackRun(key)
  if self.askingKey and (self.askingKey ~= key or self:RecordingMode(instanceType) ~= "ask") then self:HideAsk() end
  if self.reclaimPending then
    if self.reclaimPending.key == key and not self:IsLogging() then return self:Notify() end
    self.reclaimPending = nil   -- moved on, or it's already back on
  end
  -- Back before a late stop got through: the stop is off.
  if self.retry and self.retry.leaving and self:Wants(instanceType) then self.retry = nil end
  if self.retry then return self:Notify() end   -- looks again once the game answers
  local asked = self.state.stopAsked   -- "/wowcoach stop" before a reload, or before the game answered
  if asked then
    self.state.stopAsked = nil
    if self:IsLogging() then self:StopByHand(asked) end
    if self.retry then return self:Notify() end
  end

  local turn = self.turn
  self:RefreshLogging()
  if self.turn ~= turn then return self:Evaluate() end   -- somebody else switched it: that is settled now
  local logging = self:IsLogging()
  if not logging and self.state.startedByUs then
    -- Our log went off without us: /combatlog or another addon, and the hook
    -- didn't see it. Treat it as the player's choice.
    local run = self.state.run
    self:Remember("manualOff", run and run.key or key, true)
    self:SayStopped(instanceType, nil)
  end
  if not logging then
    self.state.startedByUs = false
    self.state.run = nil
    self.state.externalStart, self.state.externalBy = nil, nil
  end

  if self:Wants(instanceType) then
    local run = self.state.run
    local mode = self:RecordingMode(instanceType)
    self:CancelStop()
    -- A corpse run through a recorded open world is still the run.
    if instanceType == "none" and run and logging and self.db.keepWhileDead and self:IsDead() then return self:Notify() end
    if logging and self.state.startedByUs and self.db.stopWhen == "leave"
      and (instanceType == "none" and run or instanceType ~= "none" and not (run and run.key == key))
      and (mode == "ask" or self:Remembers("manualOff", key) or self:Remembers("declined", key)) then
      if self:EndForConsent() then return self:Notify() end
      logging = false
    end
    if logging then
      if self.state.startedByUs then
        if instanceType == "none" then
          -- Back in the open world, which they also record: the instance run is over.
          if run then self:FinishRun("run finished") end
        elseif not run or run.key ~= key then
          -- Straight into another instance (or in from the recorded open world).
          if run then self:FinishRun("run finished") end
          self:BeginRun()
        end
      end
      self:CheckRunningAdvanced()
    elseif self:Remembers("manualOff", key) then
      self:NoticeBlocked("manualOff", instanceType ~= "none" and placeName or nil)
    elseif self:Remembers("declined", key) then
      self:NoticeBlocked("declined", instanceType ~= "none" and placeName or nil)
    else
      local name = instanceType ~= "none" and placeName or nil
      if mode ~= "ask" then
        self:Start(name)
      elseif self.dismissedKey ~= key then
        self:ShowAsk(name, key)
      end
    end
    self:Notify()
    return
  end

  self:HideAsk()
  if logging and self.state.startedByUs and self.db.stopWhen == "leave" then
    if self.db.keepWhileDead and self:IsDead() then
      self:CancelStop()   -- decide again once the player is alive
    else
      self:ScheduleStop()
    end
  else
    self:CancelStop()
  end
  self:Notify()
end

-- Other addons share the one combat log switch --------------------------------

-- Who called LoggingCombat? Reads the call stack from inside our hook.
-- Returns "addon" and its folder name, "player" for /combatlog and macros, or
-- nil when it can't tell. A slash command or a click on another addon's button
-- is the player's doing, so it counts as "player".
function WCL:FindCaller()
  if type(debugstack) ~= "function" then return nil end
  local ok, stack = pcall(debugstack, 2, 40, 40)
  if not ok or type(stack) ~= "string" then return nil end
  local kind, name
  for line in stack:gmatch("[^\n]+") do
    local addon = line:match("AddOns[\\/]([^\\/]+)[\\/]")
    local blizzard = line:find("FrameXML", 1, true) or (addon and addon:find("^Blizzard_"))
    if blizzard then
      if line:find("Chat", 1, true) then return "player" end
      kind = kind or "player"
    elseif addon and addon ~= self.addonName and not kind then
      kind, name = "addon", addon
    end
  end
  if kind == "addon" and type(GetMouseButtonClicked) == "function" then
    local clicked, button = pcall(GetMouseButtonClicked)
    if clicked and type(button) == "string" and button ~= "" then return "player" end
  end
  return kind, name
end

-- Logging stopped and it wasn't us. In a place they chose to record this is
-- said even with chat messages off: the rest of the run is being lost.
function WCL:SayStopped(instanceType, addon)
  local speak = self:Wants(instanceType) and sayAlways or say
  if addon then
    speak(addon .. " turned combat logging off, so WowCoach is leaving it off here. Turn off automatic logging in " .. addon .. ", or type /wowcoach start.")
  else
    speak("logging was turned off by you or another addon. Type /wowcoach start to record here again.")
  end
end

-- Another addon stopped the log where the player wants one: turn it back on,
-- once per visit. If it happens again we leave it, so two addons never fight.
-- agreed: they said yes here, so it isn't asked again.
function WCL:ScheduleReclaim(key, addon, run, agreed)
  local pending = { key = key, by = addon, run = run }
  self.reclaimedKey = key
  self.reclaimPending = pending
  C_Timer.After(self.RECLAIM_SECONDS, safe(function()
    if self.reclaimPending ~= pending then return end
    self.reclaimPending = nil
    local instanceType, _, here = self:CurrentPlace()
    local mode = self:RecordingMode(instanceType)
    if here == key and (mode == "auto" or mode == "ask" and agreed) and not self:IsLogging() then
      self:Start(nil, {
        run = pending.run,   -- still the same run
        agreed = agreed,
        message = addon .. " turned combat logging off, so WowCoach turned it back on. If both log automatically, turn that off in " .. addon .. ".",
      })
    end
    self:Evaluate()
  end))
end

-- Notice /combatlog and other addons turning logging on or off. The player's
-- own choice always wins; another addon's stop is undone once.
-- The game may confirm it only later, when it is over its limit. Until then we
-- keep who did what and where, and the first answer from the game settles it.
function WCL:OnLoggingCombatCalled(wanted)
  if self.selfCall or not self.db then return end
  wanted = wanted and true or false
  local outside = self.outside
  if not outside and wanted == self:IsLogging() then return end   -- a call that changed nothing
  local caller, addon = self:FindCaller()
  if not outside then
    outside = { before = self:IsLogging(), ours = self.state.startedByUs }
    self.outside = outside
  end
  local call = { caller = caller, addon = addon, place = (select(3, self:CurrentPlace())) }
  -- Off since an earlier call: that one counts. But a player's stop beats an addon's.
  local already = outside.stop and not outside.start and not (caller ~= "addon" and outside.stop.caller == "addon")
  if wanted then outside.start = call elseif not already then outside.stop, outside.start = call, nil end
  if caller ~= "addon" and self.retry then self.retry.wish = nil end   -- they changed their mind
  -- Also after a reload: who stopped it, and that a new one may be theirs.
  if wanted then self.state.stopSeen = nil
  elseif not already then self.state.stopSeen = caller ~= "addon" and call.place or nil end
  if outside.stop and outside.start then self.state.startedByUs = false end
  if self:CallGame() == nil and C_Timer and C_Timer.After then
    C_Timer.After(self.LIMIT_SECONDS, safe(function()
      if self.outside == outside then self:CallGame() end
    end))
  end
end

function WCL:Resolve(on, outside)
  self.state.stopSeen = nil
  -- Still on, but stopped and started again meanwhile: then it is theirs.
  local replaced = on and outside.stop and outside.start
  if on == outside.before and not replaced then return end
  self.turn = self.turn + 1
  if not on then self.state.startedByUs = outside.ours end   -- nobody started a new one: it was still ours that ended
  local call = on and outside.start or not on and outside.stop or {}
  self:OnLoggingChanged(on, call.caller, call.addon, call.place)
end

-- where: the place of the call; the game may have confirmed it only later.
function WCL:OnLoggingChanged(on, caller, addon, where)
  local instanceType, _, key = self:CurrentPlace()
  if self.entered then self:TrackVisit(instanceType, key) end   -- the last visit's yes doesn't count here
  local wasOurs, run = self.state.startedByUs, self.state.run
  if not self.entered and not on then return self:Notify() end   -- whose it was isn't known yet
  self:CancelStop()
  self.reclaimPending = nil
  if not (self.retry and self.retry.wish) then self.retry = nil end   -- a start they typed still counts
  self.state.startedByUs = false   -- if it's on, it's theirs: never stop it for them
  self.state.run = nil
  if on then
    if caller ~= "addon" then self:ForgetAnswers(where or key) end
    self.state.externalStart = now()
    self.state.externalBy = addon or (caller == "player" and "player") or nil
    self:HideAsk()
  else
    self.state.externalStart, self.state.externalBy = nil, nil
    if self.state.stopAsked then   -- off now, as they asked before
      self:Remember("manualOff", self.state.stopAsked, true)
      self.state.stopAsked = nil
    end
    if where and where ~= key then   -- it was about the place before
      if caller ~= "addon" then self:Remember("manualOff", where, true) end
      return self:Evaluate()
    end
    local wanted = self:Wants(instanceType)
    local said = wasOurs and (key == "world" and self.state.worldAgreed or run and run.key == key and run.agreed) or false
    local agreed = said or self:RecordingMode(instanceType) == "auto"
    local refused = self:Remembers("manualOff", key) or self:Remembers("declined", key)
    if caller == "addon" and wanted and not refused and self.reclaimedKey ~= key
      and agreed and C_Timer and C_Timer.After then
      self:ScheduleReclaim(key, addon, wasOurs and run or nil, said)
    elseif caller == "addon" and wanted and not refused and not agreed then
      return self:Evaluate()   -- nobody has asked the player about this place yet
    elseif not (caller == "addon" and refused) then
      self:Remember("manualOff", key, true)     -- do not turn it back on here
      if wasOurs or wanted then self:SayStopped(instanceType, addon) end
    end
  end
  self:Notify()
end

-- A log left running outside the chosen places (one the player started, or
-- "keep going until I stop it") grows without limit. Say so once per log.
-- The hour counts from when the log was last seen in a chosen place.
function WCL:CheckLongLog()
  if self.db and not self.retry then
    local before = self:IsLogging()
    self:RefreshLogging()
    if self:IsLogging() ~= before then self:Evaluate() end
  end
  if not self.db or not self:IsLogging() then
    self.outsideSince, self.longLogReminded = nil, false
    return
  end
  local instanceType = self:CurrentPlace()
  if not self.db.longLogReminder or self.stopPending or self:Wants(instanceType) then
    self.outsideSince = nil
    return
  end
  if not self.outsideSince then
    self.outsideSince = now()
    return
  end
  if not self.longLogReminded and now() - self.outsideSince >= self.LONG_LOG_SECONDS then
    self.longLogReminded = true
    sayAlways("your combat log has been on for over an hour outside the places you chose to record, so the file keeps growing. Type /wowcoach stop to turn it off.")
  end
end

-- Status text, shared by the slash command, the badge and the options.
function WCL:StatusText()
  if not self.supported then return "This game version can't turn on the combat log from an addon." end
  if self.retry then return "Waiting a few seconds: the game limits how often the combat log can be switched." end
  local instanceType, placeName = self:CurrentPlace()
  if self:IsLogging() then
    local by = self.state.externalBy
    local whose = " (turned on by you or another addon)"
    if self.state.startedByUs then
      whose = ""
    elseif by == "player" then
      whose = " (you turned it on)"
    elseif by then
      whose = " (" .. by .. " turned it on)"
    end
    if self.stopPending then
      return "Recording" .. whose .. ". Stops in " .. self:StopCountdown() .. "."
    end
    return "Recording" .. whose .. "."
  end
  if self.db.mode == "off" then return "Not recording. Automatic recording is off." end
  if self:Wants(instanceType) then
    if self.askingKey then return "Waiting for your answer." end
    if self.dismissedKey then return "Not recording. Type /wowcoach start to record here." end
    if instanceType ~= "none" and placeName then return "Not recording in " .. placeName .. "." end
    return "Not recording."
  end
  local db = self.db
  if db.mode == "auto" and db.dungeons and db.raids and not next(db.rules)
    and not (db.arenas or db.battlegrounds or db.scenarios or db.world) then
    return "Idle. Waiting for a dungeon or raid."
  end
  return "Idle. This location isn't selected."
end

-- Recording badge -------------------------------------------------------------

local function formatElapsed(seconds)
  seconds = math.max(0, math.floor(seconds))
  local h, m, s = math.floor(seconds / 3600), math.floor(seconds / 60) % 60, seconds % 60
  if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
  return string.format("%d:%02d", m, s)
end
WCL.FormatElapsed = formatElapsed

function WCL:CreateIndicator()
  if self.indicator or not CreateFrame then return end
  local frame = CreateFrame("Frame", "WowCoachIndicator", UIParent)
  frame:SetSize(180, 22)
  frame:SetFrameStrata("MEDIUM")
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  frame:RegisterForDrag("LeftButton")

  local bg = frame:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.55)

  local dot = frame:CreateTexture(nil, "ARTWORK")
  dot:SetSize(10, 10)
  dot:SetPoint("LEFT", 7, 0)
  frame.dot = dot

  local text = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
  text:SetPoint("LEFT", dot, "RIGHT", 6, 0)
  text:SetPoint("RIGHT", -6, 0)
  text:SetJustifyH("LEFT")
  frame.text = text

  frame:SetScript("OnDragStart", function(f)
    if not WCL.db.indicatorLocked then f:StartMoving() end
  end)
  frame:SetScript("OnDragStop", function(f)
    f:StopMovingOrSizing()
    local point, _, relativePoint, x, y = f:GetPoint()
    local p = { point, relativePoint, x, y }
    if validPoint(p) then WCL.db.indicatorPoint = p end
  end)
  frame:SetScript("OnMouseUp", function(_, button)
    if button == "RightButton" then WCL:OpenOptions() end
  end)
  frame:SetScript("OnEnter", function(f)
    if not GameTooltip then return end
    GameTooltip:SetOwner(f, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("|T" .. self.LOGO .. ":20:20|t  WowCoach")
    GameTooltip:AddLine(WCL:StatusText(), 1, 1, 1, true)
    GameTooltip:AddLine("Drag to move. Right-click for options.", 0.7, 0.7, 0.7, true)
    GameTooltip:Show()
  end)
  frame:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)

  -- Elapsed time, refreshed once a second while recording.
  local since = 0
  frame:SetScript("OnUpdate", safe(function(_, elapsed)
    since = since + (elapsed or 0)
    if since < 1 then return end
    since = 0
    WCL:UpdateIndicatorText()
  end))

  self.indicator = frame
  self:PlaceIndicator()
end

function WCL:PlaceIndicator()
  local frame = self.indicator
  if not frame then return end
  frame:ClearAllPoints()
  local p = self.db.indicatorPoint
  if validPoint(p) then
    frame:SetPoint(p[1], UIParent, p[2], p[3], p[4])
  else
    frame:SetPoint("TOP", UIParent, "TOP", 0, -24)
  end
end

function WCL:RecordingSince()
  local run = self.state.run
  -- One log can go through several runs; the time shown is the log's.
  return (self.state.startedByUs and self.state.startedAt) or (run and run.started) or self.state.externalStart
end

function WCL:UpdateIndicatorText()
  local frame = self.indicator
  if not frame or not frame.shownState then return end
  if frame.shownState == "rec" then
    local started = self:RecordingSince()
    local label = self.stopPending and ("REC   Stops in " .. self:StopCountdown()) or "WowCoach: recording"
    if started and not self.stopPending then label = "WowCoach: REC " .. formatElapsed(now() - started) end
    frame.text:SetText(label)
  else
    frame.text:SetText("WowCoach: not recording")
  end
end

function WCL:UpdateIndicator()
  local frame = self.indicator
  if not frame then return end
  -- A locked badge lets clicks through to whatever is under it.
  frame:EnableMouse(not self.db.indicatorLocked)
  local instanceType = self:CurrentPlace()
  local logging = self:IsLogging()
  if not self.db.indicator or (not logging and not self:Wants(instanceType)) then
    frame.shownState = nil
    frame:Hide()
    return
  end
  if logging then
    frame.shownState = "rec"
    frame.dot:SetColorTexture(0.9, 0.2, 0.2, 1)
  else
    frame.shownState = "off"
    frame.dot:SetColorTexture(0.5, 0.5, 0.5, 1)
  end
  self:UpdateIndicatorText()
  frame:Show()
end

-- Minimap dot -----------------------------------------------------------------

-- A tiny status light. Amber is the one that matters: this place should be
-- recorded and isn't.
local DOT_COLORS = {
  recording = { 0.93, 0.15, 0.15 },
  missing = { 1, 0.7, 0.1 },
  idle = { 0.55, 0.55, 0.55 },
}
local CIRCLE = "Interface\\CharacterFrame\\TempPortraitAlphaMask"

function WCL:DotState()
  if self:IsLogging() then return "recording" end
  if self.supported and self:Wants((self:CurrentPlace())) then return "missing" end
  return "idle"
end

function WCL:PlaceMinimapDot(angle)
  local dot = self.minimapDot
  if not dot then return end
  local radians = math.rad(angle or self.db.minimapAngle)
  local x, y = math.cos(radians), math.sin(radians)
  if GetMinimapShape and GetMinimapShape() == "SQUARE" then
    local edge = math.max(math.abs(x), math.abs(y))
    x, y = x / edge, y / edge
  end
  dot:ClearAllPoints()
  dot:SetPoint("CENTER", Minimap, "CENTER", x * (Minimap:GetWidth() / 2 + 4), y * (Minimap:GetHeight() / 2 + 4))
end

local function cursorAngle()
  local mx, my = Minimap:GetCenter()
  local scale = Minimap:GetEffectiveScale()
  local cx, cy = GetCursorPosition()
  return math.floor(math.deg(math.atan2(cy / scale - my, cx / scale - mx)) + 0.5) % 360
end

function WCL:ShowDotTooltip()
  if not GameTooltip or not self.minimapDot then return end
  GameTooltip:SetOwner(self.minimapDot, "ANCHOR_LEFT")
  GameTooltip:AddLine("|T" .. self.LOGO .. ":20:20|t  WowCoach")
  GameTooltip:AddLine(self:StatusText(), 1, 1, 1, true)
  local since = self:IsLogging() and self:RecordingSince()
  if since then GameTooltip:AddLine("Recording for " .. formatElapsed(now() - since), 1, 1, 1) end
  local collected = OneForAllMinimapCollectorBar and self.minimapDot:GetParent() == OneForAllMinimapCollectorBar
  if ns.PlanUI then GameTooltip:AddLine("Click: " .. ns.PlanUI:ClickText(), 1, 1, 1, true) end
  GameTooltip:AddLine((ns.PlanUI and "Shift-click" or "Click") .. " to start or stop recording. Right-click for options.", 0.7, 0.7, 0.7, true)
  GameTooltip:AddLine(collected and "Shift + Alt + drag outside the bar to restore the minimap icon." or "Drag to move.", 0.7, 0.7, 0.7, true)
  GameTooltip:Show()
end

function WCL:CreateMinimapDot()
  if self.minimapDot or not CreateFrame or not Minimap then return end
  -- Parented after it's made: the controller interface hooks CreateFrame and
  -- can end up running its own code inside ours when the parent is a game frame.
  local dot = CreateFrame("Button", "WowCoachMinimapDot")
  dot:SetParent(Minimap)
  dot:SetSize(26, 26)
  dot:SetFrameStrata("MEDIUM")
  dot:SetFrameLevel((Minimap:GetFrameLevel() or 1) + 8)
  dot:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  dot:RegisterForDrag("LeftButton")

  local rim = dot:CreateTexture(nil, "BACKGROUND")
  rim:SetTexture(CIRCLE)
  rim:SetVertexColor(0, 0, 0, 0.85)
  rim:SetSize(26, 26)
  rim:SetPoint("CENTER")
  local icon = dot:CreateTexture(nil, "ARTWORK")
  icon:SetTexture(self.LOGO)
  icon:SetSize(22, 22)
  icon:SetPoint("CENTER")
  local ring = dot:CreateTexture(nil, "OVERLAY", nil, 0)
  ring:SetTexture(CIRCLE)
  ring:SetVertexColor(0, 0, 0, 1)
  ring:SetSize(12, 12)
  ring:SetPoint("BOTTOMRIGHT", 2, -2)
  local light = dot:CreateTexture(nil, "OVERLAY", nil, 1)
  light:SetTexture(CIRCLE)
  light:SetSize(9, 9)
  light:SetPoint("CENTER", ring, "CENTER")
  dot.light = light

  dot:SetScript("OnClick", safe(function(_, button)
    if button ~= "RightButton" and (not ns.PlanUI or IsShiftKeyDown and IsShiftKeyDown()) then
      WCL:Slash(WCL:IsLogging() and "stop" or "start")
      WCL:ShowDotTooltip()
    else
      if GameTooltip then GameTooltip:Hide() end
      WCL:Click(button)
    end
  end))
  local dragging = false
  dot:SetScript("OnEnter", safe(function()
    if dragging then return end
    WCL:ShowDotTooltip()
    if not GameTooltip or not GameTooltip.IsOwned then return end
    local elapsed = 0
    dot:SetScript("OnUpdate", safe(function(_, dt)
      elapsed = elapsed + dt
      if elapsed < 1 then return end
      elapsed = 0
      if GameTooltip:IsOwned(dot) then WCL:ShowDotTooltip() end
    end))
  end))
  dot:SetScript("OnLeave", function()
    if not dragging then dot:SetScript("OnUpdate", nil) end
    if GameTooltip then GameTooltip:Hide() end
  end)
  dot:SetScript("OnDragStart", function(f)
    dragging = true
    if GameTooltip then GameTooltip:Hide() end
    f:SetScript("OnUpdate", safe(function() WCL:PlaceMinimapDot(cursorAngle()) end))
  end)
  dot:SetScript("OnDragStop", safe(function(f)
    dragging = false
    f:SetScript("OnUpdate", nil)
    WCL.db.minimapAngle = cursorAngle()
    WCL:PlaceMinimapDot()
  end))
  Minimap:HookScript("OnSizeChanged", safe(function() WCL:PlaceMinimapDot() end))

  self.minimapDot = dot
  self:PlaceMinimapDot()
  self:UpdateMinimapDot()
end

function WCL:UpdateMinimapDot()
  local dot = self.minimapDot
  if not dot then return end
  if not self.db.minimap then dot:Hide() return end
  dot.state = self:DotState()
  local color = DOT_COLORS[dot.state]
  dot.light:SetVertexColor(color[1], color[2], color[3], 1)
  dot:Show()
end

-- Options and slash command ----------------------------------------------------

-- The options in a window of our own. True when it is open.
function WCL:ShowSettings()
  local ok, open = pcall(ns.ShowSettings or function() end, self)
  if not ok and geterrorhandler then pcall(geterrorhandler(), open) end
  return ok and open or false
end

function WCL:OpenOptions()
  if inCombat() then
    sayAlways("options open after combat.")
    self.openAfterCombat = true
    return
  end
  if self:UsesGamepadUI() then
    -- Our own window, never the game's: see UsesGamepadUI.
    if self:ShowSettings() then return end
    sayAlways("with the controller interface on, open the options from the game menu: Options > AddOns > WowCoach. Or type /wowcoach help.")
    return
  end
  if self.optionsCategory and Settings and Settings.OpenToCategory then
    local category = self.optionsCategory
    local id = category.GetID and category:GetID() or category.ID
    Settings.OpenToCategory(id)
  elseif self.optionsPanel and InterfaceOptionsFrame_OpenToCategory then
    InterfaceOptionsFrame_OpenToCategory(self.optionsPanel)
    InterfaceOptionsFrame_OpenToCategory(self.optionsPanel)
  else
    sayAlways("/wowcoach status | start | stop | mode auto|ask|off")
  end
end

local MODE_TEXT = { auto = "automatically", ask = "after asking you" }

function WCL:SettingsSummary()
  local db, places = self.db, {}
  for _, entry in ipairs({
    { "dungeons", "dungeons" }, { "raids", "raids" }, { "battlegrounds", "battlegrounds" },
    { "arenas", "arenas" }, { "scenarios", "scenarios" }, { "world", "the open world" },
  }) do
    if db[entry[1]] then table.insert(places, entry[2]) end
  end
  local where = #places > 0 and table.concat(places, ", ") or "nowhere"
  local stop
  if db.stopWhen == "never" then
    stop = "keeps going until you stop it"
  elseif db.stopDelay == 0 then
    stop = "stops as soon as you leave"
  else
    local minutes = db.stopDelay / 60
    stop = "stops " .. (minutes == 1 and "1 minute" or (minutes .. " minutes")) .. " after you leave"
  end
  local advanced = self:AdvancedIsOn() and "on" or "off"
  if db.mode == "off" then
    return "Automatic recording is off, so it records only when you start it. Advanced Combat Logging is " .. advanced .. "."
  end
  local prefix = next(db.rules) and ("Here: " .. self:RecordingMode((self:CurrentPlace())) .. ". Default: ") or ""
  return prefix .. "Records " .. MODE_TEXT[db.mode] .. " in " .. where .. ", " .. stop .. ". Advanced Combat Logging is " .. advanced .. "."
end

function WCL:Slash(input)
  local command, rest = tostring(input or ""):match("^%s*(%S*)%s*(.-)%s*$")
  command = (command or ""):lower()
  rest = (rest or ""):lower()

  if ns.PlanUI and ns.PlanUI:Command(command) then return end
  if command == "" or command == "options" or command == "config" then
    self:OpenOptions()
  elseif command == "status" then
    sayAlways(self:StatusText())
    if self.supported then sayAlways(self:SettingsSummary()) end
  elseif command == "help" or command == "?" then
    sayAlways("/wowcoach opens the options. /wowcoach status shows what it's doing. /wowcoach start and /wowcoach stop record or stop right now. /wowcoach keep cancels the countdown. /wowcoach mode auto, ask or off changes when it records. " .. (ns.PlanUI and "/wowcoach plan opens the raid plan and /wowcoach myjob shows your job. " or "") .. "You can also bind a key to start and stop under Key Bindings > AddOns.")
  elseif not self.supported then
    sayAlways(self:StatusText())
  elseif command == "keep" then
    if self.stopPending then self:KeepRecording(self.stopToken)
    else sayAlways("no stop countdown is running.") end
  elseif command == "start" or command == "on" then
    local instanceType, placeName, key = self:CurrentPlace()
    self:ForgetAnswers(key)
    self.state.stopAsked = nil
    self.dismissedKey = nil
    -- It may have gone off a moment ago.
    self.state.stopSeen = nil
    if self:IsLogging() and (not self.known or self.unsure or self.outside) and self:CallGame() == nil then
      self:RetryLater(function() self:Slash("start") end)
      if self.retry then self.retry.wish = true end
      return
    end
    if self:IsLogging() then
      self.retry = nil   -- a stop that was waiting
      sayAlways("already recording.")
      self:Notify()
      return
    end
    local started = self:Start(instanceType ~= "none" and placeName or nil, { by = "player" })
    if started == false then sayAlways("could not turn the combat log on.") end
    self:Notify()
  elseif command == "stop" or command == "off" then
    if (not self.known or (self.unsure or self.outside) and not self:IsLogging()) and self:CallGame() == nil then
      local kind, _, here = self:CurrentPlace()
      if self.entered then self:TrackVisit(kind, here) end   -- a new visit forgets older answers, not this one
      self:Remember("manualOff", here, true)
      self.state.stopAsked = here
      self.retry = nil
      self.reclaimPending = nil
      if self.entered then self:FirstAnswer() end   -- asks again as soon as it can
      sayAlways("the game doesn't answer yet. Recording stops, or stays off, as soon as it does.")
      return self:Notify()
    end
    if not self:IsLogging() then
      if self.reclaimPending or self.retry then   -- about to turn it on: don't
        local _, _, here = self:CurrentPlace()
        self:Remember("manualOff", here, true)
        self.reclaimPending, self.retry = nil, nil
        self.state.startedByUs, self.state.run = false, nil
        self:Notify()
      end
      sayAlways("not recording.")
      return
    end
    self:StopByHand()
  elseif command == "mode" and self.CHOICES.mode[rest] then
    self.db.mode = rest
    sayAlways("automatic recording is now " .. rest .. ".")
    self:Evaluate()
  else
    sayAlways("unknown command. Type /wowcoach help for the list.")
  end
end

-- asked: the place where they said it, if that was a while ago.
function WCL:StopByHand(asked)
  local instanceType, placeName, key = self:CurrentPlace()
  key = asked or key
  local function stop()
    self.stopRefused = nil
    local stopped = self:Stop("stopped recording", stop)
    self.state.stopAsked = stopped == nil and key or nil   -- a reload doesn't forget it
    if not stopped then return end
    self:Remember("manualOff", key, true)
    if self:Wants(instanceType) and select(3, self:CurrentPlace()) == key then
      local here = instanceType ~= "none" and placeName or "here"
      sayAlways("it stays off in " .. here .. " until you type /wowcoach start.")
    end
    self:Notify()
  end
  stop()
end

-- One click, at the minimap or in the game's addon menu beside it: the raid
-- plan or your own job. A right-click opens the options.
function WCL:Click(button)
  if button ~= "RightButton" and ns.PlanUI then ns.PlanUI:Click() else self:OpenOptions() end
end

function WCL:ClickTip(frame)
  if not GameTooltip then return end
  GameTooltip:SetOwner(frame, "ANCHOR_LEFT")
  GameTooltip:AddLine("WowCoach")
  if ns.PlanUI then GameTooltip:AddLine("Click: " .. ns.PlanUI:ClickText(), 1, 1, 1, true) end
  GameTooltip:AddLine("Right-click: options", 0.7, 0.7, 0.7, true)
  GameTooltip:Show()
end

-- Menu entry in the game's addon compartment (no library needed).
WowCoach_OnCompartmentClick = safe(function(_, button) WCL:Click(button) end)
WowCoach_OnCompartmentEnter = safe(function(_, frame) WCL:ClickTip(frame) end)
WowCoach_OnCompartmentLeave = safe(function() if GameTooltip then GameTooltip:Hide() end end)

-- Key binding (Bindings.xml): start or stop recording.
BINDING_HEADER_WOWCOACH = "WowCoach"
BINDING_NAME_WOWCOACH_TOGGLE = "Start or stop recording"
BINDING_NAME_WOWCOACH_PLAN = "Open the raid plan or your job"
WowCoach_Plan = safe(function()
  if ns.PlanUI then ns.PlanUI:Key() else WCL:OpenOptions() end
end)
WowCoach_Toggle = safe(function()
  if WCL.db then WCL:Slash(WCL:IsLogging() and "stop" or "start") end
end)

-- Events ------------------------------------------------------------------------

local events = CreateFrame("Frame")
WCL.eventFrame = events

-- Use the player's broker display when a host provides LibDataBroker.
function WCL:CreateBroker()
  if not LibStub then return end
  local lib = LibStub("LibDataBroker-1.1", true)
  if not lib then return end
  local broker = lib:NewDataObject("WowCoach", {
    type = "data source", icon = self.LOGO, label = "WowCoach",
    OnClick = function(_, button)
      if button == "RightButton" then self:OpenOptions()
      else self:Slash(self:IsLogging() and "stop" or "start") end
    end,
    OnTooltipShow = function(tip) tip:AddLine(self:StatusText()) end,
  })
  if broker then
    local function refresh()
      broker.text = self:IsLogging() and (self.stopPending and "Stopping" or "REC") or "Off"
    end
    self:OnChange(refresh)
    refresh()
  end
end

-- Offer common Retail filters before the first visit. Ask the running
-- client for labels and kinds, and discover other difficulties on entry.
function WCL:SeedDifficulties()
  if not WOW_PROJECT_MAINLINE or WOW_PROJECT_ID ~= WOW_PROJECT_MAINLINE or not GetDifficultyInfo then return end
  for _, id in ipairs({ 1, 2, 23, 8, 17, 14, 15, 16 }) do
    local ok, label, kind = pcall(GetDifficultyInfo, id)
    if ok and label and (kind == "party" or kind == "raid") then
      self.db.visited[kind .. ":difficulty:" .. id] = "All " .. self.CONTEXT_SETTING[kind] .. " / " .. label
    end
  end
end

-- Raid plans are made for Forever only so far. On Retail nothing of them runs,
-- and a click on the minimap button starts or stops recording.
local function dropPlans()
  local build = tonumber((select(4, GetBuildInfo()))) or 0
  if not ns.PlanUI or (build >= 16000 and build < 17000) then return end
  BINDING_NAME_WOWCOACH_PLAN = "Open the settings"
  ns.PlanUI.eventFrame:UnregisterAllEvents()
  ns.PlanUI = nil
end

function WCL:OnLoaded()
  pcall(dropPlans)
  WowCoachDB = copyDefaults(WowCoachDB)
  self.db = WowCoachDB
  self:SeedDifficulties()
  WowCoachCharDB = validState(WowCoachCharDB)
  self.state = WowCoachCharDB
  self.askedAt = now()
  local logging = self:CallGame()
  if logging == nil then self.logging = self.state.startedByUs end   -- no answer yet: trust the last session
  if logging == false then
    self:Disown()   -- a new session: the game starts with logging off
  end
  self:OnChange(function() self:UpdateIndicator() end)
  self:OnChange(function() self:UpdateMinimapDot() end)
  self:OnChange(function() if self.RefreshOptions then self:RefreshOptions() end end)
  local ok, err = pcall(self.CreateIndicator, self)
  if not ok then sayAlways("could not create the recording badge: " .. tostring(err)) end
  ok, err = pcall(self.CreateMinimapDot, self)
  if not ok then sayAlways("could not create the minimap dot: " .. tostring(err)) end
  if ns.BuildOptions then
    ok, err = pcall(ns.BuildOptions, self)
    if not ok then sayAlways("could not build the options page: " .. tostring(err)) end
  end
  if not self.supported then
    sayAlways("this game version doesn't let addons turn on the combat log. Type /combatlog yourself.")
  elseif C_Timer and C_Timer.NewTicker then
    C_Timer.NewTicker(60, safe(function() self:CheckLongLog() end))
  end
end

function WCL:OnEvent(event, arg1, ...)
  if event == "ADDON_LOADED" then
    if arg1 ~= self.addonName then return end
    events:UnregisterEvent("ADDON_LOADED")
    self:OnLoaded()
    return
  end
  if not self.db then return end
  if event == "PLAYER_LOGIN" then pcall(self.CreateBroker, self) return end
  if event == "READY_CHECK" then return self:ReadyCheck() end
  if event == "ENCOUNTER_END" then
    self:OnEncounterEnd((select(4, ...)))
    return
  end
  if event == "PLAYER_REGEN_DISABLED" then
    if ns.settingsWindow then ns.settingsWindow:Hide() end
    return
  end
  if event == "PLAYER_REGEN_ENABLED" then
    if self.openAfterCombat then
      self.openAfterCombat = false
      self:OpenOptions()
    end
    if self.advancedPending and self:IsLogging() then self:CheckRunningAdvanced() end
    return
  end
  if event == "PLAYER_DEAD" then self:OnPlayerDead() end
  if event == "PLAYER_ENTERING_WORLD" then
    -- A fresh login, not a reload: a log that already runs is somebody else's.
    self.entered = true
    if arg1 == true and not self.startedHere then
      self:Disown()
      if not self.known then self.logging = false end
    end
    if not self.db.welcomed and not self.welcomeScheduled and C_Timer and C_Timer.After and StaticPopup_Show then
      self.welcomeScheduled = true
      C_Timer.After(4, safe(function()
        if self:UsesGamepadUI() then
          self.db.welcomed = true
          sayAlways("WowCoach is ready. By default, logging starts in dungeons and raids and stops two minutes after you leave. The minimap light turns red while recording. Type /wowcoach help for more.")
        elseif StaticPopup_Show("WOWCOACH_WELCOME") then self.db.welcomed = true end
        self.welcomeScheduled = false
      end))
    end
    -- Instance info can lag a moment behind the loading screen: look again.
    if C_Timer and C_Timer.After then C_Timer.After(2, safe(function() self:Evaluate() end)) end
  end
  self:Evaluate()
end

events:SetScript("OnEvent", safe(function(_, event, ...) WCL:OnEvent(event, ...) end))
for _, event in ipairs({
  "ADDON_LOADED",
  "PLAYER_ENTERING_WORLD",
  "ZONE_CHANGED_NEW_AREA",
  "PLAYER_DIFFICULTY_CHANGED",
  "CHALLENGE_MODE_START",
  "CHALLENGE_MODE_RESET",
  "PLAYER_ALIVE",
  "PLAYER_UNGHOST",
  "PLAYER_DEAD",
  "PLAYER_REGEN_DISABLED",
  "PLAYER_REGEN_ENABLED",
  "ENCOUNTER_END",
  "READY_CHECK",
  "PLAYER_LOGIN",
  "UPDATE_INSTANCE_INFO",
}) do
  pcall(events.RegisterEvent, events, event)
end

if WCL.supported and hooksecurefunc then
  pcall(hooksecurefunc, "LoggingCombat", safe(function(on)
    if on ~= nil then WCL:OnLoggingCombatCalled(on) end
  end))
end

if StaticPopupDialogs then
  StaticPopupDialogs["WOWCOACH_KEEP"] = {
    text = "Keep recording until you stop manually? Otherwise the countdown will stop the log.",
    button1 = "Keep recording",
    button2 = "Use timer",
    OnAccept = safe(function(_, data) if data then WCL:KeepRecording(data.token) end end),
    timeout = 0, hideOnEscape = true, preferredIndex = 3,
  }
  StaticPopupDialogs["WOWCOACH_ASK"] = {
    text = "Record a combat log in %s?",
    button1 = YES or "Yes",
    button2 = NO or "No",
    OnAccept = safe(function(_, data) WCL:AnswerAsk(data, true) end),
    OnCancel = safe(function(_, data, reason)
      if reason == "clicked" then WCL:AnswerAsk(data, false) end
    end),
    OnHide = safe(function(self, data) WCL:AskHidden(data or (self and self.data)) end),
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    noCancelOnEscape = true,   -- Escape means "not now", not "no"
    preferredIndex = 3,
  }

  StaticPopupDialogs["WOWCOACH_WELCOME"] = {
    text = "WowCoach is ready.\n\nIt turns your combat log on when you enter a dungeon or raid and off a couple of minutes after you leave. It also turns on Advanced Combat Logging, so the log has health and positions.\n\nType /wowcoach any time to change when it records.",
    button1 = "Sounds good",
    button3 = "Options",
    OnAlt = safe(function() WCL:OpenOptions() end),
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
  }
end

SLASH_WOWCOACH1 = "/wowcoach"
SLASH_WOWCOACH2 = "/wowcoachlog"
if SlashCmdList then
  SlashCmdList["WOWCOACH"] = safe(function(input)
    if WCL.db then WCL:Slash(input) end
  end)
end
