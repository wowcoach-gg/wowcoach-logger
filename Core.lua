-- WowCoach Logger: turns the combat log on where the player wants it and off
-- again when they leave. It never reads the log. This file sends nothing anywhere;
-- PlanWindow.lua sends a raid plan to your group when the leader presses a button.
-- It calls LoggingCombat, may change the advancedCombatLogging setting, and
-- listens to encounter and death events for the end-of-run recap.

local ADDON_NAME, ns = ...
ns = ns or {}

local WCL = {}
ns.WCL = WCL
_G.WowCoachLogger = WCL

WCL.addonName = ADDON_NAME or "WowCoachLogger"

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
  longLogReminder = true, -- say so when a log runs an hour outside the chosen places
  indicator = true,
  indicatorLocked = false,
  minimap = true,         -- the button at the minimap
  minimapAngle = 200,     -- where on its edge: 0 is right, 90 is up
  welcomed = false,
  hintsShown = 0,         -- the upload hint shows on the first few runs only
}

WCL.CHOICES = {
  mode = { auto = true, ask = true, off = true },
  stopWhen = { leave = true, never = true },
  advanced = { enable = true, warn = true, ignore = true },
}

WCL.STOP_DELAYS = { 0, 60, 120, 300 }
WCL.UPLOAD_HINTS = 3
WCL.REMEMBER_SECONDS = 2 * 60 * 60   -- a "no" or a /combatlog off lasts this long
WCL.MIN_RECAP_SECONDS = 60
WCL.LONG_LOG_SECONDS = 60 * 60
WCL.FRESH_VISIT_SECONDS = 10 * 60    -- this long alive outside starts a fresh visit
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
    and (r.leftAt == nil or isNumber(r.leftAt))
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
  if not (isNumber(db.hintsShown) and db.hintsShown >= 0) then db.hintsShown = 0 end
  if not validPoint(db.indicatorPoint) then db.indicatorPoint = nil end
  if not (isNumber(db.minimapAngle) and db.minimapAngle >= 0 and db.minimapAngle <= 360) then db.minimapAngle = WCL.DEFAULTS.minimapAngle end
  db.state = nil   -- per-visit state lives per character now (WowCoachLoggerCharDB)
  return db
end
WCL.CopyDefaults = copyDefaults

-- Per-character state: who started the log, remembered answers, the current run.
local function validState(saved)
  local state = type(saved) == "table" and saved or {}
  if type(state.startedByUs) ~= "boolean" then state.startedByUs = false end
  if not validMemory(state.declined) then state.declined = nil end
  if not validMemory(state.manualOff) then state.manualOff = nil end
  if not validRun(state.run) then state.run = nil end
  if not isNumber(state.outsideAliveAt) then state.outsideAliveAt = nil end
  if not isNumber(state.externalStart) then state.externalStart = nil end
  return state
end
WCL.ValidState = validState

-- Runtime state -----------------------------------------------------------

WCL.supported = type(LoggingCombat) == "function"
WCL.selfCall = false        -- true while this addon itself calls LoggingCombat
WCL.stopToken = 0           -- bumps to cancel a pending stop
WCL.stopPending = false
WCL.askingKey = nil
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

function WCL:Notify()
  for _, listener in ipairs(self.listeners) do pcall(listener) end
end

function WCL:OnChange(listener)
  table.insert(self.listeners, listener)
end

function WCL:IsLogging()
  if not self.supported then return false end
  return LoggingCombat() and true or false
end

function WCL:SetLogging(on)
  if not self.supported then return false end
  self.selfCall = true
  local ok = pcall(LoggingCombat, on and true or false)
  self.selfCall = false
  self.lastLogging = self:IsLogging()
  return ok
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

function WCL:Wants(instanceType)
  local db = self.db
  if not db or db.mode == "off" then return false end
  local setting = self.CONTEXT_SETTING[instanceType]
  return setting ~= nil and db[setting] == true
end

function WCL:IsDead()
  return UnitIsDeadOrGhost and UnitIsDeadOrGhost("player") and true or false
end

