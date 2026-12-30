-- Raid plans in the game: the leader's window, sending, and each raider's card.
-- No plan is sent unless the leader presses a button. After that their addon
-- repeats it by itself for whoever missed a piece or came later. During a fight only the
-- small map shows, for a raider who switched it on. PlanEditor.lua is how the
-- leader changes a plan.

local _, ns = ...
ns = ns or {}
local Plan = ns.Plan

local UI = { wants = {}, waiting = {}, names = {}, raid = {}, taken = {}, party = 0 }
ns.PlanUI = UI

local PREFIX = "WOWCOACHPLAN"
local ORANGE, WHITE, GREY = { 1, 0.5, 0 }, { 0.93, 0.94, 0.96 }, { 0.6, 0.63, 0.7 }
local ROLE_COLOR = { T = { 0.38, 0.65, 1 }, H = { 0.36, 0.85, 0.6 }, M = { 1, 0.45, 0.4 }, R = { 0.78, 0.6, 1 }, J = GREY }
local LINE = 0.3            -- seconds between two messages
local BURST, SLOW = 8, 1.1  -- the game takes about ten at once, then one a second
local QUIET = 6             -- seconds without a new piece before we ask for the missing ones
local AGAIN = 20            -- seconds between two repeats of a whole plan
local REPEATS = 20          -- repeats in five minutes, whoever asks for them
local HOLD = 3              -- seconds between two looks whether a fight or a lock is over
local LONGEST = 900         -- seconds a plan on its way waits for that
local TRIES = 6             -- times one piece is sent again when the game says "too fast"
local KEPT = 21600          -- seconds a sent plan can be sent again after a reload
local ROWS = 9              -- seats shown at once in the leader's window
local CARD = 640            -- the tallest a card gets
local PULL = 110            -- the tallest the words under the small map get
local PEN = { ORANGE, { 0.95, 0.27, 0.22 }, { 0.36, 0.85, 0.4 }, { 0.35, 0.65, 1 }, WHITE }  -- colours of drawings
local SIGN = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_"

local function say(text)
  if DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage("|cffff8000WowCoach:|r " .. text) end
end