-- "No" answers and /combatlog off are remembered for a place, through corpse
-- runs and reloads, until the player enters a different instance or two hours pass.
function WCL:Remember(slot, key)
  self.state[slot] = { key = key, at = clock() }
end

-- Still holds for this place? Seeing the player inside renews it, so a long
-- raid night never runs it out while they're still there.
function WCL:Remembers(slot, key)
  local m = self.state[slot]
  if m == nil or m.key ~= key or clock() - m.at >= self.REMEMBER_SECONDS then return false end
  m.at = clock()
  return true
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
    self.dismissedKey = nil
    return
  end
  local fresh = state.outsideAliveAt and clock() - state.outsideAliveAt >= self.FRESH_VISIT_SECONDS
  state.outsideAliveAt = nil
  for _, slot in ipairs({ "declined", "manualOff" }) do
    local m = state[slot]
    if m and (m.key ~= key or fresh) then state[slot] = nil end
  end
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
      self:SetLogging(false)
      self:SetLogging(true)
      say("turned on Advanced Combat Logging and restarted the log so it has health and positions.")
      return
    end
  end
  self.advancedPending = false
  self:WarnAdvanced()   -- the player's own log: only remind them
end

-- Run recap ------------------------------------------------------------------

local function plural(count, one, many)
  return count .. " " .. (count == 1 and one or many)
end

function WCL:BeginRun()
  local instanceType, placeName, key = self:CurrentPlace()
  if instanceType == "none" then
    self.state.run = nil
    return
  end
  self.state.run = { key = key, place = placeName, started = now(), kills = 0, wipes = 0, deaths = 0 }
end

-- One line: "The Deadmines, 31 min, 4 boss kills, you died once". Nil for short runs.
function WCL:RecapText()
  local run = self.state.run
  if not run then return nil end
  local seconds = (run.leftAt or now()) - run.started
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
  if self.db.hintsShown < self.UPLOAD_HINTS then
    self.db.hintsShown = self.db.hintsShown + 1
    line = line .. ". Upload the log from your Logs folder at forever.wowcoach.gg, or let the WowCoach app do it."
  else
    line = line .. "."
  end
  sayAlways(line)
end

function WCL:OnEncounterEnd(success)
  local run = self.state.run
  if not run or not self:IsLogging() then return end
  if success == 1 or success == true then
    run.kills = run.kills + 1
  else
    run.wipes = run.wipes + 1
  end
end

function WCL:OnPlayerDead()
  local run = self.state.run
  if run and self:IsLogging() then run.deaths = run.deaths + 1 end
end

-- Starting and stopping ----------------------------------------------------

function WCL:CancelStop()
  self.stopToken = self.stopToken + 1
  self.stopPending = false
  local run = self.db and self.state.run
  if run then run.leftAt = nil end
end

function WCL:Start(placeName)
  self:CancelStop()
  self:HideAsk()
  if self:IsLogging() then return end
  self:PrepareAdvanced()
  if not self:SetLogging(true) or not self:IsLogging() then
    self:Notify()
    return
  end
  self.state.startedByUs = true
  self:BeginRun()
  if placeName and placeName ~= "" then
    say("recording a combat log for " .. placeName .. ".")
  else
    say("recording a combat log.")
  end
  self:Notify()
end

function WCL:Stop(lead)
  local run = self.state.run
  local leftAt = run and run.leftAt
  self:CancelStop()
  if run then run.leftAt = leftAt end   -- the recap counts time inside only
  if self:IsLogging() then
    self:SetLogging(false)
    self:FinishRun(lead)
  end
  self.state.startedByUs = false
  self.state.run = nil
  self:Notify()
end

function WCL:ScheduleStop()
  if self.stopPending then return end
  local run = self.state.run
  if run and not run.leftAt then run.leftAt = now() end
  self.stopToken = self.stopToken + 1
  local token = self.stopToken
  local delay = self.db.stopDelay or 0
  if delay <= 0 or not (C_Timer and C_Timer.After) then
    self:FireStop()
    return
  end
  self.stopPending = true
  C_Timer.After(delay, function()
    if token == self.stopToken then self:FireStop() end
  end)
  self:Notify()
end

function WCL:FireStop()
  self.stopPending = false
  local instanceType, _, key = self:CurrentPlace()
  if self:Wants(instanceType) then return self:Evaluate() end
  if self.db.keepWhileDead and self:IsDead() then return self:Notify() end
  if not (self.state.startedByUs and self:IsLogging()) then return self:Notify() end
  local run = self.state.run
  local stillHere = run and run.key == key
  self:Stop(stillHere and "stopped recording" or "you left, so recording stopped")
end

-- Called when the stop delay changes, so a pending stop uses the new value.
function WCL:SetStopDelay(seconds)
  self.db.stopDelay = seconds
  if self.stopPending then
    local run = self.state.run
    local leftAt = run and run.leftAt
    self:CancelStop()
    if run then run.leftAt = leftAt end
    self:ScheduleStop()
  end
  self:Notify()
end

-- The prompt for "ask me each time".
function WCL:ShowAsk(placeName, key)
  if self.askingKey == key then return end
  if not StaticPopup_Show then return end
  local shown = StaticPopup_Show("WOWCOACH_LOGGER_ASK", placeName or "this instance", nil, { key = key, name = placeName })
  if not shown then return end   -- no free popup slot: try again on the next event
  self.askingKey = key
  self:Notify()
end

function WCL:HideAsk()
  local asking = self.askingKey
  self.askingKey = nil
  if asking and StaticPopup_Hide then StaticPopup_Hide("WOWCOACH_LOGGER_ASK") end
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
    self:Start(data.name)
  else
    self:Remember("declined", data.key)
    say("not recording here. Type /wowcoach start if you change your mind.")
    self:Notify()
  end
end

-- Tells the player once per visit why a chosen place isn't being recorded.
function WCL:NoticeBlocked(slot, placeName)
  local m = self.state[slot]
  if not m or m.noticed then return end
  m.noticed = true
  local why = slot == "manualOff" and "you stopped it here earlier" or "you said no earlier"
  sayAlways("not recording " .. (placeName and ("in " .. placeName .. " ") or "") .. "because " .. why .. ". Type /wowcoach start to record.")
end

-- The one place that decides what to do. Safe to call at any time.
function WCL:Evaluate()
  if not self.db or not self.supported then return end
  local instanceType, placeName, key = self:CurrentPlace()
  self:TrackVisit(instanceType, key)
  if self.askingKey and self.askingKey ~= key then self:HideAsk() end

  local logging = self:IsLogging()
  if not logging and self.state.startedByUs then
    -- Our log went off without us: /combatlog or another addon, and the hook
    -- didn't see it. Treat it as the player's choice.
    local run = self.state.run
    self:Remember("manualOff", run and run.key or key)
    self.state.manualOff.noticed = true
    say("logging was turned off by you or another addon. Type /wowcoach start to record here again.")
  end
  self.lastLogging = logging
  if not logging then
    self.state.startedByUs = false
    self.state.run = nil
    self.state.externalStart = nil
  end

  if self:Wants(instanceType) then
    local run = self.state.run
    local leftAt = run and run.leftAt
    self:CancelStop()
    if run and run.key ~= key then run.leftAt = leftAt end   -- recap counts time inside only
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
    elseif self.dismissedKey ~= key then
      local name = instanceType ~= "none" and placeName or nil
      if self.db.mode == "ask" then
        self:ShowAsk(name, key)
      else
        self:Start(name)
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

-- Notice /combatlog and other addons turning logging on or off, so the
-- player's own choice always wins.
function WCL:OnLoggingCombatCalled()
  if self.selfCall or not self.db then return end
  local on = self:IsLogging()
  if on == self.lastLogging then return end   -- a call that changed nothing
  self.lastLogging = on
  local _, _, key = self:CurrentPlace()
  local wasOurs = self.state.startedByUs
  self:CancelStop()
  if on then
    self.state.startedByUs = false   -- theirs: never stop it for them
    self.state.manualOff = nil
    self.state.run = nil
    self.state.externalStart = now()
    self:HideAsk()
  else
    self.state.startedByUs = false
    self.state.externalStart = nil
    self:Remember("manualOff", key)     -- do not turn it back on here
    self.state.manualOff.noticed = true
    if wasOurs then
      self.state.run = nil
      say("logging was turned off by you or another addon. Type /wowcoach start to record here again.")
    end
  end
  self:Notify()