-- One broken game call must never break the raid's fight: report it once.
local function safe(fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok and not UI.reported then
      UI.reported = true
      if geterrorhandler then geterrorhandler()(err) end
    end
  end
end

-- For words that come later: during a fight they wait until it is over.
local held = {}
local function sayLater(text)
  if UI.InFight() then held[#held + 1] = text else say(text) end
end

local function after(seconds, fn)
  if C_Timer and C_Timer.After then C_Timer.After(seconds, safe(fn)) else fn() end
end

-- A boss fight counts from its start to its end, also for somebody who is out
-- of combat in the middle of it.
local function inFight()
  return UI.encounter or (InCombatLockdown and InCombatLockdown()) and true or false
end

UI.InFight = inFight

local function encounterNow()
  local ask = C_InstanceEncounter and C_InstanceEncounter.IsEncounterInProgress or IsEncounterInProgress
  local ok, answer = pcall(ask or function() end)
  return ok and answer and true or false
end

-- One name for one person, the same in everybody's game: all names kept or sent
-- go through here.
-- Forever: a first and a last name, unique together, and the realm says nothing.
-- The game writes them in several ways: as two values, "First Last" and
-- "First-Last", also with a realm behind. All of them become "First Last".
-- Retail: "Name-Realm". The game leaves out the realm of people from your own,
-- so the same name means different people to different raiders.
local build = GetBuildInfo and tonumber((select(4, GetBuildInfo()))) or 0
local SURNAMES = build >= 16000 and build < 17000

local function fullName(name, second)
  if type(name) ~= "string" or name == "" then return nil end
  second = type(second) == "string" and second ~= "" and second or nil
  if SURNAMES then
    -- The game's own sign between the two names, if it isn't a space or a dash.
    local signs = type(Constants) == "table" and Constants.CharacterNameSeparatorConsts
    local sign = type(signs) == "table" and signs.CHARACTERNAME_SURNAME_SEPARATOR
    if type(sign) == "string" and sign ~= "" then
      local from, to = name:find(sign, 1, true)
      if from then name = name:sub(1, from - 1) .. "-" .. name:sub(to + 1) end
    end
    local first, last = name:match("^([^%s%-]+)[%s%-]?([^%s%-]*)")
    if not first then return nil end
    if last == "" and second then last = second:match("^[^%s%-]+") or "" end
    return last ~= "" and first .. " " .. last or first
  end
  local first, realm = name:match("^([^%-]+)%-(.+)$")
  first = first or name
  realm = realm or second or GetNormalizedRealmName and GetNormalizedRealmName() or GetRealmName and GetRealmName() or ""
  realm = realm:gsub("[%s%-]", "")
  return realm ~= "" and first .. "-" .. realm or first
end

local function me() return fullName(UnitName("player")) end

-- Some names are secret to addons at times. Then nothing can be compared.
local function secret(value) return issecretvalue and issecretvalue(value) or false end

local function db()
  if type(WowCoachPlanDB) ~= "table" then WowCoachPlanDB = {} end
  for _, key in ipairs({ "roles", "last", "plans" }) do
    if type(WowCoachPlanDB[key]) ~= "table" then WowCoachPlanDB[key] = {} end
  end
  return WowCoachPlanDB
end

-- Saved lists don't grow for ever: the ones used longest ago go.
local function tidy(list, most)
  local all = {}
  for key, value in pairs(list) do all[#all + 1] = { key = key, at = type(value) == "table" and tonumber(value.at) or 0 } end
  if #all <= most then return end
  table.sort(all, function(a, b) return a.at > b.at end)
  for i = most + 1, #all do list[all[i].key] = nil end
end

local function serverTime() return GetServerTime and GetServerTime() or time and time() or 0 end

local function mayLead()
  if IsInGroup and IsInGroup() then
    return UnitIsGroupLeader("player") or (IsInRaid() and UnitIsGroupAssistant and UnitIsGroupAssistant("player")) or false
  end
  return true
end

-- The raid ---------------------------------------------------------------------

-- Everybody in the group, with the role we think they have.
function UI:ReadRaid()
  local out, roles, same, hidden = {}, db().roles, {}, false
  local function add(name, class, gameRole, rank, online)
    if not name then return end
    local short = name:match("^[^%-]+")
    same[short] = (same[short] or 0) + 1
    local role, known = Plan.RoleOf(roles[name], gameRole, class)
    out[#out + 1] = { name = name, class = class, rank = rank or 0, role = role, guess = not known, game = gameRole or "NONE", offline = online == false or nil }
  end
  local function roleOf(unit) return UnitGroupRolesAssigned and UnitGroupRolesAssigned(unit) end
  -- Asked for each person the same way in a party and in a raid. listed: the
  -- name in the raid list, for somebody the game doesn't know yet.
  local function nameOf(unit, listed)
    if UnitIsUnit and UnitIsUnit(unit, "player") then return me() end
    local name, second = UnitName(unit)
    if secret(name) or secret(second) or secret(listed) then hidden = true return end
    if not name or name == "" or name == (UNKNOWNOBJECT or "Unknown") then return fullName(listed) end
    return fullName(name, second)
  end
  if IsInRaid and IsInRaid() then
    -- All forty places: the list can have gaps after somebody left.
    for i = 1, MAX_RAID_MEMBERS or 40 do
      local name, rank, _, _, _, class, _, online = GetRaidRosterInfo(i)
      if secret(name) then hidden = true
      elseif name then add(nameOf("raid" .. i, name), class, roleOf("raid" .. i), rank, online and true or false) end
    end
  else
    add(me(), select(2, UnitClass("player")), roleOf("player"), mayLead() and 2 or 0)
    for i = 1, 4 do
      local unit = "party" .. i
      if UnitExists and UnitExists(unit) then
        add(nameOf(unit), select(2, UnitClass(unit)), roleOf(unit), UnitIsGroupLeader(unit) and 2 or 0, UnitIsConnected and UnitIsConnected(unit))
      end
    end
  end
  if hidden and #self.raid > 0 then
    -- The last list is better than half a list. But who may send a plan is only
    -- what the game says now.
    local rank = {}
    for _, person in ipairs(out) do rank[person.name] = person.rank end
    for _, person in ipairs(self.raid) do person.rank = rank[person.name] or 0 end
    return self.raid
  end
  self.raid, self.same = out, same
  return out
end

-- The name as people read it: without the realm, unless two share the name.
function UI:Say(name)
  local short = name:match("^[^%-]+")
  return ((self.same or {})[short] or 0) > 1 and name or short
end

function UI:Person(name)
  for _, person in ipairs(self.raid) do
    if person.name == name then return person end
  end
  if not SURNAMES or type(name) ~= "string" then return end
  -- The game gave one of the two only a first name: fine if just one fits.
  local first, last = name:match("^(%S+)%s?(.*)$")
  local found
  for _, person in ipairs(self.raid) do
    local f, l = person.name:match("^(%S+)%s?(.*)$")
    if f == first and (l == "" or last == "") then
      if found then return end
      found = person
    end
  end
  return found
end

function UI:RankOf(name)
  local person = self:Person(name)
  return person and person.rank
end

-- Opening and changing ---------------------------------------------------------

-- The names of one plan for another of the same boss. An open job is called by
-- its row, so its person goes to the same job, wherever that is now.
function UI.Carry(from, to, names)
  local out, jobs = {}, {}
  local function classes(job)
    local list = {}
    for class in pairs(job.classes or {}) do list[#list + 1] = class end
    table.sort(list)
    return table.concat(list, "+")
  end
  local function what(plan, seat, rough)
    local all = {}
    for i, job in ipairs(Plan.JobsOf(plan, seat)) do
      all[i] = table.concat({ job.moment.title, job.moment.when, job.label, job.hint, job.roles or "",
        classes(job), job.spot and job.spot.label .. (rough and "" or ":" .. job.spot.x .. ":" .. job.spot.y) or "", job.at and job.at.x .. ":" .. job.at.y or "" }, "\n")
    end
    return table.concat(all, "\n\n")
  end
  for seat, name in pairs(names or {}) do if not Plan.IsOpen(seat) then out[seat] = name end end
  -- The same job in the same place first. Then the same job of a group that was
  -- moved, if there is only one like it.
  local old, new = {}, {}
  for _, seat in ipairs(Plan.Seats(from)) do if Plan.IsOpen(seat) then old[#old + 1] = seat end end
  for _, seat in ipairs(Plan.Seats(to)) do if Plan.IsOpen(seat) then new[#new + 1] = seat end end
  -- Jobs with a person first: an empty one takes nobody's place.
  local first = 1
  for i = 1, #old do
    if names and names[old[i]] then table.insert(old, first, table.remove(old, i)); first = first + 1 end
  end
  for _, rough in ipairs({ false, true }) do
    local many
    jobs, many = {}, {}
    for _, seat in ipairs(new) do
      local key = what(to, seat, rough)
      jobs[key] = jobs[key] or {}
      table.insert(jobs[key], seat)
    end
    for _, seat in ipairs(old) do local key = what(from, seat, rough); many[key] = (many[key] or 0) + 1 end
    local left = {}
    for _, seat in ipairs(old) do
      local key = what(from, seat, rough)
      local free = jobs[key]
      if free and free[1] and (not rough or many[key] == 1 and #free == 1) then
        local at = table.remove(free, 1)
        out[at] = names and names[seat]
        for i, other in ipairs(new) do if other == at then table.remove(new, i) break end end
      else left[#left + 1] = seat end
    end
    old = left
  end
  return out
end

function UI:Open(text)
  local plan, problem = Plan.Read(text)
  if not plan then return nil, problem end
  -- base: the text as it was pasted. The same text again opens the leader's own
  -- version of it; a new one replaces it, and Undo brings the old one back.
  local saved, base, before = db().plans[tostring(plan.encounter)], plan.text, nil
  if type(saved) == "table" and type(saved.text) == "string" then
    if saved.text == plan.text then base = type(saved.base) == "string" and saved.base or base
    elseif saved.base == plan.text then
      local own = Plan.Read(saved.text)
      if own then plan = own end
    else before = saved.text end
  end
  self.history = {}
  self:ReadRaid()
  local own = before and Plan.Read(before)
  if own then
    local key = tostring(plan.encounter)
    local last = db().last[key]
    self.history[1] = { text = before, names = self.plan and self.plan.text == before and self.names or nil, last = last, base = type(saved.base) == "string" and saved.base or before, other = true }
    db().last[key] = UI.Carry(own, plan, last)
    self:Unkeep(plan)
  end
  self.names = Plan.Fill(plan, self.raid, nil, db().last[tostring(plan.encounter)])
  self:Keep(plan, base)
  return plan
end

-- The plan on the leader's screen, saved for next week.
function UI:Keep(plan, base)
  self.plan = plan
  db().text = plan.text
  db().plans[tostring(plan.encounter)] = { text = plan.text, base = base, boss = plan.boss, at = serverTime() }
  tidy(db().plans, 60)
  for key in pairs(db().last) do if not db().plans[key] then db().last[key] = nil end end
end

-- The names a running send will keep for next week, if it is this boss's plan.
function UI:OnTheWay(plan)
  local out = self.out
  return out and out.plan.encounter == plan.encounter and out.keep or nil
end

function UI:Unkeep(plan)
  if self:OnTheWay(plan) then self.out.keep = nil end
end

function UI:Remember()
  local saved, names = db(), {}
  for seat, name in pairs(self.names) do names[seat] = name end
  saved.last[tostring(self.plan.encounter)] = names
  self:Unkeep(self.plan)   -- a later choice
end

-- What everybody was sent, as one text: a later change shows as a difference.
local function stamp(plan, names)
  local out = { plan.text }
  for _, seat in ipairs(Plan.Seats(plan)) do out[#out + 1] = seat .. "=" .. (names[seat] or "") end
  return table.concat(out, "\n")
end

-- True when the raid has an older version than the one on the leader's screen.
function UI:Behind()
  local mine = self.mine
  return mine and mine.have and self.plan and mine.stamp ~= stamp(self.plan, self.names) or false
end

-- Somebody joined or left: fill the gap, move nobody else, and say who takes
-- what. Nothing goes to the raid until the leader sends it.
function UI:RaidChanged()
  self:ReadRaid()
  -- Who left has no card any more, even if they come back.
  for _, sent in ipairs({ self.mine or {}, self.out }) do
    for name in pairs(sent.have or {}) do
      if name ~= me() and not self:Person(name) then sent.have[name], sent.said[name] = nil, nil end
    end
  end
  if self.plan and self.leading and not inFight() then
    local before = self.names
    self.names = Plan.Fill(self.plan, self.raid, before, db().last[tostring(self.plan.encounter)])
    self:Refresh()
    local changes = Plan.Changes(self.plan, before, self.names, function(name) return self:Say(name) end)
    if #changes == 0 and self.counted and self.main and self.main:IsShown() and not self:Behind() then self:ShowHave()
    elseif #changes > 0 then self:Status(table.concat(changes, " ", 1, math.min(3, #changes)) .. (#changes > 3 and " And " .. (#changes - 3) .. " more." or "")) end
  end
end

function UI:Pick(seat, name)
  local before, person = self.names, self:Person(name)
  if not person then return self:Status(self:Say(name) .. " is not in the group any more.") end
  local names, cannot = Plan.Put(self.plan, self.raid, self.names, seat, name)
  if cannot then return self:Status(self:Say(name) .. " can't do this with their class: " .. cannot.label .. ". Nothing changed.") end
  self.names = names
  db().roles[name] = { role = person.role, game = person.game, at = serverTime() }
  tidy(db().roles, 400)
  person.guess = false
  self:Remember()
  self:Picked(seat, name)
  self:Refresh()
  local changes = Plan.Changes(self.plan, before, self.names, function(n) return self:Say(n) end)
  if #changes > 0 then self:Status(table.concat(changes, " ", 1, math.min(3, #changes))) end
end

-- Sending ------------------------------------------------------------------------
-- self.mine is the plan that counts: the one on the raid's cards. If it is one
-- we sent, it also holds who has it and who pressed "Got it". self.out is ours
-- on its way. It counts only once its last piece is out, so a plan that breaks
-- off changes nothing for anybody.

local function channel() return IsInRaid and IsInRaid() and "RAID" or "PARTY" end

local function locked()
  return C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() or false
end

local function cannotSend()
  if not (IsInGroup and IsInGroup()) then return "You're not in a group yet." end
  if not mayLead() then return "Only the raid leader or an assistant can send the plan." end
  if inFight() then return "Send it between pulls." end
  if IsTrialAccount and IsTrialAccount() or IsVeteranTrialAccount and IsVeteranTrialAccount() then
    return "The game doesn't let trial accounts send addon messages. Somebody with game time has to send the plan."
  end
  if locked() then
    return "The game doesn't let addons send anything right now. Try again after the fight."
  end
end

-- One at a time with a pause, and none once a fight starts. send returns
-- "again" when the game said "too fast", and false when it refused.
-- done is told "all", "fight", "refused", or "changed" once valid says no.
-- hold: told once when a fight, or the game's own lock ("wait"), stops the lines
-- on their way. Then they go on after it. Without hold they end there.
-- repair: a repeat for somebody who missed pieces. A new plan or chat goes first.
function UI:Queue(lines, send, done, valid, hold, repair)
  local job = { repair = repair }
  self.sending, self.held, self.job = true, false, job
  local i, tries, waited = 1, 0, 0
  local function finish(how)
    self.sending, self.held = false, false
    done(how)
  end
  local step
  local function pause()
    if not hold or waited >= LONGEST then return finish("fight") end
    if not self.held then hold() end
    self.held, waited = true, waited + HOLD
    after(HOLD, step)
  end
  function step()
    if self.job ~= job then return end  -- a newer plan took its place
    if i > #lines then return finish("all") end
    if valid and not valid() then return finish("changed") end
    if inFight() then return pause() end
    local ok, answer = pcall(send, lines[i])
    if ok and answer == "wait" then return pause() end
    self.held = false
    if not ok or answer == false then return finish("refused") end
    if answer == "again" then
      tries = tries + 1
      if tries > TRIES then return finish("refused") end
      return after(SLOW, step)
    end
    i, tries = i + 1, 0
    after(i > BURST and SLOW or LINE, step)
  end
  step()
end

local function sendPart(part)
  if locked() then return "wait" end
  local result = C_ChatInfo.SendAddonMessage(PREFIX, part, channel())
  if result == false then return false end
  if type(result) == "number" and result ~= 0 then
    UI.refusal = result
    -- 3 and 8 are the game's two ways to say "too many messages", 9 is an error
    -- that passes, 11 its lock on addon messages, as in a boss fight.
    return (result == 3 or result == 8 or result == 9) and "again" or result == 11 and "wait" or false
  end
end

-- Something is on its way that a click must not interrupt.
function UI:Busy() return self.sending and not self.held and not (self.job and self.job.repair) end

-- Out of the group: nothing meant for it goes anywhere any more.
function UI:LeftGroup()
  self.party = self.party + 1
  if self.counted then
    self.counted, self.later = false, nil
    if self.main then self.main.status:SetText("") end
  end
  if self.sending then
    self.job, self.sending, self.held = nil, false, false
    if self.out then self:Status("You left the group, so the plan was not sent.") end
  end
  self.out, self.owed, self.cardWaiting = nil, nil, false
  self.waiting, self.wants, self.taken = {}, {}, {}
  db().sent = nil
  if self.mine then self.mine.over = true end
  -- What was on the screen for that group goes with it.
  self.readOwn, self.readWhole = nil, nil
  if self.card and self.card.planId then
    self.card.planId = false
    self.card:Hide()
  end
  if self.pull then self.pull:Hide() end
end

-- The plan we sent, for people who come later, also after our own reload.
function UI:KeepSent(out)
  db().sent = { by = me(), id = out.from.id, text = out.plan.text, names = out.names }
end

function UI:RestoreSent()
  local sent = db().sent
  if self.mine or type(sent) ~= "table" or sent.by ~= me() or type(sent.names) ~= "table" or not mayLead() then return end
  local plan = Plan.Read(sent.text)
  local now = serverTime()
  if not plan or not Plan.GoodId(sent.id, now) or now - tonumber(sent.id:match("(%d%d%d%d%d%d%d%d%d%d)%x%x%x%x%x%x%x%x$")) > KEPT then return end
  local names = {}
  for seat, name in pairs(sent.names) do
    if type(seat) == "string" and type(name) == "string" and #Plan.JobsOf(plan, seat) > 0 then names[seat] = name end
  end
  self:ReadRaid()
  -- restored: somebody may have sent a later one meanwhile, so we still ask.
  self.mine = { plan = plan, names = names, stamp = stamp(plan, names), from = { id = sent.id, rank = self:RankOf(me()), by = me() },
    have = { [me()] = true }, said = {}, back = {}, parts = Plan.Pack(plan, names, sent.id), restored = true }
end

function UI:Send()
  if self:Busy() then return end  -- a double click sends once
  self:ReadRaid()
  local problem = not self.plan and "Open a plan first." or cannotSend()
    or self.deaf and "The game doesn't let WowCoach send messages here. Use “Post in raid chat”."
  if problem then return self:Status(problem) end
  local empty, now = {}, stamp(self.plan, self.names)
  for _, seat in ipairs(Plan.Seats(self.plan)) do
    local person = self.names[seat] and self:Person(self.names[seat])
    if not person then empty[#empty + 1] = "Nobody has “" .. Plan.JobsOf(self.plan, seat)[1].label .. "”"
    elseif person.offline then empty[#empty + 1] = self:Say(person.name) .. " is offline" end
  end
  -- A second press says yes to exactly this list, once.
  local asked = now .. "\n" .. table.concat(empty, "\n")
  if #empty > 0 and self.sure ~= asked then
    self.sure = asked
    return self:Status(table.concat(empty, ", ", 1, math.min(4, #empty)) .. (#empty > 4 and " and more" or "") .. ". Press again to send it anyway.")
  end
  self.sure = nil
  self.count = (self.count or 0) + 1
  local id = Plan.NewId(self.count, GetServerTime and GetServerTime() or time(), me(), self.mine and self.mine.from.id)
  local plan, names = self.plan, {}
  for seat, name in pairs(self.names) do names[seat] = name end
  local out = { plan = plan, names = names, stamp = now, from = { id = id, rank = self:RankOf(me()), by = me() }, have = { [me()] = true }, said = {}, back = {} }
  local key = tostring(plan.encounter)
  -- For next week, once it has arrived. The editor moves these with their jobs.
  out.keep = {}
  for seat, name in pairs(names) do out.keep[seat] = name end
  local parts = Plan.Pack(plan, names, id)
  if #parts > Plan.MAX_PARTS then return self:Status("This plan is too long to send. Shorten some notes or take some drawings away.") end
  self.out = out
  self:Refresh()
  self:Status("Sending...")
  return self:Queue(parts, sendPart, function(how)
    self.out = nil
    if how == "all" then
      out.parts = parts
      -- Next week the same people again: those who were sent, not a later choice.
      out.done = true
      if out.keep then db().last[key] = out.keep end
    end
    local beaten = self.mine and not Plan.Replaces(out.from, self.mine.from)
    if how == "all" and not beaten then self.mine = out; self:KeepSent(out) end
    -- Somebody missed a piece while the rest was still waiting for a fight.
    if self.mine == out and next(out.missed or {}) then
      local list = {}
      for piece in pairs(out.missed) do list[#list + 1] = piece end
      self:Repeat(table.concat(list, "."))
    end
    self:Refresh()
    -- Somebody else's plan came in meanwhile and is the one that counts.
    if self.mine and self.mine.id and not self.mine.told then
      if inFight() then self.cardWaiting = true else self:ShowMine() end
    elseif self.mine and self.card and self.card:IsShown() and not inFight() then
      self:ShowOwn(self.mine.plan, self.mine.names, self.mine.id)
    end
    if beaten then return end  -- the window already says whose plan counts
    if how == "all" then
      after(5, function() self:Arrived(out) end)
      return self:ShowHave()
    end
    self:Status(how == "fight" and "The plan couldn't go out. Send it again." or how == "changed" and "Only the raid leader or an assistant can send the plan, so it stopped." or "The game refused part of the plan (answer " .. tostring(self.refusal) .. "). Send it again.")
  end, mayLead, function() self:Status(self:Held()) end)
end

-- "Sent" only means that the game took it. Our own pieces come back to us like
-- to everybody else: what didn't come back is sent again.
function UI:Arrived(out)
  if self.mine ~= out or out.over then return end
  if inFight() then return after(HOLD, function() self:Arrived(out) end) end
  local lost, came, others = {}, 0, false
  for i in ipairs(out.parts) do
    if out.back[i] then came = came + 1 else lost[#lost + 1] = i end
  end
  for name in pairs(out.have) do others = others or name ~= me() end
  if came > 0 and #lost > 0 then return self:Repeat(table.concat(lost, ".")) end
  if came == 0 and not others then
    self:Status("The game took the plan, but there is no sign that it arrived. If nobody sees it, use “Post in raid chat”.")
  end
end

-- Somebody misses pieces of the plan we sent, or all of it. Requests that come
-- together get one repeat, for everybody: who has the plan already ignores it.
function UI:Repeat(which)
  local mine = self.mine
  if not mine or not mine.parts or mine.over then return end
  mine.wanted = mine.wanted or {}
  -- One piece goes out again at most every ten seconds, whoever asks for it.
  mine.again = mine.again or {}
  for i in which:gmatch("%d+") do
    i = tonumber(i)
    if mine.parts[i] and GetTime() - (mine.again[i] or -AGAIN) >= AGAIN / 2 then mine.wanted[i] = true end
  end
  if which == "" and GetTime() - (mine.repeated or -AGAIN) >= AGAIN then
    mine.repeated = GetTime()
    for i in ipairs(mine.parts) do mine.wanted[i] = true end
  end
  if mine.repeating then return end
  mine.repeating = true
  local party = self.party
  local function go()
    if self.party ~= party then return end
    -- A plan on its way goes first, and nothing is sent in a fight.
    if self.sending or inFight() then return after(3, go) end
    mine.repeating = false
    local lines = {}
    if self.mine == mine and mayLead() then
      for i, part in ipairs(mine.parts) do
        if mine.wanted[i] then lines[#lines + 1], mine.again[i] = part, GetTime() end
      end
    end
    mine.wanted = {}
    if #lines == 0 then return end
    local many = mine.many
    if not many or GetTime() - many.at > 300 then many = { n = 0, at = GetTime() }; mine.many = many end
    many.n = many.n + 1
    if many.n > REPEATS then return end
    self:Queue(lines, sendPart, function() if not self:Behind() and self.main and self.main:IsShown() then self:ShowHave() end end, function() return self.mine == mine and mayLead() end, function() end, true)
  end
  after(2.5, go)
end

-- In a group without a plan, after joining it or a reload: is there one?
function UI:Ask(again)
  if self.asking or self.mine and not self.mine.restored or self.deaf or not (IsInGroup and IsInGroup()) then return end
  self.asking = true
  local party = self.party
  after(4 + math.random() * 4, function()
    self.asking = false
    if self.party ~= party then return self:Ask() end
    if self.mine and not self.mine.restored or not IsInGroup() then return end
    -- One is coming in: look again later, in case it breaks off.
    if Plan.Coming(self.waiting, GetTime()) then return after(Plan.WAIT, function() self:Ask(again) end) end
    local ok, result
    if not inFight() then ok, result = pcall(sendPart, "Q:" .. UI.token .. (again and "b" or "")) end
    if inFight() or ok and result == "wait" then return after(HOLD, function() self:Ask(again) end) end
    -- Once more, in case the question or the answer got lost. The sender repeats
    -- a whole plan only every AGAIN seconds.
    if not again then after(AGAIN, function() self:Ask(true) end) end
  end)
end

function UI:Post()
  if self.sending and (self.held or self:Busy()) then return end
  local problem = not self.plan and "Open a plan first." or cannotSend()
  if problem then return self:Status(problem) end
  -- Raid chat never contradicts the cards without a second press for exactly this.
  local mine, now = self.mine, stamp(self.plan, self.names)
  local asked = mine and mine.from.id .. "\n" .. now
  if mine and mine.plan.encounter == self.plan.encounter and stamp(mine.plan, mine.names) ~= now and self.surePost ~= asked then
    self.surePost = asked
    return self:Status("The raid's cards show another plan than this one. Send yours first, or press again to post it anyway.")
  end
  local lines = Plan.ChatLines(self.plan, self.names, function(name) return self:Say(name) end)
  if #lines > Plan.MAX_LINES then return self:Status("This would be " .. #lines .. " lines in chat. Shorten the notes, or send it with “Show everyone their job”.") end
  self.surePost = nil
  -- Next week the same people again: exactly those that were posted.
  local key, posted = tostring(self.plan.encounter), {}
  for seat, name in pairs(self.names) do posted[seat] = name end
  local before = db().last[key]
  local chat = C_ChatInfo and C_ChatInfo.SendChatMessage or SendChatMessage
  return self:Queue(lines, function(line)
    if locked() then return "wait" end
    if chat(line, channel()) == false then return false end
  end, function(how)
    if how == "all" and db().last[key] == before then db().last[key] = posted end
    self:Status(how == "all" and "Posted in " .. channel():lower() .. " chat." or how == "fight" and "A fight started, so the rest was not posted."
      or how == "changed" and "Posting stopped, because the plan, the group or your rank changed. Raid chat may name old jobs."
      or "The game refused the rest of the lines.")
  end, function()
    -- Another plan on the cards, somebody left, another name or boss: no old jobs in chat.
    return self.mine == mine and mayLead() and stamp(self.plan, self.names) == now
  end)
end

-- How many people have the version that was sent last, and which of the people
-- with a job are missing. After a change nothing old is counted.
function UI:ShowHave()
  if self.sending then return end
  if self:Behind() then return self:Status("You changed the plan. The raid still has the old one until you send it.") end
  local mine, have, read, missing = self.mine, 0, 0, {}
  if not mine or not mine.have or mine.over then return end
  for _, person in ipairs(self.raid) do
    if mine.have[person.name] then have = have + 1 end
    if mine.said[person.name] then read = read + 1 end
  end
  for _, seat in ipairs(Plan.Seats(self.plan)) do
    local name = self.names[seat]
    if name and not mine.have[name] then missing[#missing + 1] = self:Say(name) end
  end
  local text = string.format("%d of %d have the plan, %d pressed Got it.", have, #self.raid, read)
  if #missing > 0 then
    text = text .. " No answer yet from " .. table.concat(missing, ", ", 1, math.min(4, #missing)) .. (#missing > 4 and " and " .. (#missing - 4) .. " more" or "") .. "."
  end
  self:Status(text)
  self.counted = true   -- these words follow everybody who comes and goes
end

-- Tells the leader "it is on my screen" (G) or "I pressed Got it" (R). During a
-- fight it waits, and when the game says "too fast" it tries again.
local function answer(kind, id, tries, party)
  party = party or UI.party
  if not id or UI.deaf or party ~= UI.party then return end
  if inFight() then
    if UI.owed ~= "R:" .. id then UI.owed = kind .. ":" .. id end
    return
  end
  local ok, result = pcall(sendPart, kind .. ":" .. id)
  if ok and result == "wait" and (tries or 0) < LONGEST / HOLD then
    return after(HOLD + math.random() * 2, function() answer(kind, id, (tries or 0) + 1, party) end)
  end
  if ok and result == "again" and (tries or 0) < TRIES then
    after(SLOW, function() answer(kind, id, (tries or 0) + 1, party) end)
  end
end

-- Part of a plan came. If the rest doesn't, ask for it, and ask again if the
-- question got lost too. Not all at the same moment: many may miss one piece.
-- One timer for each plan, and a fight only puts it off.
function UI:Want(sender, id)
  local key = sender .. id
  if self.wants[key] then return end
  self.wants[key] = true
  local party = self.party
  after(QUIET + math.random() * 2, function()
    if self.party ~= party then return end
    self.wants[key] = nil
    if self.mine and self.mine.from.id == id and self.mine.from.by == sender then return end
    local w = self.waiting[sender] and self.waiting[sender][id]
    if not w or (w.asked or 0) >= 3 or (w.tried or 0) >= 10 then return end
    -- Gone, or not allowed to send any more: nobody would answer.
    if (self:RankOf(sender) or 0) < 1 then self:ReadRaid() end
    if (self:RankOf(sender) or 0) < 1 then return end
    -- The game's own lock can last: the timer ends, and we ask for the whole plan.
    if (w.waited or 0) >= LONGEST then self.waiting[sender][id] = nil return self:Ask() end
    local missing = not inFight() and Plan.Missing(self.waiting, sender, id, GetTime(), QUIET)
    if missing and missing ~= "" then
      local ok, result = pcall(sendPart, "N:" .. id .. ":" .. missing)
      if ok and result == "wait" then w.waited = (w.waited or 0) + QUIET else w.tried = (w.tried or 0) + 1 end
      if ok and result == nil then Plan.Asked(self.waiting, sender, id, GetTime()) end
    end
    self:Want(sender, id)
  end)
end

function UI:OnMessage(prefix, message, where, sender)
  -- Only the group's own channel: no whispers, no guild, no public channel.
  if prefix == PREFIX and self.probe and message == self.probe.text then return self.probe.back(sender) end
  if prefix ~= PREFIX or (where ~= "RAID" and where ~= "PARTY") or type(message) ~= "string" then return end
  if secret(sender) then return end
  sender = fullName(sender)
  if not sender then return end
  if not self:Person(sender) then self:ReadRaid() end
  sender = (self:Person(sender) or { name = sender }).name
  local kind, got = message:match("^([GR]):(%w+)$")
  if kind then
    -- Our own answer came back, so it went out.
    if sender == me() and self.mine and self.mine.id == got then self.mine.heard = true end
    -- An answer counts for the plan it names, also while a newer one goes out.
    for _, sent in ipairs({ self.out or self.mine, self.out and self.mine }) do
      if sent.have and sent.from.id == got and self:RankOf(sender) then
        sent.have[sender] = true
        if kind == "R" then sent.said[sender] = true end
        -- Only in the window: forty answers never fill anybody's chat.
        if self.main and self.main:IsShown() and not inFight() and not self:Behind() then self:ShowHave() end
      end
    end
    return
  end
  if sender == me() then
    local own, piece = message:match("^P:(%w+):(%d+):")
    for _, sent in ipairs({ self.out or self.mine, self.out and self.mine }) do
      if own and sent.back and sent.from.id == own then sent.back[tonumber(piece)] = true end
    end
    return
  end
  local lost, pieces = message:match("^N:(%w+):([%d%.]+)$")
  if lost and self.out and self.out.from.id == lost and self:RankOf(sender) then
    self.out.missed = self.out.missed or {}
    for piece in pieces:gmatch("%d+") do
      piece = tonumber(piece)
      if piece >= 1 and piece <= Plan.MAX_PARTS then self.out.missed[piece] = true end
    end
    return
  end
  -- Whoever sent our plan reloaded and doesn't know any more who has it.
  -- One answer for each of their reloads.
  local asking = message:match("^Q:?(%w*)$")
  if asking and self.mine and self.mine.told and self.mine.from.by == sender and self.mine.toldAgain ~= asking then
    local mine, party = self.mine, self.party
    mine.toldAgain = asking
    after(math.random() * 5, function() if self.mine == mine then answer(mine.read and "R" or "G", mine.id, nil, party) end end)
  end
  if lost or asking then
    if self:RankOf(sender) and self.mine and (not lost or self.mine.from.id == lost) then
      -- Whoever asks has no card right now.
      if self.mine.have then
        self.mine.have[sender], self.mine.said[sender] = nil, nil
        if self.counted and self.main and self.main:IsShown() then self:ShowHave() end
      end
      -- A real addon asks three times at most; a few more are for reloads.
      local asks = self.mine.asks or {}
      self.mine.asks = asks
      local one = asks[sender]
      if not one or GetTime() - one.at > 300 then one = { n = 0, at = GetTime() }; asks[sender] = one end
      one.n = one.n + 1
      if one.n <= 6 then self:Repeat(pieces or "") end
    end
    return
  end
  -- Only the leader or an assistant can put a plan on somebody's screen.
  -- Read the raid again before saying no: they may have been promoted just now.
  if (self:RankOf(sender) or 0) < 1 then self:ReadRaid() end
  if (self:RankOf(sender) or 0) < 1 then return end
  local now = GetTime()
  local part = message:match("^P:(%w+):")
  if part and not Plan.GoodId(part, GetServerTime and GetServerTime() or time()) then return end
  -- A repeat of the plan we have is for somebody else. If our answer never went
  -- out, this is the moment to say it again.
  if part and self.mine and self.mine.from.id == part and self.mine.from.by == sender then
    local mine = self.mine
    if mine.told and not mine.heard and now - (mine.toldAt or 0) >= AGAIN / 2 then
      mine.toldAt = now
      local party = self.party
      after(math.random() * 4, function() if self.mine == mine then answer("G", mine.id, nil, party) end end)
    end
    return
  end
  local plan, names, id = Plan.Take(self.waiting, sender, message, now)
  if not plan then
    return part and self:Want(sender, part)
  end
  -- They may have lost the right to send since we last looked.
  self:ReadRaid()
  if (self:RankOf(sender) or 0) < 1 then return end
  -- The leader's game may write a name differently from ours.
  local seated = {}
  for seat, name in pairs(names) do
    name = (self:Person(name) or { name = name }).name
    if seated[name] then return end  -- one person on two seats: no such plan
    names[seat], seated[name] = name, true
  end
  local from = { id = id, rank = self:RankOf(sender), by = sender }
  -- Also the same plan a second time.
  if self.mine and not Plan.Replaces(from, self.mine.from) then return end
  local ours = self.mine and self.mine.have or self.out
  self.mine = { plan = plan, names = names, id = id, from = from }
  db().sent = nil   -- ours doesn't count any more, also after a reload
  -- Ours is later and on its way: this card opens only if ours breaks off.
  if self.out and Plan.Replaces(self.out.from, from) then return end
  if ours then
    self:Refresh()
    self:Status(self:Say(sender) .. " sent a plan too, and that one counts now. Your window still shows yours.")
  end
  if inFight() then self.cardWaiting = true return end
  -- The new plan always counts and an open card always follows. But nobody can
  -- keep opening windows: from the seventh in a minute a closed card waits.
  local taken = self.taken[sender]
  if not taken or now - taken.at > 60 then taken = { at = now, count = 0 }; self.taken[sender] = taken end
  if self.card and self.card:IsShown() then return self:ShowMine() end
  taken.count = taken.count + 1
  if taken.count <= 6 then return self:ShowMine() end
  if self.cardWaiting then return end
  self.cardWaiting = true
  after(61 - (now - taken.at), function() self:ShowWaiting() end)
end

-- After a change the card opens again only for people whose own part is new.
-- The same plan sent again is the leader's reminder, so it opens for all.
function UI:ShowMine()
  local mine = self.mine
  local whole = stamp(mine.plan, mine.names)
  -- The seat too: the same words can mean another place.
  local lines, seat, spot = self:CardLines(mine.plan, mine.names, me())
  local own = table.concat({ mine.plan.text, tostring(seat), spot and spot.label .. ":" .. spot.x .. ":" .. spot.y or "", table.concat(lines, "\n") }, "\n")
  self.arriving = not (self.card and self.card:IsShown() and not self.card.unasked)
  local quiet = own == self.readOwn and whole ~= self.readWhole and not (self.card and self.card:IsShown())
  local shown = quiet or self:ShowOwn(mine.plan, mine.names, mine.id)
  self.arriving = false
  if not shown then return end
  self.readOwn, self.readWhole = own, whole
  -- Only now does the leader hear that it arrived. Not all at the same moment:
  -- forty answers at once is a lot.
  if mine.id and not mine.told then
    mine.told, mine.toldAt = true, GetTime()
    local party = self.party
    after(math.random() * 2, function() if self.mine == mine then answer("G", mine.id, nil, party) end end)
  end
end

-- "My own card" in the leader's window. If the raid has another plan than the
-- window shows, or none yet, the card says so.
function UI:ShowDraft()
  local mine = self.mine
  if not self.plan then return end
  if mine and mine.over then mine = nil end
  if mine and stamp(mine.plan, mine.names) == stamp(self.plan, self.names) then return self:ShowOwn(mine.plan, mine.names, mine.id) end
  return self:ShowOwn(self.plan, self.names, nil, mine and "Not what the raid has" or "Not sent yet")
end

-- The card, or the same words in your own chat window if the game can't draw it.
-- True when one of the two worked. id: the plan somebody sent, for "Got it".
-- draft: what to say above a plan that doesn't count.
function UI:ShowOwn(plan, names, id, draft)
  local ok, err = pcall(self.ShowCard, self, plan, names, me(), id, nil, draft)
  if ok then return true end
  if self.card then pcall(self.card.Hide, self.card) end
  if not DEFAULT_CHAT_FRAME then return false end
  return (pcall(function()
    local lines = self:CardLines(plan, names, me())
    say(plan.boss .. (draft and ". " .. draft or ""))
    for _, line in ipairs(lines) do say(line) end
    if not self.reported and geterrorhandler then
      self.reported = true
      pcall(geterrorhandler(), err)
    end
  end))
end

-- Drawing -----------------------------------------------------------------------

local INK, PANEL, RAISED, EDGE = { 0.035, 0.037, 0.045 }, { 0.062, 0.066, 0.078 }, { 0.105, 0.11, 0.128 }, { 0.19, 0.195, 0.22 }
local DISC = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local SKULL = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_8"

local function box(parent, r, g, b, a)
  local t = parent:CreateTexture(nil, "BACKGROUND")
  t:SetAllPoints(parent)
  t:SetColorTexture(r, g, b, a or 1)
  return t
end

-- A hairline on some sides of a frame: "T", "B", "L", "R".
local function edges(f, sides, color)
  for side in (sides or "TBLR"):gmatch(".") do
    local t = f:CreateTexture(nil, "BORDER")
    t:SetColorTexture(color and color[1] or EDGE[1], color and color[2] or EDGE[2], color and color[3] or EDGE[3])
    if side == "T" or side == "B" then
      t:SetPoint(side == "T" and "TOPLEFT" or "BOTTOMLEFT")
      t:SetPoint(side == "T" and "TOPRIGHT" or "BOTTOMRIGHT")
      t:SetHeight(1)
    else
      t:SetPoint(side == "L" and "TOPLEFT" or "TOPRIGHT")
      t:SetPoint(side == "L" and "BOTTOMLEFT" or "BOTTOMRIGHT")
      t:SetWidth(1)
    end
  end
end

-- size and outline change the game's own font, so every language keeps its letters.
local function words(parent, font, color, size, outline)
  local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlight")
  fs:SetJustifyH("LEFT")
  if size then
    pcall(function()
      local file = fs:GetFont()
      fs:SetFont(file, size, outline and "OUTLINE" or "")
    end)
  end
  if color then fs:SetTextColor(color[1], color[2], color[3]) end
  return fs
end

-- From see-through to dark, so words on a picture stay readable.
local function shade(parent, orientation, from, to)
  local t = parent:CreateTexture(nil, "ARTWORK")
  t:SetColorTexture(1, 1, 1, 1)
  local ok = pcall(function()
    t:SetGradient(orientation, CreateColor(INK[1], INK[2], INK[3], from), CreateColor(INK[1], INK[2], INK[3], to))
  end)
  if not ok then t:SetColorTexture(INK[1], INK[2], INK[3], math.min(from, to) + 0.25) end
  return t
end

local function window(name, width, height)
  -- Parented after it's made, and closed by ourselves: the controller interface
  -- hooks the game's own way of doing both and can block us for it.
  local f = CreateFrame("Frame", name)
  f:SetParent(UIParent)
  f:SetSize(width, height)
  f:SetPoint("CENTER")
  f:SetFrameStrata("DIALOG")
  f:SetClampedToScreen(true)
  f:EnableMouse(true)
  f:SetMovable(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  box(f, INK[1], INK[2], INK[3])
  -- A small or strongly scaled screen gets a smaller window, never a cut one.
  pcall(function()
    local room = math.min(UIParent:GetWidth() / (width + 40), UIParent:GetHeight() / (height + 40))
    if room < 1 then f:SetScale(math.max(0.5, room)) end
  end)
  f:Hide()
  if name and UISpecialFrames then table.insert(UISpecialFrames, name) end
  return f
end

-- Everything that lies over the map and the lists: the frame of the window and
-- its close button.
local function finish(f)
  local rim = CreateFrame("Frame", nil, f)
  rim:SetAllPoints(f)
  rim:SetFrameLevel((f:GetFrameLevel() or 1) + 30)
  edges(rim)
  local close = CreateFrame("Button", nil, rim)
  close:SetSize(30, 30)
  close:SetPoint("TOPRIGHT", -6, -6)
  local x = words(close, "GameFontHighlight", GREY, 20)
  x:SetPoint("CENTER", 0, 1)
  x:SetText("×")
  close:SetScript("OnEnter", function() x:SetTextColor(WHITE[1], WHITE[2], WHITE[3]) end)
  close:SetScript("OnLeave", function() x:SetTextColor(GREY[1], GREY[2], GREY[3]) end)
  close:SetScript("OnClick", function() f:Hide() end)
  f.close = close
end

local function button(parent, text, width, main, onClick)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(width, main and 36 or 28)
  local back = main and box(b, ORANGE[1], ORANGE[2], ORANGE[3]) or box(b, RAISED[1], RAISED[2], RAISED[3])
  if not main then edges(b) end
  local label = words(b, "GameFontHighlight", main and { 0.09, 0.045, 0 } or WHITE, main and 14 or 12)
  if main then label:SetShadowOffset(0, 0) end
  label:SetPoint("CENTER")
  label:SetText(text)
  b:SetScript("OnEnter", function() back:SetAlpha(0.82) end)
  b:SetScript("OnLeave", function() back:SetAlpha(1) end)
  b.label = label
  b:SetScript("OnClick", safe(onClick))
  return b
end

-- Paints the game's own picture of a place on a frame. x1, y1: the plan's yards
-- at the frame's top left corner. True when there is one.
local function picture(f, tiles, encounter, x1, y1, width, height, scale, dim)
  local pieces, light
  if ns.PlanMaps then pieces, light = ns.PlanMaps.Pieces(encounter, x1, y1, x1 + width / scale, y1 + height / scale) end
  for i, piece in ipairs(pieces or {}) do
    local t = tiles[i]
    if not t then
      t = f:CreateTexture(nil, "BORDER")
      tiles[i] = t
    end
    local bright = light * (dim or 1)
    t:SetTexture(piece[1])
    t:SetTexCoord(piece[6], piece[7], piece[8], piece[9])
    t:SetVertexColor(bright, bright, bright)
    t:SetSize(piece[4] * scale, piece[5] * scale)
    t:ClearAllPoints()
    t:SetPoint("TOPLEFT", f, "TOPLEFT", (piece[2] - x1) * scale, -(piece[3] - y1) * scale)
    t:Show()
  end
  for i = #(pieces or {}) + 1, #tiles do tiles[i]:Hide() end
  return pieces ~= nil
end

-- The fight from above: the game's own picture of the place, the boss, where
-- each group stands and how many they are, and "you" in orange. Without a
-- picture it shows the outline of the room.
-- moment: shows where the groups stand then, with a line from where they were.
-- moves: where "you" go during the fight, as numbers.
-- Markers closer than this many pixels would hide each other's numbers.
local CLOSE = 17

-- top, bottom: the room words over the map take from it. near: show only where
-- people stand, not the whole room.
local function map(parent, width, height, top, bottom, near)
  local m = CreateFrame("Frame", nil, parent)
  m:SetSize(width, height)
  box(m, PANEL[1], PANEL[2], PANEL[3])
  m.dots, m.lines, m.paths, m.tiles = {}, {}, {}, {}
  m.strokes, m.discs, m.signs, m.notes = {}, {}, {}, {}
  m.hold, m.draft, m.x1, m.y1, m.scale, m.pins, m.pad = false, false, false, false, false, false, false
  -- Lines and markers have a frame of their own: always over the picture.
  local over = CreateFrame("Frame", nil, m)
  over:SetAllPoints(m)
  m.over = over
  pcall(function() m:SetClipsChildren(true) end)   -- nothing is drawn beside the map
  top, bottom = top or 14, bottom or 14

  local function pin(i)
    local d = m.dots[i]
    if d then return d end
    d = { dark = over:CreateTexture(nil, "ARTWORK", nil, 0), dot = over:CreateTexture(nil, "ARTWORK", nil, 1), core = over:CreateTexture(nil, "ARTWORK", nil, 2) }
    d.dark:SetVertexColor(0, 0, 0)
    d.dark:SetPoint("CENTER", d.dot, "CENTER")
    d.core:SetPoint("CENTER", d.dot, "CENTER")
    d.text = words(over, "GameFontHighlight", WHITE, 13, true)
    d.count = words(over, "GameFontHighlight", WHITE, 13, true)
    d.count:SetPoint("CENTER", d.dot, "CENTER", 0, 0)
    m.dots[i] = d
    return d
  end

  -- What the leader drew, at places on the frame. Lines have a dark one below,
  -- so they stay visible on snow.
  local used
  local function stroke(ax, ay, bx, by, color, thick)
    for dark = 1, 2 do
      used.strokes = used.strokes + 1
      local line = m.strokes[used.strokes]
      if not line then
        line = over:CreateLine(nil, "BORDER", nil, 2 + dark)
        m.strokes[used.strokes] = line
      end
      line:SetThickness(dark == 1 and thick + 3 or thick)
      if dark == 1 then line:SetColorTexture(0, 0, 0, 0.5) else line:SetColorTexture(color[1], color[2], color[3]) end
      line:SetStartPoint("TOPLEFT", over, ax, ay)
      line:SetEndPoint("TOPLEFT", over, bx, by)
      line:Show()
    end
  end

  local function take(list, make)
    used[list] = used[list] + 1
    local t = m[list][used[list]]
    if not t then
      t = make()
      m[list][used[list]] = t
    end
    t:ClearAllPoints()
    t:Show()
    return t
  end

  local function draw(mark, at, scale)
    local color, p = PEN[mark.color] or WHITE, {}
    if mark.kind == "C" then
      local x, y = at({ x = mark.at[1], y = mark.at[2] })
      local r = mark.at[3] * scale
      local disc = take("discs", function() return over:CreateTexture(nil, "BORDER", nil, 0) end)
      disc:SetTexture(DISC)
      disc:SetVertexColor(color[1], color[2], color[3])
      disc:SetAlpha(0.26)
      disc:SetSize(r * 2, r * 2)
      disc:SetPoint("CENTER", over, "TOPLEFT", x, y)
      local px, py = x + r, y
      for i = 1, 28 do
        local a = i / 28 * 2 * math.pi
        local nx, ny = x + math.cos(a) * r, y + math.sin(a) * r
        stroke(px, py, nx, ny, color, 2)
        px, py = nx, ny
      end
    elseif mark.kind == "M" then
      local sign = take("signs", function() return over:CreateTexture(nil, "ARTWORK", nil, 0) end)
      sign:SetTexture(SIGN .. mark.color)
      sign:SetSize(near and 20 or 26, near and 20 or 26)
      sign:SetPoint("CENTER", over, "TOPLEFT", at({ x = mark.at[1], y = mark.at[2] }))
    elseif mark.kind == "T" then
      local note = take("notes", function() return words(over, "GameFontHighlight", WHITE, near and 13 or 15, true) end)
      note:SetText(mark.text)
      note:SetTextColor(color[1], color[2], color[3])
      note:SetPoint("CENTER", over, "TOPLEFT", at({ x = mark.at[1], y = mark.at[2] }))
      local ok, long = pcall(note.GetStringWidth, note)
      mark.wide = ok and tonumber(long) or 0
    else
      for i = 1, #mark.at, 2 do p[#p + 1] = { at({ x = mark.at[i], y = mark.at[i + 1] }) } end
      for i = 2, #p do stroke(p[i - 1][1], p[i - 1][2], p[i][1], p[i][2], color, 3) end
      local a, b = p[#p - 1], p[#p]
      local long = mark.kind == "A" and math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2) or 0
      if long > 0 then
        local ux, uy = (b[1] - a[1]) / long, (b[2] - a[2]) / long
        for side = -1, 1, 2 do stroke(b[1], b[2], b[1] - ux * 13 - uy * 8 * side, b[2] - uy * 13 + ux * 8 * side, color, 3) end
      end
    end
  end

  -- Where the mouse is: in yards on the map, then in pixels from its corner.
  function m:Cursor()
    local px, py
    if self.pad then px, py = self.pad[1], self.pad[2]  -- a controller
    else
      local size, cx, cy = self:GetEffectiveScale(), GetCursorPosition()
      px, py = cx / size - self:GetLeft(), self:GetTop() - cy / size
    end
    px, py = math.max(4, math.min(width - 4, px)), math.max(4, math.min(height - 4, py))
    return self.x1 + px / self.scale, self.y1 + py / self.scale, px, py
  end

  -- The group, or the person with a place of their own, under the mouse. In a
  -- marker for several groups it is the last one, so a stack comes apart again.
  function m:Under(px, py)
    local best, least
    for _, p in ipairs(self.pins or {}) do
      local x, y = self.at(p)
      local far = math.sqrt((x - px) ^ 2 + (-y - py) ^ 2)
      if (p.rows or p.job) and far < 20 and (not least or far < least) then best, least = p, far end
    end
    return best and (best.rows and best.rows[#best.rows]), best and best.job
  end

  -- The drawing under the mouse: its place in plan.marks.
  function m:Mark(plan, row, px, py)
    local best, least = nil, 14
    for i, mark in ipairs(plan.marks) do
      if mark.moment == row then
        local p = {}
        for k = 1, #mark.at - 1, 2 do
          local x, y = self.at({ x = mark.at[k], y = mark.at[k + 1] })
          p[#p + 1] = { x, -y }
        end
        for k, b in ipairs(p) do
          local a = p[k - 1] or b
          local dx, dy = b[1] - a[1], b[2] - a[2]
          local t = dx * dx + dy * dy
          t = t > 0 and math.max(0, math.min(1, ((px - a[1]) * dx + (py - a[2]) * dy) / t)) or 0
          local far = math.sqrt((a[1] + t * dx - px) ^ 2 + (a[2] + t * dy - py) ^ 2)
          -- Anywhere on the edge of a circle counts too.
          if mark.kind == "C" then far = math.min(far, math.abs(far - mark.at[3] * self.scale)) end
          -- Words are taken anywhere on them.
          if mark.kind == "T" and math.abs(p[1][1] - px) <= (mark.wide or 0) / 2 + 4 and math.abs(p[1][2] - py) <= 12 then far = 0 end
          if far <= least then best, least = i, far end
        end
      end
    end
    return best
  end

  -- own: on a raider's card, the rows of their own jobs.
  function m:Draw(plan, mine, moment, moves, own)
    local all, paths, groups, placed = {}, {}, {}, nil
    -- A place of your own at this moment: then you are there, not with your group.
    for _, job in ipairs(own and moment and plan.jobs or {}) do
      if own[job.row] and job.at and job.moment == moment then placed = placed or job end
    end
    for _, s in ipairs(plan.spots) do
      local p, people, first = Plan.Stand(s, moment), 0, nil
      for _, role in ipairs(Plan.ROLES) do
        if plan.home[role] == s then
          people = people + (plan.counts[role] or 0)
          first = first and "" or role
        end
      end
      local moved = p ~= s and (p.x - s.x) ^ 2 + (p.y - s.y) ^ 2 >= 1
      if moved then
        paths[#paths + 1] = { s, p }
        all[#all + 1] = { x = s.x, y = s.y, ghost = true, label = "" }
      end
      local here = s == mine and not placed
      local group = { rows = { s.row }, label = here and "You" or s.label, x = p.x, y = p.y, here = here, moved = moved, color = ROLE_COLOR[first or ""], count = people > 0 and people or nil }
      groups[#groups + 1], all[#all + 1] = group, group
    end
    table.sort(all, function(a, b) return (a.here and 2 or a.ghost and 0 or 1) < (b.here and 2 or b.ghost and 0 or 1) end)
    for _, e in ipairs(#plan.enemies > 0 and plan.enemies or { { label = "Boss", x = 0, y = 0 } }) do
      all[#all + 1] = { label = e.label, x = e.x, y = e.y, boss = true, friend = e.friend }
    end
    for _, job in ipairs(plan.jobs) do
      if moment and job.at and job.moment == moment then
        all[#all + 1] = { label = job == placed and "You" or job.label, x = job.at.x, y = job.at.y, here = job == placed, own = job ~= placed, other = own ~= nil, job = job.row }
      end
    end
    local seen = {}
    for _, to in ipairs(moves or {}) do
      if not seen[to.number] then
        seen[to.number] = true
        all[#all + 1] = { label = "", count = tostring(to.number), x = to.x, y = to.y, number = true }
      end
      if to.from then paths[#paths + 1] = { to.from, to } end
    end
    -- The leader's map shows the same part of the room at every moment and never
    -- jumps. A raider's small one shows only what this moment needs.
    local row = moment and moment.row or 0
    local least = near and 14 or 12
    local minX, maxX, minY, maxY = -least, least, -least, least
    local function fit(p)
      minX, maxX = math.min(minX, p.x), math.max(maxX, p.x)
      minY, maxY = math.min(minY, p.y), math.max(maxY, p.y)
    end
    for _, list in ipairs({ plan.spots, plan.enemies, all, not near and plan.floor or nil }) do
      for _, p in ipairs(list) do fit(p) end
    end
    for _, step in ipairs(near and {} or plan.moments) do
      for _, p in pairs(step.moves) do fit(p) end
    end
    for _, job in ipairs(near and {} or plan.jobs) do if job.at then fit(job.at) end end
    for _, mark in ipairs(plan.marks) do
      if not near or mark.moment == row then
        local r = mark.kind == "C" and mark.at[3] or 0
        for i = 1, #mark.at - 1, 2 do
          fit({ x = mark.at[i] - r, y = mark.at[i + 1] - r })
          fit({ x = mark.at[i] + r, y = mark.at[i + 1] + r })
        end
      end
    end
    local scale = math.min((width - 40) / (maxX - minX), (height - top - bottom) / (maxY - minY))
    local x1 = (minX + maxX) / 2 - width / scale / 2
    local y1 = (minY + maxY) / 2 - (top + (height - top - bottom) / 2) / scale
    -- While the leader changes the plan the map stays exactly where it is.
    if self.hold then
      if self.hold == true then self.hold = { self.x1 or x1, self.y1 or y1, self.scale or scale } end
      x1, y1, scale = self.hold[1], self.hold[2], self.hold[3]
    end
    self.x1, self.y1, self.scale = x1, y1, scale
    local function at(p) return (p.x - x1) * scale, -(p.y - y1) * scale end
    local function apart(a, b)
      local ax, ay = at(a)
      local bx, by = at(b)
      return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
    end

    self.at, self.pins = at, all

    -- Groups so close that their numbers would cover each other are one marker
    -- in the middle of them, with everybody in it.
    local i = 1
    while i <= #groups do
      local a, joined = groups[i], false
      for k = i + 1, #groups do
        local b = groups[k]
        if apart(a, b) < CLOSE then
          local n, m = a.size or 1, b.size or 1
          a.size = n + m
          -- Your own place stays exactly where it is.
          if b.here and not a.here then a.x, a.y = b.x, b.y
          elseif not a.here then a.x, a.y = (a.x * n + b.x * m) / (n + m), (a.y * n + b.y * m) / (n + m) end
          a.label = b.here and b.label .. ", " .. a.label or a.label .. ", " .. b.label
          a.here, a.moved = a.here or b.here, a.moved or b.moved
          local people = (a.count or 0) + (b.count or 0)
          a.count = people > 0 and people or nil
          if a.color ~= b.color then a.color = nil end
          for _, row in ipairs(b.rows) do a.rows[#a.rows + 1] = row end
          table.remove(groups, k)
          for at, other in ipairs(all) do if other == b then table.remove(all, at) break end end
          joined = true
          break
        end
      end
      -- The marker went to the middle: look at every group again.
      i = joined and 1 or i + 1
    end
    -- "Go to 1 on the map": then every number is a place, no group shows how
    -- many it is. Where two numbers would cover each other, a dot marks the real
    -- place, and its number stands beside it with a line.
    local numbers = {}
    for i = #all, 1, -1 do if all[i].number then table.insert(numbers, 1, table.remove(all, i)) end end
    for i = 1, #numbers do
      local s = numbers[i]
      for k, other in ipairs(numbers) do s.close = s.close or k ~= i and apart(s, other) < 26 or nil end
      if s.close then all[#all + 1] = { label = "", x = s.x, y = s.y, point = true } end
    end
    local function free(px, py)
      for _, other in ipairs(all) do
        if other.number or other.point or other.here then
          local ox, oy = at(other)
          ox, oy = ox + (other.dx or 0), oy + (other.dy or 0)
          if (ox - px) ^ 2 + (oy - py) ^ 2 < (other.point and 15 or 23) ^ 2 then return false end
        end
      end
      return true
    end
    for _, s in ipairs(numbers) do if not s.close then all[#all + 1] = s end end
    for _, s in ipairs(numbers) do
      if s.close then
        local x, y = at(s)
        -- Away from its neighbours, and with a line that runs over none of them.
        local cx, cy, n = 0, 0, 0
        for _, other in ipairs(numbers) do
          if other ~= s and apart(s, other) < 26 then
            local ox, oy = at(other)
            cx, cy, n = cx + ox, cy + oy, n + 1
          end
        end
        local out = math.atan2(y - cy / math.max(n, 1), x - cx / math.max(n, 1))
        local function clear(tx, ty)
          for _, other in ipairs(numbers) do
            if other ~= s then
              local ox, oy = at(other)
              local long = (tx - x) ^ 2 + (ty - y) ^ 2
              local t = math.max(0, math.min(1, ((ox - x) * (tx - x) + (oy - y) * (ty - y)) / long))
              if t > 0 and (x + t * (tx - x) - ox) ^ 2 + (y + t * (ty - y) - oy) ^ 2 < 25 then return false end
            end
          end
          return true
        end
        for try = 0, 95 do
          local step = try % 12
          local angle = out + math.ceil(step / 2) * (step % 2 == 1 and 1 or -1) * math.pi / 6
          local far = 24 + 12 * (math.floor(try / 12) % 4)
          local dx, dy = math.cos(angle) * far, math.sin(angle) * far
          if not s.dx and (try > 47 or clear(x + dx, y + dy)) and x + dx > 12 and x + dx < width - 12 and y + dy < -top - 12 and y + dy > -height + (near and 36 or 12) and free(x + dx, y + dy) then s.dx, s.dy = dx, dy end
        end
        all[#all + 1] = s
      end
    end
    if #numbers > 0 then for _, group in ipairs(groups) do group.count = nil end end

    self.pictured = picture(self, self.tiles, plan.encounter, x1, y1, width, height, scale)

    local floor = self.pictured and {} or plan.floor
    if over.CreateLine then
      for i, a in ipairs(floor) do
        local line = self.lines[i]
        if not line then
          line = over:CreateLine(nil, "BORDER")
          line:SetThickness(2)
          line:SetColorTexture(0.33, 0.35, 0.41)
          self.lines[i] = line
        end
        local ax, ay = at(a)
        local bx, by = at(floor[i + 1] or floor[1])
        line:SetStartPoint("TOPLEFT", over, ax, ay)
        line:SetEndPoint("TOPLEFT", over, bx, by)
        line:Show()
      end
      -- A dark line under each orange one keeps it visible on snow.
      for i = 1, #paths * 2 do
        local line, path = self.paths[i], paths[math.ceil(i / 2)]
        if not line then
          line = over:CreateLine(nil, "BORDER", nil, i % 2 == 1 and 1 or 2)
          line:SetThickness(i % 2 == 1 and 6 or 3)
          if i % 2 == 1 then line:SetColorTexture(0, 0, 0, 0.55) else line:SetColorTexture(ORANGE[1], ORANGE[2], ORANGE[3]) end
          self.paths[i] = line
        end
        local ax, ay = at(path[1])
        local bx, by = at(path[2])
        line:SetStartPoint("TOPLEFT", over, ax, ay)
        line:SetEndPoint("TOPLEFT", over, bx, by)
        line:Show()
      end
    end
    for i = #floor + 1, #self.lines do self.lines[i]:Hide() end
    for i = #paths * 2 + 1, #self.paths do self.paths[i]:Hide() end

    used = { strokes = 0, discs = 0, signs = 0, notes = 0 }
    if over.CreateLine then
      for _, mark in ipairs(plan.marks) do if mark.moment == row then draw(mark, at, scale) end end
      if self.draft then draw(self.draft, at, scale) end
      for _, s in ipairs(all) do
        if s.dx then
          local x, y = at(s)
          stroke(x, y, x + s.dx, y + s.dy, ORANGE, 2)
        end
      end
    end
    for list, count in pairs(used) do
      for i = count + 1, #self[list] do self[list][i]:Hide() end
    end

    local names = {}
    for i, s in ipairs(all) do
      local d = pin(i)
      local size = s.point and 8 or s.boss and (near and 26 or 34) or s.ghost and 12 or s.own and 16 or near and 22 or 26
      local color = s.friend and { 0.3, 0.8, 0.45 } or (s.here or s.own and not s.other or s.number or s.point or s.moved) and ORANGE or s.color or { 0.72, 0.75, 0.8 }
      local skull = s.boss and not s.friend
      -- Where markers touch, a place to go to is on top, then your own group.
      local layer = (s.number or s.point) and 5 or s.here and 3 or 0
      d.dark:SetDrawLayer("ARTWORK", layer)
      d.dot:SetDrawLayer("ARTWORK", layer + 1)
      d.core:SetDrawLayer("ARTWORK", layer + 2)
      d.dot:SetTexture(skull and SKULL or DISC)
      d.dot:SetSize(size, size)
      if skull then d.dot:SetVertexColor(1, 1, 1) else d.dot:SetVertexColor(color[1], color[2], color[3]) end
      d.dot:SetAlpha(s.ghost and 0.6 or 1)
      d.dark:SetTexture(DISC)
      d.dark:SetSize(size + (skull and 8 or 4), size + (skull and 8 or 4))
      d.dark:SetAlpha(skull and 0.55 or 0.85)
      -- A ring in the group's colour with the number of people inside.
      d.core:SetTexture(DISC)
      d.core:SetSize(size - 6, size - 6)
      d.core:SetVertexColor(INK[1], INK[2], INK[3])
      d.core:SetShown(not skull and not s.ghost and not s.point and not s.own and not s.here)
      d.dot:ClearAllPoints()
      local x, y = at(s)
      x, y = x + (s.dx or 0), y + (s.dy or 0)
      d.dot:SetPoint("CENTER", over, "TOPLEFT", x, y)
      d.count:SetText(s.count and tostring(s.count) or "")
      -- A name goes where it covers no marker and no other name, away from the
      -- middle if it can.
      d.text:SetText(tostring(s.label))
      if s.label ~= "" then
        local ok, long = pcall(d.text.GetStringWidth, d.text)
        long = ok and tonumber(long) or #tostring(s.label) * 7
        local half, best, least = size / 2 + 5, nil, nil
        for order, side in ipairs(s.y < 0 and { "above", "below", "right", "left", "above >", "above <", "below >", "below <" } or { "below", "above", "right", "left", "below >", "below <", "above >", "above <" }) do
          -- ">": the name begins over the marker, "<": it ends there.
          local lx = side == "right" and x + half or side == "left" and x - half - long
            or side:find(">", 1, true) and x - size / 2 or side:find("<", 1, true) and x + size / 2 - long or x - long / 2
          local ly = side:find("above", 1, true) and y + half + 14 or side:find("below", 1, true) and y - half or y + 7
          local bad = order * 3
          local function covers(ax, ay, bx, by)
            local w, h = math.min(lx + long, bx) - math.max(lx, ax), math.min(ly, ay) - math.max(ly - 14, by)
            if w > 0 and h > 0 then bad = bad + 60 + w * h end
          end
          for _, p in ipairs(all) do
            if p ~= s then
              local px, py = at(p)
              px, py = px + (p.dx or 0), py + (p.dy or 0)
              local r = p.boss and (near and 15 or 19) or p.ghost and 7 or near and 13 or 15
              covers(px - r, py + r, px + r, py - r)
            end
          end
          for _, n in ipairs(names) do covers(n[1], n[2], n[3], n[4]) end
          if lx < 6 or lx + long > width - 6 or ly > -top + 16 or ly - 14 < -height + (near and 28 or 4) then bad = bad + 5000 end
          if not least or bad < least then best, least = { side, lx, ly, lx + long, ly - 14 }, bad end
        end
        -- The card says the boss's name above the map: rather none here than
        -- one across another.
        if near and s.boss and #plan.enemies < 2 and least >= 60 then d.text:SetText("")
        else names[#names + 1] = { best[2], best[3], best[4], best[5] } end
        d.text:ClearAllPoints()
        d.text:SetPoint("TOPLEFT", over, "TOPLEFT", best[2], best[3])
      end
      if s.here or s.own and not s.other or s.moved then d.text:SetTextColor(1, 0.68, 0.32) else d.text:SetTextColor(WHITE[1], WHITE[2], WHITE[3]) end
      for _, part in ipairs({ d.dark, d.dot, d.text, d.count }) do part:Show() end
    end
    for i = #all + 1, #self.dots do
      local d = self.dots[i]
      for _, part in ipairs({ d.dark, d.dot, d.core, d.text, d.count }) do part:Hide() end
    end
  end
  return m
end

-- Under a raider's map: one step for each moment of the fight.
-- c: what holds the map; c.plan, c.spot and c.moves say what to draw.
local function pager(c, width)
  local bar = CreateFrame("Frame", nil, c.map)
  bar:SetPoint("BOTTOMLEFT")
  bar:SetSize(width, 24)
  bar:SetFrameLevel((c.map:GetFrameLevel() or 1) + 5)
  box(bar, INK[1], INK[2], INK[3], 0.82)
  bar.text = words(bar, "GameFontHighlight", WHITE, 12)
  bar.text:SetPoint("CENTER")
  bar.text:SetWidth(width - 76)
  bar.text:SetWordWrap(false)
  bar.text:SetJustifyH("CENTER")
  bar.arrows = {}
  for i, by in ipairs({ -1, 1 }) do
    local b = CreateFrame("Button", nil, bar)
    b:SetSize(36, 24)
    b:SetPoint(by < 0 and "LEFT" or "RIGHT")
    b.sign = words(b, "GameFontHighlight", GREY, 18)
    b.sign:SetPoint("CENTER", 0, 1)
    b.sign:SetText(by < 0 and "‹" or "›")
    b:SetScript("OnEnter", function() b.sign:SetTextColor(WHITE[1], WHITE[2], WHITE[3]) end)
    b:SetScript("OnLeave", function() c:Step(0) end)
    b:SetScript("OnClick", safe(function() c:Step(by) end))
    bar.arrows[i] = b
  end
  c.bar, c.plan, c.step, c.own = bar, false, 0, false
  function c:Step(by)
    local plan = self.plan
    self.step = ((self.step or 0) + by) % (#plan.moments + 1)
    local moment = plan.moments[self.step]
    self.map:Draw(plan, self.spot, moment, not moment and self.moves or nil, self.own or nil)
    -- An orange arrow: there is a drawing further on.
    local drawn, ahead = false, false
    for _, mark in ipairs(plan.marks) do
      drawn = drawn or mark.moment == self.step
      ahead = ahead or mark.moment > self.step
    end
    bar.text:SetText((moment and moment.title .. (moment.when ~= "" and " " .. moment.when or "") or "Setup") .. "  |cff9a9ca6" .. self.step + 1 .. " of " .. #plan.moments + 1 .. "|r")
    for i, b in ipairs(bar.arrows) do
      local color = i == 2 and ahead and ORANGE or GREY
      b.sign:SetTextColor(color[1], color[2], color[3])
    end
    return drawn
  end
end

local function classColor(class)
  local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class or ""]
  if c then return c.r, c.g, c.b end
  return WHITE[1], WHITE[2], WHITE[3]
end

-- The leader's window ------------------------------------------------------------
-- The map on the left with the fight's moments under it, the jobs on the right.
-- A click on a moment shows who stands where and who has something to do then.

local WIDTH, HEIGHT, LEFT = 1000, 640, 640       -- LEFT: the width of the map
local MAP, STEPS, FOOT = 450, 52, 34             -- heights: the map, the moments, the status line
local RIGHT = WIDTH - LEFT
local PLANS = 12                                 -- saved plans shown at once

function UI:Build()
  if self.main then return self.main end
  local f = window("WowCoachPlanWindow", WIDTH, HEIGHT)
  self.main = f
  f.editor = false

  f.map = map(f, LEFT, MAP, 78, 26)
  f.map:SetPoint("TOPLEFT")
  local head = CreateFrame("Frame", nil, f)
  head:SetPoint("TOPLEFT")
  head:SetSize(LEFT, 92)
  local dark = shade(head, "VERTICAL", 0, 0.94)
  dark:SetAllPoints(head)
  f.title = words(head, "GameFontHighlight", WHITE, 26)
  f.title:SetPoint("TOPLEFT", 22, -18)
  f.title:SetWidth(LEFT - 250)
  f.title:SetWordWrap(false)
  f.place = words(head, "GameFontHighlight", { 0.74, 0.72, 0.68 }, 13)
  f.place:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", 1, -4)

  -- The moments of the fight, left to right.
  f.steps = CreateFrame("Frame", nil, f)
  f.steps:SetPoint("TOPLEFT", 0, -MAP)
  f.steps:SetSize(LEFT, STEPS)
  box(f.steps, PANEL[1], PANEL[2], PANEL[3])
  edges(f.steps, "TB")
  f.steps.cells = {}
  f.now = words(f, "GameFontHighlight", WHITE, 15)
  f.now:SetPoint("TOPLEFT", 22, -MAP - STEPS - 13)
  f.now:SetWidth(LEFT - 140)
  f.now:SetWordWrap(false)
  f.mapNote = words(f, "GameFontHighlight", { 0.72, 0.73, 0.76 }, 13)
  f.mapNote:SetPoint("TOPLEFT", f.now, "BOTTOMLEFT", 0, -6)
  f.mapNote:SetWidth(LEFT - 44)
  f.addNote = button(f, "", 84, false, function() self:EditNote() end)
  f.addNote:SetHeight(24)
  f.addNote:SetPoint("TOPLEFT", LEFT - 106, -MAP - STEPS - 8)

  -- The jobs.
  local side = CreateFrame("Frame", nil, f)
  side:SetPoint("TOPRIGHT")
  side:SetSize(RIGHT, HEIGHT - FOOT)
  box(side, PANEL[1], PANEL[2], PANEL[3])
  edges(side, "L")
  f.side = side
  f.head = words(side, "GameFontHighlight", WHITE, 15)
  f.head:SetPoint("TOPLEFT", 18, -20)
  f.sub = words(side, "GameFontHighlight", GREY, 12)
  f.sub:SetPoint("TOPLEFT", f.head, "BOTTOMLEFT", 0, -5)
  f.sub:SetWidth(RIGHT - 36)
  f.rows, f.from = {}, 0
  f.more = words(side, "GameFontHighlight", GREY, 12)
  f.more:SetPoint("BOTTOMLEFT", 18, 104)
  side.padList = f
  side:EnableMouseWheel(true)
  side:SetScript("OnMouseWheel", safe(function(_, delta)
    f.from = f.from - delta
    self:Refresh()
  end))
  f.send = button(side, "Show everyone their job", RIGHT - 36, true, function() self:Send() end)
  f.send:SetPoint("BOTTOMLEFT", 18, 54)
  f.post = button(side, "Post in raid chat", (RIGHT - 44) / 2, false, function() self:Post() end)
  f.post:SetPoint("BOTTOMLEFT", 18, 18)
  f.own = button(side, "My own card", (RIGHT - 44) / 2, false, function() self:ShowDraft() end)
  f.own:SetPoint("BOTTOMRIGHT", -18, 18)

  local foot = CreateFrame("Frame", nil, f)
  foot:SetPoint("BOTTOMLEFT")
  foot:SetSize(WIDTH, FOOT)
  box(foot, INK[1], INK[2], INK[3])
  edges(foot, "T")
  foot:SetFrameLevel((f:GetFrameLevel() or 1) + 25)
  f.status = words(foot, "GameFontHighlight", { 0.78, 0.78, 0.8 }, 12)
  f.status:SetPoint("LEFT", 22, 0)
  f.status:SetWidth(WIDTH - 310)
  f.status:SetWordWrap(false)

  -- The combat log: whether it records now, and the way to its options.
  local log = ns.WCL
  if log then
    f.logging = button(foot, "Logging settings", 118, false, function()
      if not log:ShowSettings() then log:OpenOptions() end
    end)
    f.logging:SetHeight(24)
    f.logging:SetPoint("RIGHT", -18, 0)
    f.recording = words(foot, "GameFontHighlight", GREY, 12)
    f.recording:SetPoint("RIGHT", f.logging, "LEFT", -12, 0)
    log:OnChange(function() self:ShowRecording() end)
  end

  -- Darkens the window while a card is open. A click on it closes the card.
  f.veil = CreateFrame("Button", nil, f)
  f.veil:SetAllPoints(f)
  f.veil:SetFrameLevel((f:GetFrameLevel() or 1) + 60)
  local shadow = f.veil:CreateTexture(nil, "BACKGROUND")
  shadow:SetAllPoints(f.veil)
  shadow:SetColorTexture(0, 0, 0, 0.72)
  f.veil:SetScript("OnClick", safe(function()
    if self.card then self.card:Hide() end
    if self.checkCard then self.checkCard:Hide() end
    if ns.settingsWindow then ns.settingsWindow:Hide() end
  end))
  f.veil:Hide()
  f:SetScript("OnHide", safe(function()
    self:Edit(false)
    self:Layer()
  end))

  self:BuildPlans(f)
  f.change = button(head, "Plans", 84, false, function() self:ShowPlans(not f.plans:IsShown()) end)
  f.change:SetPoint("TOPRIGHT", -18, -20)
  f.edit = button(head, "Edit", 84, false, function() self:Edit(not self.editing) end)
  f.edit:SetPoint("TOPRIGHT", -110, -20)
  for _, b in ipairs({ f.change, f.edit }) do b:SetFrameLevel((f:GetFrameLevel() or 1) + 12) end

  -- The list of people that opens beside a seat.
  f.people = CreateFrame("Frame", nil, f)
  f.people:SetFrameStrata("FULLSCREEN_DIALOG")
  f.people:SetClampedToScreen(true)
  f.people:EnableMouse(true)
  box(f.people, RAISED[1], RAISED[2], RAISED[3])
  edges(f.people)
  f.people.buttons = {}
  f.people:Hide()
  finish(f)
  return f
end

-- Every plan that was opened, one per boss: next week it is one click.
function UI:BuildPlans(f)
  local p = CreateFrame("Frame", nil, f)
  p:SetPoint("TOPLEFT")
  p:SetSize(WIDTH, HEIGHT - FOOT)
  p:SetFrameLevel((f:GetFrameLevel() or 1) + 20)
  p:EnableMouse(true)
  box(p, INK[1], INK[2], INK[3])
  f.plans = p
  local title = words(p, "GameFontHighlight", WHITE, 26)
  title:SetPoint("TOPLEFT", 40, -34)
  title:SetText("Raid plans")
  local how = words(p, "GameFontHighlight", { 0.72, 0.73, 0.76 }, 13)
  how:SetPoint("TOPLEFT", 41, -72)
  how:SetText("Copy a plan on forever.wowcoach.gg and paste it here. It stays in this list for your next raid.")

  f.paste = CreateFrame("EditBox", nil, p)
  f.paste:SetSize(WIDTH - 80, 40)
  f.paste:SetPoint("TOPLEFT", 40, -100)
  f.paste:SetFontObject("ChatFontNormal")
  f.paste:SetAutoFocus(false)
  f.paste:SetMaxLetters(0)
  f.paste:SetTextInsets(14, 14, 0, 0)
  box(f.paste, PANEL[1], PANEL[2], PANEL[3])
  edges(f.paste, nil, { 0.5, 0.27, 0.05 })
  f.pasteHint = words(f.paste, "GameFontHighlight", GREY, 13)
  f.pasteHint:SetPoint("LEFT", 14, 0)
  f.pasteHint:SetText("Click here, then Ctrl+V")
  f.paste:SetScript("OnEditFocusGained", function() f.pasteHint:Hide() end)
  f.paste:SetScript("OnEditFocusLost", function() f.pasteHint:Show() end)
  f.paste:SetScript("OnEscapePressed", function(edit) edit:ClearFocus() end)
  f.paste:SetScript("OnTextChanged", safe(function(edit)
    local text = edit:GetText() or ""
    if text == "" then return end
    local plan, problem = self:Open(text)
    edit:SetText("")
    edit:ClearFocus()
    if plan then
      self:ShowPlans(false)
      self:Refresh()
      self:Status(plan.boss .. " is ready.")
    else self:Status(problem) end
  end))
  p.saved = words(p, "GameFontHighlight", GREY, 12)
  p.saved:SetPoint("TOPLEFT", 41, -166)
  p.cards, p.from = {}, 0
  p.padList = p
  p:EnableMouseWheel(true)
  p:SetScript("OnMouseWheel", safe(function(_, delta)
    p.from = p.from - delta * 3
    self:ShowPlans(true)
  end))
  p.back = button(p, "Back to the plan", 140, false, function() self:ShowPlans(false) end)
  p.back:SetPoint("TOPRIGHT", -46, -36)
  p:Hide()
end

function UI:ShowPlans(show)
  local f = self:Build()
  local p = f.plans
  f.people:Hide()
  if show then self:Edit(false) end
  if not show then
    f.paste:ClearFocus()
    return p:Hide()
  end
  local list = {}
  for encounter, saved in pairs(db().plans) do
    if type(saved) == "table" and type(saved.text) == "string" and type(saved.boss) == "string" then
      list[#list + 1] = { encounter = tonumber(encounter) or 0, boss = saved.boss, text = saved.text, at = tonumber(saved.at) or 0 }
    end
  end
  table.sort(list, function(a, b)
    if a.at ~= b.at then return a.at > b.at end
    return a.encounter < b.encounter
  end)
  p.from = math.max(0, math.min(p.from, math.ceil((#list - PLANS) / 3) * 3))
  local shown = math.min(PLANS, #list - p.from)
  for i = 1, shown do
    local card = p.cards[i]
    if not card then
      card = CreateFrame("Button", nil, p)
      card.padRow = true
      card:SetSize(298, 96)
      card:SetPoint("TOPLEFT", 40 + ((i - 1) % 3) * 311, -190 - math.floor((i - 1) / 3) * 104)
      box(card, PANEL[1], PANEL[2], PANEL[3])
      card.tiles = {}
      local over = CreateFrame("Frame", nil, card)
      over:SetAllPoints(card)
      over:EnableMouse(false)
      local dark = shade(over, "VERTICAL", 0.95, 0)
      dark:SetPoint("BOTTOMLEFT")
      dark:SetSize(298, 76)
      card.rim = CreateFrame("Frame", nil, over)
      card.rim:SetAllPoints(over)
      edges(over)
      edges(card.rim, nil, ORANGE)
      card.rim:Hide()
      card:SetScript("OnEnter", function() card.rim:Show() end)
      card:SetScript("OnLeave", function() card.rim:SetShown(card.on) end)
      card.boss = words(over, "GameFontHighlight", WHITE, 15)
      card.boss:SetPoint("BOTTOMLEFT", 14, 27)
      card.boss:SetWidth(270)
      card.boss:SetWordWrap(false)
      card.where = words(over, "GameFontHighlight", { 0.72, 0.73, 0.76 }, 12)
      card.where:SetPoint("BOTTOMLEFT", 14, 10)
      p.cards[i] = card
    end
    local saved = list[i + p.from]
    local now = self.plan and self.plan.encounter == saved.encounter
    card.boss:SetText(saved.boss)
    card.on = now or false
    card.rim:SetShown(card.on)
    picture(card, card.tiles, saved.encounter, -298 / 2.4 / 2, -96 / 2.4 / 2, 298, 96, 2.4)
    card.where:SetText((ns.PlanMaps and ns.PlanMaps.PlaceName(saved.encounter) or "Raid") .. (now and ", open now" or ""))
    card:SetScript("OnClick", safe(function()
      local plan, problem = self:Open(saved.text)
      if not plan then return self:Status(problem) end
      self:ShowPlans(false)
      self:Refresh()
      self:ShowHave()
    end))
    card:Show()
  end
  for i = shown + 1, #p.cards do p.cards[i]:Hide() end
  p.saved:SetText(#list > 0 and "Your plans, last opened first" .. (#list > PLANS and string.format(". %d to %d of %d, scroll for the rest", p.from + 1, p.from + shown, #list) or "") or "")
  p.back:SetShown(self.plan ~= nil)
  p:Show()
end

-- Nothing is said during a fight: the last word comes after it.
function UI:ShowRecording()
  local f = self.main
  if not f or not f.recording then return end
  local on = ns.WCL:IsLogging()
  f.recording:SetText(on and "Recording" or "Not recording")
  local color = on and { 1, 0.45, 0.4 } or GREY
  f.recording:SetTextColor(color[1], color[2], color[3])
end

function UI:Held()
  return inFight() and "The plan goes out as soon as the fight is over."
    or "The plan is waiting: the game holds addon messages back right now. It goes out by itself."
end

function UI:Status(text)
  self.counted = false
  if inFight() then
    self.later = text
    return text
  end
  if self.main and self.main:IsShown() then self.main.status:SetText(text) else say(text) end
  return text
end

function UI:ShowPeople(seat, row)
  local p = self.main.people
  if p:IsShown() and p.seat == seat then return p:Hide() end
  p.seat = seat
  self:ReadRaid()  -- somebody who just joined may only have a name now
  local list, role = {}, seat:sub(1, 1)
  for _, person in ipairs(self.raid) do list[#list + 1] = person end
  -- People with this role first, then everybody else: the leader decides.
  local function rank(person)
    return (person.role == role and 0 or Plan.Fits(self.plan, seat, person.role) and 1 or 2) + (Plan.Can(self.plan, seat, person.class) and 0 or 8) + (person.offline and 4 or 0)
  end
  table.sort(list, function(a, b)
    if rank(a) ~= rank(b) then return rank(a) < rank(b) end
    return a.name < b.name
  end)
  for i, person in ipairs(list) do
    local b = p.buttons[i]
    if not b then
      b = CreateFrame("Button", nil, p)
      b:SetSize(210, 22)
      b.back = box(b, 0.17, 0.175, 0.2)
      b.back:SetAlpha(0)
      b:SetScript("OnEnter", function() b.back:SetAlpha(1) end)
      b:SetScript("OnLeave", function() b.back:SetAlpha(0) end)
      b.text = words(b, "GameFontHighlight", nil, 13)
      b.text:SetPoint("LEFT", 8, 0)
      b.text:SetWidth(200)
      b.text:SetWordWrap(false)
      p.buttons[i] = b
    end
    local now = Plan.SeatOf(self.names, person.name)
    b:ClearAllPoints()
    b:SetPoint("TOPLEFT", 6 + math.floor((i - 1) / 20) * 212, -6 - ((i - 1) % 20) * 22)
    local can = Plan.Can(self.plan, seat, person.class)
    b.text:SetText(self:Say(person.name) .. (not can and "  can't do it" or person.offline and "  offline" or now and "  " .. Plan.SeatName(now) or ""))
    if can then b.text:SetTextColor(classColor(person.class)) else b.text:SetTextColor(GREY[1], GREY[2], GREY[3]) end
    b:SetScript("OnClick", safe(function()
      p:Hide()
      self:Pick(seat, person.name)
    end))
    b:Show()
  end
  for i = #list + 1, #p.buttons do p.buttons[i]:Hide() end
  p:SetSize(12 + 212 * math.max(1, math.ceil(#list / 20)), 12 + 22 * math.min(20, math.max(1, #list)))
  p:ClearAllPoints()
  p:SetPoint("TOPRIGHT", row, "TOPLEFT", -6, 0)
  p:Show()
end

-- What the leader's map can show: the usual places, then every moment.
function UI:Views()
  local out = { false }
  for _, moment in ipairs(self.plan.moments) do out[#out + 1] = moment end
  return out
end

function UI:Step(by)
  if not self.plan then return end
  self.view = ((self.view or 1) - 1 + by) % #self:Views() + 1
  self:Refresh()
end

-- The largest size at which the longest word of a title still fits its cell.
local function fitting(probe, title, room)
  local size = 12
  pcall(function()
    local file = probe:GetFont()
    for word in title:gmatch("%S+") do
      probe:SetText(word)
      while size > 8 do
        probe:SetFont(file, size, "")
        if probe:GetStringWidth() <= room then break end
        size = size - 1
      end
    end
  end)
  return size
end

-- One cell for each moment. An orange dot marks a moment at which somebody moves
-- or the leader drew something.
function UI:DrawSteps(views)
  local steps = self.main.steps
  local width = LEFT / #views
  if not steps.probe then
    steps.probe = words(steps, "GameFontHighlight", nil, 12)
    steps.probe:Hide()
  end
  for i, moment in ipairs(views) do
    local cell = steps.cells[i]
    if not cell then
      cell = CreateFrame("Button", nil, steps)
      cell.back = box(cell, RAISED[1], RAISED[2], RAISED[3])
      cell.line = cell:CreateTexture(nil, "ARTWORK")
      cell.line:SetColorTexture(ORANGE[1], ORANGE[2], ORANGE[3])
      cell.line:SetPoint("TOPLEFT")
      cell.line:SetPoint("TOPRIGHT")
      cell.line:SetHeight(2)
      cell.text = words(cell, "GameFontHighlight", WHITE, 12)
      cell.text:SetPoint("CENTER", 0, 0)
      cell.text:SetJustifyH("CENTER")
      cell.move = cell:CreateTexture(nil, "ARTWORK")
      cell.move:SetTexture(DISC)
      cell.move:SetVertexColor(ORANGE[1], ORANGE[2], ORANGE[3])
      cell.move:SetSize(6, 6)
      cell.move:SetPoint("TOPRIGHT", -4, -5)
      cell:SetScript("OnClick", safe(function()
        self:Commit()
        self.view = i
        self:Refresh()
      end))
      cell:SetScript("OnEnter", function() cell.text:SetTextColor(WHITE[1], WHITE[2], WHITE[3]) end)
      steps.cells[i] = cell
    end
    local on = i == self.view
    local function quiet()
      if on then cell.text:SetTextColor(WHITE[1], WHITE[2], WHITE[3]) else cell.text:SetTextColor(0.62, 0.64, 0.69) end
    end
    cell:SetScript("OnLeave", quiet)
    quiet()
    cell:SetSize(width, STEPS)
    cell:ClearAllPoints()
    cell:SetPoint("TOPLEFT", (i - 1) * width, 0)
    local title = moment and moment.title or "Setup"
    local size = fitting(steps.probe, title, width - 8)
    pcall(function() cell.text:SetFont((cell.text:GetFont()), size, "") end)
    cell.text:SetWidth(width - 6)
    cell.text:SetText(title)
    cell.back:SetShown(on)
    cell.line:SetShown(on)
    local moved = moment and next(moment.moves) ~= nil or false
    for _, job in ipairs(self.plan.jobs) do moved = moved or moment and job.at ~= nil and job.moment == moment end
    for _, mark in ipairs(self.plan.marks) do moved = moved or mark.moment == (moment and moment.row or 0) end
    cell.move:SetShown(moved)
    cell:Show()
  end
  for i = #views + 1, #steps.cells do steps.cells[i]:Hide() end
end

local function rowTip(row)
  if not GameTooltip or not row.jobs then return end
  GameTooltip:SetOwner(row, "ANCHOR_LEFT")
  GameTooltip:AddLine(row.seatName)
  for _, job in ipairs(row.jobs) do
    GameTooltip:AddLine(job.moment.title .. ": " .. job.label .. (job.hint ~= "" and ". " .. job.hint or ""), 1, 1, 1, true)
  end
  GameTooltip:AddLine("Click to choose somebody", ORANGE[1], ORANGE[2], ORANGE[3])
  GameTooltip:Show()
end

function UI:Refresh()
  local f = self:Build()
  f.people:Hide()
  local plan = self.plan
  if not plan then return self:ShowPlans(true) end
  f.title:SetText(plan.boss)
  f.place:SetText(ns.PlanMaps and ns.PlanMaps.PlaceName(plan.encounter) or "Raid plan")
  local seats, open = Plan.Seats(plan), 0
  for _, seat in ipairs(seats) do if not self.names[seat] then open = open + 1 end end
  f.head:SetText(#seats == 0 and "Nobody needs a job of their own" or open == 0 and "Every job has somebody" or string.format("%d of %d jobs still open", open, #seats))
  f.sub:SetText(string.format("%d in the group", #self.raid) .. (#seats > 0 and ". Click a job to choose somebody." or ". Everybody gets the places and the plan."))
  f.send.label:SetText(#seats == 0 and "Show everyone the plan" or self:Behind() and "Send the changes" or "Show everyone their job")
  if self.viewed ~= plan then self.viewed, self.view, f.from = plan, 1, 0 end
  local views = self:Views()
  local moment = views[self.view] or nil
  self:DrawSteps(views)
  f.map:Show()
  -- Without the picture the list of names still works.
  local drawn = pcall(f.map.Draw, f.map, plan, nil, moment)
  f.map:SetShown(drawn)
  f.now:SetText(moment and moment.title .. (moment.when ~= "" and "   |cff9a9ca6" .. moment.when .. "|r" or "") or "Where everybody starts")
  local note = moment and moment.note or "Click through the moments of the fight to show who goes where and who has a job."
  if moment then
    for _, spot in ipairs(plan.spots) do
      local to = moment.moves[spot]
      if to then note = "|cffffae52" .. spot.label .. ": go " .. Plan.Away(plan, to) .. ".|r  " .. note end
    end
  end
  f.mapNote:SetText(note)
  f.addNote:SetShown(moment ~= nil and not self.editing)
  f.addNote.label:SetText(moment and moment.note ~= "" and "Edit notes" or "Add notes")
  f.from = math.max(0, math.min(f.from, #seats - ROWS))
  f.more:SetText(#seats > ROWS and string.format("%d to %d of %d. Scroll for the rest.", f.from + 1, f.from + ROWS, #seats) or "")
  local shown = math.min(ROWS, #seats)
  for i = 1, shown do
    local seat = seats[i + f.from]
    local row = f.rows[i]
    if not row then
      row = CreateFrame("Button", nil, f.side)
      row.padRow = true
      row:SetSize(RIGHT - 1, 47)
      row:SetPoint("TOPLEFT", 1, -72 - (i - 1) * 48)
      row.back = box(row, RAISED[1], RAISED[2], RAISED[3])
      row.back:SetAlpha(0)
      edges(row, "B", { 0.11, 0.115, 0.13 })
      row.bar = row:CreateTexture(nil, "ARTWORK")
      row.bar:SetSize(3, 27)
      row.bar:SetPoint("LEFT", 17, 0)
      row.name = words(row, "GameFontHighlight", nil, 15)
      row.name:SetPoint("TOPLEFT", 30, -7)
      row.name:SetWidth(RIGHT - 122)
      row.name:SetWordWrap(false)
      row.seat = words(row, "GameFontHighlight", nil, 12)
      row.seat:SetPoint("TOPRIGHT", -18, -9)
      row.job = words(row, "GameFontHighlight", GREY, 12)
      row.job:SetPoint("TOPLEFT", 30, -27)
      row.job:SetWidth(RIGHT - 50)
      row.job:SetWordWrap(false)
      row:SetScript("OnEnter", safe(function() row.back:SetAlpha(1) rowTip(row) end))
      row:SetScript("OnLeave", function() row.back:SetAlpha(0) if GameTooltip then GameTooltip:Hide() end end)
      f.rows[i] = row
    end
    local color, name = ROLE_COLOR[seat:sub(1, 1)], self.names[seat]
    local person, labels, busy = name and self:Person(name), {}, not moment
    row.jobs, row.seatName = Plan.JobsOf(plan, seat), Plan.SeatName(seat)
    for _, job in ipairs(row.jobs) do
      if job.moment == moment then busy = true end
    end
    for _, job in ipairs(row.jobs) do
      if not moment or not busy or job.moment == moment then labels[#labels + 1] = job.label end
    end
    row.bar:SetColorTexture(color[1], color[2], color[3])
    row.seat:SetText(Plan.SeatName(seat))
    row.seat:SetTextColor(color[1], color[2], color[3])
    row.name:SetText(not name and "Nobody yet" or self:Say(name) .. (person and person.offline and " (offline)" or person and person.guess and " ?" or ""))
    if person and not person.offline then row.name:SetTextColor(classColor(person.class)) else row.name:SetTextColor(1, 0.52, 0.4) end
    row.job:SetText(table.concat(labels, ", "))
    if moment and busy then row.job:SetTextColor(WHITE[1], WHITE[2], WHITE[3]) else row.job:SetTextColor(GREY[1], GREY[2], GREY[3]) end
    -- Who has nothing to do at this moment steps back.
    row:SetAlpha(busy and 1 or 0.38)
    row:SetScript("OnClick", safe(function() self:ShowPeople(seat, row) end))
    row:Show()
  end
  for i = shown + 1, #f.rows do f.rows[i]:Hide() end
  if self.editing then self:DrawEditor() end
  -- A card opened from this window follows every change until the plan is sent.
  if self.card and self.card:IsShown() and self.card.draft and not inFight() then self:ShowDraft() end
end

function UI:Show()
  if inFight() then self:Later("plan") return say("the raid plan opens after the fight.") end
  self.leading = true
  if not self.plan and db().text then self:Open(db().text) end
  local ok, err = pcall(function() self:Build():Show() end)
  if not ok then
    if geterrorhandler then pcall(geterrorhandler(), err) end
    return say("the plan window doesn't open in this version of the game. The text for Discord on the website still works.")
  end
  self:Layer()
  self:RaidChanged()
  self:Refresh()
  self:ShowPlans(not self.plan)
  self:ShowRecording()
  self:Status(self.held and self:Held() or self.sending and "Sending..." or "")
  if not self.sending and not self:Behind() then self:ShowHave() end
  if ns.Pad then ns.Pad:Wake() end
  if self.deaf then self:Status("The game didn't let WowCoach use its message channel, so sending won't work. Turn off an addon you don't need and reload.") end
end

-- A raider's card ------------------------------------------------------------------

-- The rows of a seat's jobs, for the map.
local function rows(plan, seat)
  local out = {}
  for _, job in ipairs(Plan.JobsOf(plan, seat)) do out[job.row] = true end
  return out
end

-- Your own jobs first, then your place, then what everybody does.
function UI:CardLines(plan, names, name)
  local seat, lines = Plan.SeatOf(names, name), {}
  local jobs, class = Plan.JobsOf(plan, seat), select(2, UnitClass("player"))
  local role, known = Plan.RoleOf(nil, UnitGroupRolesAssigned and UnitGroupRolesAssigned("player"), class)
  local spot = Plan.PlaceOf(plan, seat, role, known)
  local moves, goes = Plan.Moves(plan, seat, role, known), {}
  for _, to in ipairs(moves) do
    local go = (to.spot and to.spot.label .. ": go" or "Go") .. " to " .. to.number .. " on the map, " .. Plan.Away(plan, to)
    goes[to.moment] = goes[to.moment] and goes[to.moment] .. ". " .. go or go
  end
  if #jobs == 0 then
    lines[1] = spot and "No job of your own. Your place: " .. spot.label or "No job of your own. Stand with your group on the map."
  end
  for _, moment in ipairs(plan.moments) do
    local head = "|cffff8000" .. moment.title .. (moment.when ~= "" and " " .. moment.when or "") .. "|r  "
    for _, job in ipairs(jobs) do
      if job.moment == moment then
        lines[#lines + 1] = head .. job.label .. (job.hint ~= "" and ". " .. job.hint or "") .. (goes[moment] and ". " .. goes[moment] or "")
        goes[moment] = nil
      end
    end
    if goes[moment] then lines[#lines + 1] = head .. goes[moment] end
  end
  local own = #lines
  for _, moment in ipairs(plan.moments) do
    if moment.note ~= "" then lines[#lines + 1] = "|cff9a9ca6" .. moment.title .. (moment.when ~= "" and " " .. moment.when or "") .. "|r  |cffc6c8ce" .. moment.note .. "|r" end
  end
  return lines, seat, spot, own, moves
end

-- A card over the leader's window: wholly in front of it, with the window dark
-- behind it. In one layer the game would mix the parts of both. Alone, a card
-- stays in the layer of the game's own questions, such as a ready check.
function UI:Layer()
  local main, open = self.main, false
  for _, c in ipairs({ self.card or false, self.checkCard or false }) do
    if c and c:IsShown() then
      open = true
      c:SetFrameStrata(main and main:IsShown() and "FULLSCREEN" or "DIALOG")
    end
  end
  local settings = ns.settingsWindow
  if main then main.veil:SetShown(open or settings and settings:IsShown() or false) end
end

-- check: a card of its own for "/wowcoach plancheck", never the raider's real one.
function UI:ShowCard(plan, names, name, id, check, draft)
  local key = check and "checkCard" or "card"
  local c = self[key]
  if not c then
    c = window(check and "WowCoachPlanCheck" or "WowCoachPlanCard", 420, 420)
    c.map = map(c, 420, 250, 72, 46, true)
    c.map:SetPoint("TOPLEFT")
    local head = CreateFrame("Frame", nil, c)
    head:SetPoint("TOPLEFT")
    head:SetSize(420, 74)
    shade(head, "VERTICAL", 0, 0.94):SetAllPoints(head)
    c.boss = words(head, "GameFontHighlight", { 0.74, 0.72, 0.68 }, 13)
    c.boss:SetPoint("TOPLEFT", 18, -14)
    c.boss:SetWidth(350)
    c.boss:SetWordWrap(false)
    c.you = words(head, "GameFontHighlight", { 1, 0.68, 0.32 }, 20)
    c.you:SetPoint("TOPLEFT", c.boss, "BOTTOMLEFT", 0, -3)
    -- What doesn't fit on the card is there after a turn of the wheel.
    c.view = CreateFrame("ScrollFrame", nil, c)
    c.body = CreateFrame("Frame", nil, c.view)
    c.view:SetScrollChild(c.body)
    c.jobs = words(c.body, "GameFontHighlight", WHITE, 14)
    c.jobs:SetPoint("TOPLEFT")
    c.jobs:SetWidth(384)
    c.more = words(c, "GameFontHighlight", GREY, 12)
    c.more:SetPoint("BOTTOM", 0, 56)
    c.more:SetText("Scroll for the rest")
    c.scrolled, c.over, c.said = 0, 0, false
    -- by: 1 is down. True when it moved.
    function c:Scroll(by)
      local to = math.max(0, math.min(self.over, self.scrolled + by * 40))
      if to == self.scrolled then return false end
      self.scrolled = to
      self.view:SetVerticalScroll(to)
      self.more:SetShown(to < self.over)
      return true
    end
    c:EnableMouseWheel(true)
    c:SetScript("OnMouseWheel", safe(function(_, delta) c:Scroll(-delta) end))
    c.jobs:SetSpacing(5)
    c.ok = button(c, "Got it", 120, true, function()
      c:Hide()
      if c.planId then
        if self.mine and self.mine.id == c.planId then self.mine.read = true end
        answer("R", c.planId)
      end
    end)
    c.ok:SetPoint("BOTTOMRIGHT", -18, 16)
    if not check then
      c.keep = button(c, "", 190, false, function()
        db().pull = not db().pull or nil
        c.keep.label:SetText(db().pull and "Small map in fights: on" or "Small map in fights: off")
      end)
      c.keep:SetPoint("BOTTOMLEFT", 18, 20)
    end
    pager(c, 420)
    finish(c)
    c:SetScript("OnHide", safe(function() self:Layer() end))
    self[key] = c
  end
  c.planId, c.draft = id or false, draft or false
  local lines, seat, spot, own, moves = self:CardLines(plan, names, name)
  c.boss:SetText(check and "Only a check, not your job" or plan.boss .. (draft and ". " .. draft or ""))
  -- An open job, or a seat somebody with another role took, has no fitting name.
  local role = Plan.RoleOf(nil, UnitGroupRolesAssigned and UnitGroupRolesAssigned("player"), select(2, UnitClass("player")))
  c.you:SetText(self:Say(name) .. (seat and not Plan.IsOpen(seat) and seat:sub(1, 1) == role and ", " .. Plan.SeatName(seat) or ""))
  -- Without the picture the words move up and stay readable.
  if not c:IsShown() or not c.plan or c.plan.encounter ~= plan.encounter then c.step, c.scrolled = 0, 0 end
  c.plan, c.spot, c.moves, c.own = plan, spot, moves, rows(plan, seat)
  local drawn = pcall(c.Step, c, 0)
  c.map:SetShown(drawn)
  if c.keep then c.keep.label:SetText(db().pull and "Small map in fights: on" or "Small map in fights: off") end
  local above = drawn and 266 or 74
  c.view:ClearAllPoints()
  c.view:SetPoint("TOPLEFT", 18, -above)
  -- Your own jobs, then what the raid does. The height the text really takes,
  -- long lines wrapped; a card never grows over the screen.
  c.jobs:SetText(table.concat(lines, "\n", 1, own) .. (#lines > own and "\n\n" .. table.concat(lines, "\n", own + 1) or ""))
  local ok, long = pcall(c.jobs.GetStringHeight, c.jobs)
  long = math.max(36, ok and tonumber(long) or #lines * 34)
  local shown = math.min(long, CARD - above - 72)
  c.view:SetSize(384, shown)
  c.body:SetSize(384, long)
  c.over = long - shown
  -- New words are read from the top.
  local said = c.jobs:GetText()
  if said ~= c.said then c.scrolled, c.said = 0, said end
  c.scrolled = math.min(c.scrolled, c.over)
  c.view:SetVerticalScroll(c.scrolled)
  c.more:SetShown(c.scrolled < c.over)
  c:SetHeight(above + shown + 72)
  -- For Pad.lua: a card nobody opened leaves the controller's buttons alone.
  c.unasked = self.arriving or nil
  -- Nothing goes on behind it: no half drawing, no open list of seats.
  if self.press then
    self:Cancel()
    if self.main and self.main:IsShown() then self:Refresh() end
  end
  local editor = self.main and self.main.editor
  if editor and id then
    for _, one in ipairs({ editor.seats or false, editor.out or false }) do if one then one:Hide() end end
  end
  c:Show()
  if ns.Pad then ns.Pad:Wake() end
  if self.main and self.main.people then self.main.people:Hide() end
  self:Layer()
  return lines
end

function UI:FightStarted()
  if self.card then self.card:Hide() end
  if self.checkCard then self.checkCard:Hide() end
  if self.main then self.main:Hide() end
end

-- During the boss fight, for a raider who switched it on: their place and their
-- jobs on a small map. It shows what was sent before the pull and never says when
-- something happens: a wrong call in a fight is worse than none.
function UI:ShowPull(encounter)
  local mine = self.mine and not self.mine.over and self.mine
  if not db().pull or not mine or secret(encounter) or mine.plan.encounter ~= tonumber(encounter) then return end
  local p = self.pull
  if not p then
    p = window("WowCoachPull", 280, 230)
    p:SetFrameStrata("MEDIUM")
    p:ClearAllPoints()
    local at = db().pullAt
    if type(at) == "table" and tonumber(at[1]) and tonumber(at[2]) then p:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", tonumber(at[1]), tonumber(at[2]))
    else p:SetPoint("RIGHT", -40, 0) end
    p:SetScript("OnDragStop", safe(function()
      p:StopMovingOrSizing()
      db().pullAt = { p:GetLeft(), p:GetBottom() }
    end))
    p.map = map(p, 280, 180, 22, 40, true)
    p.map:SetPoint("TOPLEFT")
    pager(p, 280)
    p.jobs = words(p, "GameFontHighlight", WHITE, 12)
    p.jobs:SetPoint("TOPLEFT", 12, -188)
    p.jobs:SetWidth(256)
    p.jobs:SetJustifyV("TOP")
    finish(p)
    self.pull = p
  end
  local lines, seat, spot, own, moves = self:CardLines(mine.plan, mine.names, me())
  p.plan, p.spot, p.moves, p.own, p.step = mine.plan, spot, moves, rows(mine.plan, seat), 0
  p:Step(0)
  p.jobs:SetText(table.concat(lines, "\n", 1, math.min(own, 4)))
  -- It lies over the fight, so it stays small however long the words are.
  p.jobs:SetHeight(0)
  local ok, height = pcall(p.jobs.GetStringHeight, p.jobs)
  height = math.max(14, math.min(PULL, ok and tonumber(height) or own * 28))
  p.jobs:SetHeight(height)
  p:SetHeight(200 + height)
  p:Show()
end

function UI:FightEnded()
  if inFight() then return end
  if self.pull then self.pull:Hide() end
  if self.leading and self.plan then self:RaidChanged() end
  for i = 1, #held do say(held[i]) end
  for i = #held, 1, -1 do held[i] = nil end
  if self.later then
    local text = self.later
    self.later = nil
    self:Status(text)
  end
  if self.owed then
    local kind, id = self.owed:match("^(%u):(.+)$")
    self.owed = nil
    -- Not forty answers in the moment a fight ends.
    local party = self.party
    after(math.random() * 2, function() answer(kind, id, nil, party) end)
  end
  self:ShowWaiting()
  -- What they asked for during the fight.
  local wishes = self.wishes or {}
  self.wishes = nil
  for _, wish in ipairs(wishes) do self:Command(wish) end
end

function UI:Later(command)
  self.wishes = self.wishes or {}
  for _, wish in ipairs(self.wishes) do if wish == command then return end end
  table.insert(self.wishes, command)
end

function UI:ShowWaiting()
  if not self.cardWaiting or not self.mine or inFight() then return end
  self.cardWaiting = false
  self:ShowMine()
end

-- "/wowcoach plancheck", for a new version of the game: tries every game call a
-- plan needs and says in your own chat what works. In a group it also sends one
-- message to the group's addons and waits for it to come back.
function UI:SelfCheck()
  if inFight() then self:Later("plancheck") return say("the check runs after the fight.") end
  local function row(what, ok, detail)
    sayLater((ok and "|cff5cd99aworks|r  " or "|cffff6655doesn't work|r  ") .. what .. (detail and ": " .. tostring(detail) or ""))
  end
  local function try(what, fn)
    local ok, detail = pcall(fn)
    row(what, ok and detail ~= false, ok and detail ~= true and detail or not ok and detail or nil)
  end
  local example = Plan.Read(self.plan and self.plan.text or db().text)
  try("your name", function()
    local name, second = UnitName("player")
    return me() .. " (the game says " .. tostring(name) .. " and " .. tostring(second) .. ")"
  end)
  try("the group", function()
    local names = {}
    for i, person in ipairs(self:ReadRaid()) do if i <= 5 then names[i] = person.name end end
    return #self.raid .. " people: " .. table.concat(names, ", ") .. (#self.raid > 5 and " and more" or "") .. ". You are " .. ({ T = "a tank", H = "a healer", M = "melee", R = "ranged" })[self:Person(me()).role]
  end)
  try("the plan window", function() return self:Build() ~= nil end)
  if example then
    try("the map", function() self.main.map:Draw(example); return #example.floor .. " lines" end)
    if self.plan then pcall(self.Refresh, self) end   -- the leader's own view again
    try("your card", function() self:ShowCard(example, {}, me(), nil, true); return self.checkCard:GetHeight() end)
  else
    row("the map and your card", false, "paste a plan first, then check again")
  end
  try("seeing a boss fight", function() return (C_InstanceEncounter and C_InstanceEncounter.IsEncounterInProgress or IsEncounterInProgress) ~= nil end)
  if not (IsInGroup and IsInGroup()) then return sayLater("|cffffd100not checked|r  messages: join a group with somebody, then check again") end
  try("names in the raid list", function() return tostring(GetRaidRosterInfo and GetRaidRosterInfo(1)) .. ", " .. tostring(UnitName("raid1")) end)
  try("sending between fights", function()
    if IsTrialAccount and IsTrialAccount() or IsVeteranTrialAccount and IsVeteranTrialAccount() then error("trial accounts can't send", 0) end
    if C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then error("the game holds addon messages back here", 0) end
    return true
  end)
  self.probe = { text = "C:" .. math.random(1, 999999) }
  self.probe.back = function(sender)
    self.probe = nil
    local person = self:Person(fullName(sender))
    row("messages", person and person.name == me(), "you are " .. tostring(me()) .. ", the game says " .. tostring(sender))
  end
  local ok, result = pcall(C_ChatInfo and C_ChatInfo.SendAddonMessage or error, PREFIX, self.probe.text, channel())
  after(4, function()
    if not self.probe then return end
    self.probe = nil
    row("messages", false, not ok and result or "nothing came back, the game answered " .. tostring(result))
  end)
end

-- "/wowcoach plan" opens the leader's window, "/wowcoach myjob" your own card.
function UI:Command(command)
  if command == "plan" then
    self:Show()
  elseif command == "plancheck" then
    self:SelfCheck()
  elseif command == "myjob" then
    if not self.mine or self.mine.over then say("nobody has sent a plan yet.")
    elseif inFight() then self:Later("myjob") say("your card opens after the fight.")
    else self:ShowOwn(self.mine.plan, self.mine.names, self.mine.id) end
  else
    return false
  end
  return true
end

-- One click on the WowCoach button. Who leads gets the plan, a raider whose
-- leader sent one gets their own job, and a second click closes it again.
function UI:Click()
  local open = false
  for _, f in ipairs({ self.main or false, self.card or false }) do
    if f and f:IsShown() then f:Hide(); open = true end
  end
  if not open then self:Command(self:ClickText() == "your job" and "myjob" or "plan") end
end

-- The key binding. A card that came by itself is on the screen already: then the
-- key gives it the controller.
function UI:Key()
  local card = self.card
  if card and card:IsShown() and card.unasked and ns.Pad then
    card.unasked = nil
    return ns.Pad:Wake()
  end
  self:Click()
end

function UI:ClickText() return self.mine and not self.mine.over and not mayLead() and "your job" or "raid plan" end

-- For PlanEditor.lua.
ns.PlanKit = { window = window, finish = finish, box = box, edges = edges, words = words, button = button, safe = safe, inFight = inFight, PEN = PEN, SIGN = SIGN, DISC = DISC,
  INK = INK, PANEL = PANEL, RAISED = RAISED, EDGE = EDGE, ORANGE = ORANGE, WHITE = WHITE, GREY = GREY, ROLE_COLOR = ROLE_COLOR,
  LEFT = LEFT, RIGHT = RIGHT, MAP = MAP, STEPS = STEPS, HEIGHT = HEIGHT, FOOT = FOOT }

-- Without PlanEditor.lua the plan can still be shown and sent.
function UI:Edit() end
function UI:Commit() end
function UI:Cancel() end
function UI:Picked() end

local events = CreateFrame("Frame")
UI.eventFrame = events
UI.token = tostring(math.random(1, 99999999))   -- another one after every reload
local HANDLERS = {
  CHAT_MSG_ADDON = function(...) UI:OnMessage(...) end,
  GROUP_ROSTER_UPDATE = function()
    -- Out of the group: a click no longer shows the job you had there.
    local grouped = IsInGroup and IsInGroup() or false
    if UI.grouped and not grouped then UI:LeftGroup() end
    UI:RaidChanged()
    -- A new group: its plan, not the last one's.
    if grouped and not UI.grouped then
      if UI.mine and UI.mine.over then UI.mine = nil end
      UI:Ask()
    end
    UI.grouped = grouped
  end,
  -- Straight from one group into another there may be no moment without one.
  -- 2: the group of a dungeon finder, which is not the one we send to.
  GROUP_LEFT = function(category)
    if category == 2 then return end
    UI:LeftGroup()
    UI.grouped = false
  end,
  PLAYER_REGEN_DISABLED = function() UI:FightStarted() end,
  ENCOUNTER_START = function(encounter)
    UI.encounter = true
    UI:FightStarted()
    UI:ShowPull(encounter)
  end,
  ENCOUNTER_END = function() UI.encounter = false; UI:FightEnded() end,
  -- After a reload or a loading screen the game says whether a boss is active.
  PLAYER_ENTERING_WORLD = function(login, reloaded)
    if login then db().sent = nil end
    UI.encounter = encounterNow()
    UI.grouped = IsInGroup and IsInGroup() or false
    if UI.grouped and UI.mine and UI.mine.over then UI.mine = nil end
    -- After a reload it is still the same group; after a login maybe not.
    if reloaded and UI.grouped then pcall(UI.RestoreSent, UI) end
    UI:Ask()
  end,
  PLAYER_REGEN_ENABLED = function() UI:FightEnded() end,
}
events:SetScript("OnEvent", safe(function(_, event, ...) HANDLERS[event](...) end))
for event in pairs(HANDLERS) do pcall(events.RegisterEvent, events, event) end
if SURNAMES and C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then  -- Forever only
  -- 0 and 1 mean it works; the game allows only so many of these at once.
  local ok, result = pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
  UI.deaf = not ok or result == false or (type(result) == "number" and result > 1)
else
  UI.deaf = true
end