end

-- A log left running outside the chosen places (one the player started, or
-- "keep going until I stop it") grows without limit. Say so once per log.
-- The hour counts from when the log was last seen in a chosen place.
function WCL:CheckLongLog()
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
  local instanceType, placeName = self:CurrentPlace()
  if self:IsLogging() then
    local whose = self.state.startedByUs and "" or " (you turned it on)"
    if self.stopPending then
      return "Recording" .. whose .. ". Stops soon because you left."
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
  return "Not recording. Nothing to record here."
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
  local frame = CreateFrame("Frame", "WowCoachLoggerIndicator", UIParent)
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
    GameTooltip:AddLine("WowCoach Logger")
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

function WCL:UpdateIndicatorText()
  local frame = self.indicator
  if not frame or not frame.shownState then return end
  if frame.shownState == "rec" then
    local run = self.state.run
    local started = (run and run.started) or self.state.externalStart
    local label = self.stopPending and "WowCoach: stopping soon" or "WowCoach: recording"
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

-- Options and slash command ----------------------------------------------------

function WCL:OpenOptions()
  if inCombat() then
    sayAlways("options open after combat.")
    self.openAfterCombat = true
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
  return "Records " .. MODE_TEXT[db.mode] .. " in " .. where .. ", " .. stop .. ". Advanced Combat Logging is " .. advanced .. "."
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
    sayAlways("/wowcoach opens the options. /wowcoach status shows what it's doing. /wowcoach start and /wowcoach stop record or stop right now. /wowcoach mode auto, ask or off changes when it records. /wowcoach plan opens the raid plan and /wowcoach myjob shows your job. You can also bind a key to start and stop under Key Bindings > AddOns.")
  elseif not self.supported then
    sayAlways(self:StatusText())
  elseif command == "start" or command == "on" then
    if self:IsLogging() then
      sayAlways("already recording.")
      return
    end
    local instanceType, placeName = self:CurrentPlace()
    self.state.declined, self.state.manualOff = nil, nil
    self:Start(instanceType ~= "none" and placeName or nil)
    -- Started by hand outside the places they chose: they decide when it stops.
    if not self:Wants(instanceType) then
      self.state.startedByUs = false
      self.state.run = nil
      if self:IsLogging() then self.state.externalStart = now() end
    end
    self.dismissedKey = nil
    if not self:IsLogging() then sayAlways("could not turn the combat log on.") end
    self:Notify()
  elseif command == "stop" or command == "off" then
    if not self:IsLogging() then
      sayAlways("not recording.")
      return
    end
    local instanceType, placeName, key = self:CurrentPlace()
    self:Stop("stopped recording")
    self.state.externalStart = nil
    self:Remember("manualOff", key)
    self.state.manualOff.noticed = true
    if self:Wants(instanceType) then
      local here = instanceType ~= "none" and placeName or "here"
      sayAlways("it stays off in " .. here .. " until you type /wowcoach start.")
    end
    self:Notify()
  elseif command == "mode" and self.CHOICES.mode[rest] then
    self.db.mode = rest
    sayAlways("automatic recording is now " .. rest .. ".")
    self:Evaluate()
  else
    sayAlways("unknown command. Type /wowcoach help for the list.")
  end
end

-- One click, at the minimap or in the game's addon menu beside it: the raid
-- plan or your own job. A right-click opens the options.
function WCL:Click(button)
  if button ~= "RightButton" and ns.PlanUI then ns.PlanUI:Click() else self:OpenOptions() end
end

function WCL:ClickTip(frame, more)
  if not GameTooltip then return end
  GameTooltip:SetOwner(frame, "ANCHOR_LEFT")
  GameTooltip:AddLine("WowCoach")
  if ns.PlanUI then GameTooltip:AddLine("Click: " .. ns.PlanUI:ClickText(), 1, 1, 1, true) end
  GameTooltip:AddLine("Right-click: options" .. (more and ". " .. more or ""), 0.7, 0.7, 0.7, true)
  GameTooltip:Show()
end

-- Menu entry in the game's addon compartment (no library needed).
WowCoachLogger_OnCompartmentClick = safe(function(_, button) WCL:Click(button) end)
WowCoachLogger_OnCompartmentEnter = safe(function(_, frame) WCL:ClickTip(frame) end)
WowCoachLogger_OnCompartmentLeave = safe(function() if GameTooltip then GameTooltip:Hide() end end)

-- Key binding (Bindings.xml): start or stop recording.
BINDING_HEADER_WOWCOACHLOGGER = "WowCoach Logger"
BINDING_NAME_WOWCOACHLOGGER_TOGGLE = "Start or stop recording"
WowCoachLogger_Toggle = safe(function()
  if WCL.db then WCL:Slash(WCL:IsLogging() and "stop" or "start") end
end)

-- Events ------------------------------------------------------------------------

local events = CreateFrame("Frame")
WCL.eventFrame = events

function WCL:OnLoaded()
  WowCoachLoggerDB = copyDefaults(WowCoachLoggerDB)
  self.db = WowCoachLoggerDB
  WowCoachLoggerCharDB = validState(WowCoachLoggerCharDB)
  self.state = WowCoachLoggerCharDB
  self.lastLogging = self:IsLogging()
  if not self.lastLogging then
    -- A new session: the game starts with logging off.
    self.state.startedByUs = false
    self.state.run = nil
    self.state.externalStart = nil
  end
  self:OnChange(function() self:UpdateIndicator() end)
  self:OnChange(function() if self.RefreshOptions then self:RefreshOptions() end end)
  local ok, err = pcall(self.CreateIndicator, self)
  if not ok then sayAlways("could not create the recording badge: " .. tostring(err)) end
  if ns.BuildMinimap then
    ok, err = pcall(ns.BuildMinimap, self)
    if not ok then sayAlways("could not create the minimap button: " .. tostring(err)) end
  end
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
  if event == "ENCOUNTER_END" then
    self:OnEncounterEnd((select(4, ...)))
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
    if not self.db.welcomed and not self.welcomeScheduled and C_Timer and C_Timer.After and StaticPopup_Show then
      self.welcomeScheduled = true
      C_Timer.After(4, safe(function()
        if StaticPopup_Show("WOWCOACH_LOGGER_WELCOME") then self.db.welcomed = true end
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
  "PLAYER_ALIVE",
  "PLAYER_UNGHOST",
  "PLAYER_DEAD",
  "PLAYER_REGEN_ENABLED",
  "ENCOUNTER_END",
  "UPDATE_INSTANCE_INFO",
}) do
  pcall(events.RegisterEvent, events, event)
end

if WCL.supported and hooksecurefunc then
  pcall(hooksecurefunc, "LoggingCombat", safe(function(on)
    if on ~= nil then WCL:OnLoggingCombatCalled() end
  end))
end

if StaticPopupDialogs then
  StaticPopupDialogs["WOWCOACH_LOGGER_ASK"] = {
    text = "Record a combat log in %s for WowCoach?",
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

  StaticPopupDialogs["WOWCOACH_LOGGER_WELCOME"] = {
    text = "WowCoach Logger is ready.\n\nIt turns your combat log on when you enter a dungeon or raid and off a couple of minutes after you leave. It also turns on Advanced Combat Logging, so the log has health and positions.\n\nType /wowcoach any time to change when it records.",
    button1 = "Sounds good",
    button3 = "Options",
    OnAlt = safe(function() WCL:OpenOptions() end),
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
  }
end

SLASH_WOWCOACHLOGGER1 = "/wowcoach"
SLASH_WOWCOACHLOGGER2 = "/wowcoachlog"
if SlashCmdList then
  SlashCmdList["WOWCOACHLOGGER"] = safe(function(input)
    if WCL.db then WCL:Slash(input) end
  end)
end
