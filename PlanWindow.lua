-- Raid plans in the game: the leader's window, sending, and each raider's card.
-- Nothing here shows during a fight, and nothing is sent unless the leader
-- presses a button.

local _, ns = ...
ns = ns or {}
local Plan = ns.Plan

local UI = { waiting = {}, names = {}, raid = {}, taken = {} }
ns.PlanUI = UI

local PREFIX = "WOWCOACHPLAN"
local ORANGE, WHITE, GREY = { 1, 0.5, 0 }, { 0.93, 0.94, 0.96 }, { 0.6, 0.63, 0.7 }
local ROLE_COLOR = { T = { 0.38, 0.65, 1 }, H = { 0.36, 0.85, 0.6 }, M = { 1, 0.45, 0.4 }, R = { 0.78, 0.6, 1 }, J = GREY }
local LINE = 0.3            -- seconds between two messages
local BURST, SLOW = 8, 1.1  -- the game takes about ten at once, then one a second
local TRIES = 6             -- times one piece is sent again when the game says "too fast"
local ROWS = 16             -- seats shown at once in the leader's window
local CARD = 560            -- the tallest a card gets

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
  for _, key in ipairs({ "roles", "last" }) do
    if type(WowCoachPlanDB[key]) ~= "table" then WowCoachPlanDB[key] = {} end
  end
  return WowCoachPlanDB
end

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
    if secret(name) or secret(listed) then hidden = true return end
    if not name or name == "" or name == (UNKNOWNOBJECT or "Unknown") then return fullName(listed) end
    return fullName(name, second)
  end
  if IsInRaid and IsInRaid() then
    -- All forty places: the list can have gaps after somebody left.
    for i = 1, MAX_RAID_MEMBERS or 40 do
      local name, rank, _, _, _, class, _, online = GetRaidRosterInfo(i)
      if name then add(nameOf("raid" .. i, name), class, roleOf("raid" .. i), rank, online and true or false) end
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
  if hidden and #self.raid > 0 then return self.raid end  -- the last list is better than half a list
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

function UI:Open(text)
  local plan, problem = Plan.Read(text)
  if not plan then return nil, problem end
  self.plan = plan
  db().text = plan.text
  self:ReadRaid()
  self.names = Plan.Fill(plan, self.raid, nil, db().last[tostring(plan.encounter)])
  return plan
end

function UI:Remember()
  local saved, names = db(), {}
  for seat, name in pairs(self.names) do names[seat] = name end
  saved.last[tostring(self.plan.encounter)] = names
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
  if self.plan and self.leading and not inFight() then
    local before = self.names
    self.names = Plan.Fill(self.plan, self.raid, before, db().last[tostring(self.plan.encounter)])
    self:Refresh()
    local changes = Plan.Changes(self.plan, before, self.names, function(name) return self:Say(name) end)
    if #changes > 0 then self:Status(table.concat(changes, " ", 1, math.min(3, #changes)) .. (#changes > 3 and " And " .. (#changes - 3) .. " more." or "")) end
  end
end

function UI:Pick(seat, name)
  local before, person = self.names, self:Person(name)
  if not person then return self:Status(self:Say(name) .. " is not in the group any more.") end
  local names, cannot = Plan.Put(self.plan, self.raid, self.names, seat, name)
  if cannot then return self:Status(self:Say(name) .. " can't do this with their class: " .. cannot.label .. ". Nothing changed.") end
  self.names = names
  db().roles[name] = { role = person.role, game = person.game }
  person.guess = false
  self:Remember()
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

local function cannotSend()
  if not (IsInGroup and IsInGroup()) then return "You're not in a group yet." end
  if not mayLead() then return "Only the raid leader or an assistant can send the plan." end
  if inFight() then return "Send it between pulls." end
  if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then
    return "The game doesn't let addons send anything right now. Try again after the fight."
  end
end

-- One at a time with a pause, and none once a fight starts. send returns
-- "again" when the game said "too fast", and false when it refused.
-- done is told "all", "fight", "refused", or "changed" once valid says no.
function UI:Queue(lines, send, done, valid)
  self.sending = true
  local i, tries = 1, 0
  local function finish(how)
    self.sending = false
    done(how)
  end
  local function step()
    if valid and not valid() then return finish("changed") end
    if i > #lines then return finish("all") end
    if inFight() then return finish("fight") end
    local ok, answer = pcall(send, lines[i])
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
  local result = C_ChatInfo.SendAddonMessage(PREFIX, part, channel())
  if result == false then return false end
  if type(result) == "number" and result ~= 0 then
    -- 3 and 8 are the game's two ways to say "too many messages".
    return (result == 3 or result == 8) and "again" or false
  end
end

function UI:Send()
  if self.sending then return end  -- a double click sends once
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
  self:Remember()
  self.count = (self.count or 0) + 1
  local id = Plan.NewId(self.count, GetServerTime and GetServerTime() or time(), me(), self.mine and self.mine.from.id)
  local plan, names = self.plan, {}
  for seat, name in pairs(self.names) do names[seat] = name end
  local out = { plan = plan, names = names, stamp = now, from = { id = id, rank = self:RankOf(me()) }, have = { [me()] = true }, said = {} }
  self.out = out
  self:Refresh()
  self:Status("Sending...")
  return self:Queue(Plan.Pack(plan, names, id), sendPart, function(how)
    self.out = nil
    local beaten = self.mine and not Plan.Replaces(out.from, self.mine.from)
    if how == "all" and not beaten then self.mine = out end
    self:Refresh()
    -- Somebody else's plan came in meanwhile and is the one that counts.
    if self.mine and self.mine.id and not self.mine.told then
      if inFight() then self.cardWaiting = true else self:ShowMine() end
    elseif self.mine and self.card and self.card:IsShown() and not inFight() then
      self:ShowOwn(self.mine.plan, self.mine.names, self.mine.id)
    end
    if beaten then return end  -- the window already says whose plan counts
    if how == "all" then return self:ShowHave() end
    self:Status(how == "fight" and "A fight started. Send the plan again after it." or "The game refused part of the plan. Send it again.")
  end)
end

function UI:Post()
  if self.sending then return end
  local problem = not self.plan and "Open a plan first." or cannotSend()
  if problem then return self:Status(problem) end
  -- Raid chat never contradicts the cards without a second press for exactly this.
  local mine, now = self.mine, stamp(self.plan, self.names)
  local asked = mine and mine.from.id .. "\n" .. now
  if mine and mine.plan.encounter == self.plan.encounter and stamp(mine.plan, mine.names) ~= now and self.surePost ~= asked then
    self.surePost = asked
    return self:Status("The raid's cards show another plan than this one. Send yours first, or press again to post it anyway.")
  end
  self.surePost = nil
  local chat = C_ChatInfo and C_ChatInfo.SendChatMessage or SendChatMessage
  return self:Queue(Plan.ChatLines(self.plan, self.names, function(name) return self:Say(name) end), function(line) chat(line, channel()) end, function(how)
    self:Status(how == "all" and "Posted in " .. channel():lower() .. " chat." or how == "fight" and "A fight started, so the rest was not posted."
      or how == "changed" and "The plan changed, so posting stopped. Raid chat may name old jobs."
      or "The game refused the rest of the lines.")
  end, function()
    -- Another plan on the cards, somebody left, another name or boss: no old jobs in chat.
    return self.mine == mine and stamp(self.plan, self.names) == now
  end)
end

-- How many people have the version that was sent last, and which of the people
-- with a job are missing. After a change nothing old is counted.
function UI:ShowHave()
  if self.sending then return end
  if self:Behind() then return self:Status("You changed the plan. The raid still has the old one until you send it.") end
  local mine, have, read, missing = self.mine, 0, 0, {}
  if not mine or not mine.have then return end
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
end

-- Tells the leader "it is on my screen" (G) or "I pressed Got it" (R). During a
-- fight it waits, and when the game says "too fast" it tries again.
local function answer(kind, id, tries)
  if not id or UI.deaf then return end
  if inFight() then
    if UI.owed ~= "R:" .. id then UI.owed = kind .. ":" .. id end
    return
  end
  local ok, result = pcall(sendPart, kind .. ":" .. id)
  if ok and result == "again" and (tries or 0) < TRIES then
    after(SLOW, function() answer(kind, id, (tries or 0) + 1) end)
  end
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
  if sender == me() then return end
  -- Only the leader or an assistant can put a plan on somebody's screen.
  -- Read the raid again before saying no: they may have been promoted just now.
  if (self:RankOf(sender) or 0) < 1 then self:ReadRaid() end
  if (self:RankOf(sender) or 0) < 1 then return end
  local now = GetTime()
  local plan, names, id = Plan.Take(self.waiting, sender, message, now)
  if not plan then return end
  -- The leader's game may write a name differently from ours.
  for seat, name in pairs(names) do names[seat] = (self:Person(name) or { name = name }).name end
  local from = { id = id, rank = self:RankOf(sender) }
  -- Also the same plan a second time.
  if self.mine and not Plan.Replaces(from, self.mine.from) then return end
  local ours = self.mine and self.mine.have or self.out
  self.mine = { plan = plan, names = names, id = id, from = from }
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
  local own = mine.plan.text .. table.concat(self:CardLines(mine.plan, mine.names, me()), "\n")
  local quiet = own == self.readOwn and whole ~= self.readWhole and not (self.card and self.card:IsShown())
  if not quiet and not self:ShowOwn(mine.plan, mine.names, mine.id) then return end
  self.readOwn, self.readWhole = own, whole
  -- Only now does the leader hear that it arrived. Not all at the same moment:
  -- forty answers at once is a lot.
  if mine.id and not mine.told then
    mine.told = true
    after(math.random() * 2, function() answer("G", mine.id) end)
  end
end

-- "My own card" in the leader's window. If the raid has another plan than the
-- window shows, or none yet, the card says so.
function UI:ShowDraft()
  local mine = self.mine
  if not self.plan then return end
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

local function box(parent, r, g, b, a)
  local t = parent:CreateTexture(nil, "BACKGROUND")
  t:SetAllPoints(parent)
  t:SetColorTexture(r, g, b, a or 1)
  return t
end

local function words(parent, font, color)
  local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlight")
  fs:SetJustifyH("LEFT")
  if color then fs:SetTextColor(color[1], color[2], color[3]) end
  return fs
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
  box(f, 0.05, 0.055, 0.075, 0.97)
  local top = f:CreateTexture(nil, "BORDER")
  top:SetPoint("TOPLEFT")
  top:SetPoint("TOPRIGHT")
  top:SetHeight(2)
  top:SetColorTexture(ORANGE[1], ORANGE[2], ORANGE[3])
  local ok, close = pcall(CreateFrame, "Button", nil, f, "UIPanelCloseButton")
  if ok and close then
    close:SetPoint("TOPRIGHT", 0, -2)
    close:SetScript("OnClick", function() f:Hide() end)
    f.close = close
  end
  f:Hide()
  if name and UISpecialFrames then table.insert(UISpecialFrames, name) end
  return f
end

local function button(parent, text, width, main, onClick)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(width, 28)
  local back = main and box(b, ORANGE[1], ORANGE[2], ORANGE[3]) or box(b, 0.13, 0.14, 0.18)
  b:SetScript("OnEnter", function() back:SetAlpha(0.8) end)
  b:SetScript("OnLeave", function() back:SetAlpha(1) end)
  local label = words(b, "GameFontHighlight", main and { 0.08, 0.05, 0 } or WHITE)
  label:SetPoint("CENTER")
  label:SetText(text)
  b.label = label
  b:SetScript("OnClick", safe(onClick))
  return b
end

-- The room from above: its outline, the boss, the spots, and "you" in orange.
-- moment: shows where the groups stand then. moves: where "you" go during the
-- fight, as numbers, each with a line from the usual place.
local function map(parent, width, height)
  local m = CreateFrame("Frame", nil, parent)
  m:SetSize(width, height)
  box(m, 0.09, 0.1, 0.13)
  m.dots, m.lines, m.paths = {}, {}, {}
  function m:Draw(plan, mine, moment, moves)
    local all, paths = {}, {}
    for _, e in ipairs(#plan.enemies > 0 and plan.enemies or { { label = "Boss", x = 0, y = 0 } }) do
      all[#all + 1] = { label = e.label, x = e.x, y = e.y, boss = true, friend = e.friend }
    end
    for _, s in ipairs(plan.spots) do
      local p = Plan.Stand(s, moment)
      all[#all + 1] = { label = s == mine and "You" or s.label, x = p.x, y = p.y, here = s == mine }
      if p ~= s then paths[#paths + 1] = { s, p } end
    end
    for _, job in ipairs(plan.jobs) do
      if moment and job.at and job.moment == moment then all[#all + 1] = { label = job.label, x = job.at.x, y = job.at.y, own = true } end
    end
    local seen = {}
    for _, to in ipairs(moves or {}) do
      if not seen[to.number] then
        seen[to.number] = true
        all[#all + 1] = { label = to.number, x = to.x, y = to.y, number = true }
      end
      if to.from then paths[#paths + 1] = { to.from, to } end
    end
    local minX, maxX, minY, maxY = 0, 0, 0, 0
    for _, list in ipairs({ plan.spots, plan.floor, all }) do
      for _, s in ipairs(list) do
        minX, maxX = math.min(minX, s.x), math.max(maxX, s.x)
        minY, maxY = math.min(minY, s.y), math.max(maxY, s.y)
      end
    end
    local scale = math.min((width - 24) / math.max(1, maxX - minX), (height - 24) / math.max(1, maxY - minY))
    local left, top = (width - (maxX - minX) * scale) / 2, (height - (maxY - minY) * scale) / 2
    local function at(s) return left + (s.x - minX) * scale, -(top + (s.y - minY) * scale) end
    if self.CreateLine then
      for i, a in ipairs(plan.floor) do
        local line = self.lines[i]
        if not line then
          line = self:CreateLine(nil, "BORDER")
          line:SetThickness(1.5)
          line:SetColorTexture(0.36, 0.39, 0.46)
          self.lines[i] = line
        end
        local ax, ay = at(a)
        local bx, by = at(plan.floor[i + 1] or plan.floor[1])
        line:SetStartPoint("TOPLEFT", self, ax, ay)
        line:SetEndPoint("TOPLEFT", self, bx, by)
        line:Show()
      end
    end
    for i = #plan.floor + 1, #self.lines do self.lines[i]:Hide() end
    if self.CreateLine then
      for i, path in ipairs(paths) do
        local line = self.paths[i]
        if not line then
          line = self:CreateLine(nil, "BORDER")
          line:SetThickness(2)
          line:SetColorTexture(1, 0.5, 0, 0.45)
          self.paths[i] = line
        end
        local ax, ay = at(path[1])
        local bx, by = at(path[2])
        line:SetStartPoint("TOPLEFT", self, ax, ay)
        line:SetEndPoint("TOPLEFT", self, bx, by)
        line:Show()
      end
    end
    for i = #paths + 1, #self.paths do self.paths[i]:Hide() end
    for i, s in ipairs(all) do
      local d = self.dots[i]
      if not d then
        d = { dot = self:CreateTexture(nil, "ARTWORK"), text = words(self, "GameFontHighlightSmall") }
        self.dots[i] = d
      end
      local color = s.friend and { 0.3, 0.8, 0.45 } or s.boss and { 0.85, 0.25, 0.25 } or (s.here or s.own) and ORANGE or s.number and { 0.42, 0.21, 0 } or { 0.45, 0.48, 0.56 }
      local size = s.boss and 18 or (s.here or s.number) and 16 or 10
      d.dot:SetSize(size, size)
      d.dot:SetColorTexture(color[1], color[2], color[3])
      d.dot:ClearAllPoints()
      local x, y = at(s)
      d.dot:SetPoint("CENTER", self, "TOPLEFT", x, y)
      -- A name goes away from the middle, and an enemy's to the side where
      -- nobody stands, so no name covers another dot.
      d.text:ClearAllPoints()
      if s.number then
        d.text:SetPoint("CENTER", d.dot, "CENTER", 0, 0)
      elseif s.boss then
        local right = false
        for _, p in ipairs(plan.spots) do
          local px, py = at(p)
          if math.abs(py - y) < 16 and px > x and px - x < 90 then right = true end
        end
        d.text:SetPoint(right and "RIGHT" or "LEFT", d.dot, right and "LEFT" or "RIGHT", right and -4 or 4, 0)
      elseif s.y < 0 and y < -16 then
        d.text:SetPoint("BOTTOM", d.dot, "TOP", 0, 2)
      else
        d.text:SetPoint("TOP", d.dot, "BOTTOM", 0, -2)
      end
      d.text:SetText(tostring(s.label))
      d.dot:Show()
      d.text:Show()
    end
    for i = #all + 1, #self.dots do
      self.dots[i].dot:Hide()
      self.dots[i].text:Hide()
    end
  end
  return m
end

local function classColor(class)
  local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class or ""]
  if c then return c.r, c.g, c.b end
  return WHITE[1], WHITE[2], WHITE[3]
end

-- The leader's window ------------------------------------------------------------

function UI:Build()
  if self.main then return self.main end
  local f = window("WowCoachPlanWindow", 820, 560)
  self.main = f
  f.title = words(f, "GameFontNormalLarge", WHITE)
  f.title:SetPoint("TOPLEFT", 18, -16)
  f.sub = words(f, "GameFontHighlightSmall", GREY)
  f.sub:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", 0, -4)

  f.paste = CreateFrame("EditBox", nil, f)
  f.paste:SetSize(784, 26)
  f.paste:SetPoint("BOTTOMLEFT", 18, 82)
  f.paste:SetFontObject("ChatFontNormal")
  f.paste:SetAutoFocus(false)
  f.paste:SetMaxLetters(0)
  f.paste:SetTextInsets(8, 8, 0, 0)
  box(f.paste, 0.09, 0.1, 0.13)
  f.paste:SetScript("OnEscapePressed", function(edit) edit:ClearFocus() end)
  f.paste:SetScript("OnTextChanged", safe(function(edit)
    local text = edit:GetText() or ""
    if text == "" then return end
    local plan, problem = self:Open(text)
    edit:SetText("")
    edit:ClearFocus()
    if plan then self:Refresh() else self:Status(problem) end
  end))
  f.pasteHint = words(f, "GameFontDisableSmall")
  f.pasteHint:SetPoint("BOTTOMLEFT", f.paste, "TOPLEFT", 0, 4)
  f.pasteHint:SetText("Paste a plan from the website here")

  f.map = map(f, 280, 250)
  f.map:SetPoint("TOPRIGHT", -18, -64)
  -- A plan can move groups at a moment: one step for each of those.
  f.before = button(f, "<", 28, false, function() self:Step(-1) end)
  f.before:SetPoint("TOPLEFT", f.map, "BOTTOMLEFT", 0, -6)
  f.next = button(f, ">", 28, false, function() self:Step(1) end)
  f.next:SetPoint("TOPRIGHT", f.map, "BOTTOMRIGHT", 0, -6)
  f.now = words(f, "GameFontHighlight")
  f.now:SetPoint("TOPLEFT", f.map, "BOTTOMLEFT", 36, -13)
  f.now:SetWidth(208)
  f.now:SetWordWrap(false)
  f.now:SetJustifyH("CENTER")
  f.mapNote = words(f, "GameFontDisableSmall")
  f.mapNote:SetPoint("TOPLEFT", f.map, "BOTTOMLEFT", 0, -42)
  f.mapNote:SetWidth(280)
  f.mapNote:SetText("Places to start from. Move them on the website if your raid stands elsewhere.")
  f.rows, f.from = {}, 0
  f.more = words(f, "GameFontDisableSmall")
  f.more:SetPoint("TOPLEFT", 18, -64 - ROWS * 24)
  f:EnableMouseWheel(true)
  f:SetScript("OnMouseWheel", safe(function(_, delta)
    f.from = f.from - delta
    self:Refresh()
  end))

  f.send = button(f, "Show everyone their job", 200, true, function() self:Send() end)
  f.send:SetPoint("BOTTOMLEFT", 18, 40)
  f.post = button(f, "Post in raid chat", 150, false, function() self:Post() end)
  f.post:SetPoint("LEFT", f.send, "RIGHT", 10, 0)
  f.own = button(f, "My own card", 120, false, function()
    self:ShowDraft()
  end)
  f.own:SetPoint("LEFT", f.post, "RIGHT", 10, 0)
  f.status = words(f, "GameFontHighlightSmall", GREY)
  f.status:SetPoint("BOTTOMLEFT", 18, 12)
  f.status:SetWidth(784)

  -- The list of people that opens under a seat.
  f.people = CreateFrame("Frame", nil, f)
  f.people:SetFrameStrata("FULLSCREEN_DIALOG")
  f.people:EnableMouse(true)
  box(f.people, 0.12, 0.13, 0.17)
  f.people.buttons = {}
  f.people:Hide()
  return f
end

-- Nothing is said during a fight: the last word comes after it.
function UI:Status(text)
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
      b:SetSize(170, 20)
      b.text = words(b, "GameFontHighlightSmall")
      b.text:SetPoint("LEFT", 8, 0)
      p.buttons[i] = b
    end
    local now = Plan.SeatOf(self.names, person.name)
    b:ClearAllPoints()
    b:SetPoint("TOPLEFT", 6 + math.floor((i - 1) / 20) * 172, -6 - ((i - 1) % 20) * 20)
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
  p:SetSize(12 + 172 * math.max(1, math.ceil(#list / 20)), 12 + 20 * math.min(20, math.max(1, #list)))
  p:ClearAllPoints()
  p:SetPoint("TOPLEFT", row, "TOPRIGHT", 4, 0)
  p:Show()
end

-- What the leader's map can show: the usual places, then every moment at which
-- somebody stands elsewhere.
function UI:Views()
  local out = { false }
  for _, moment in ipairs(self.plan.moments) do
    local moved = next(moment.moves) ~= nil
    for _, job in ipairs(self.plan.jobs) do moved = moved or job.at and job.moment == moment end
    if moved then out[#out + 1] = moment end
  end
  return out
end

function UI:Step(by)
  if not self.plan then return end
  self.view = ((self.view or 1) - 1 + by) % #self:Views() + 1
  self:Refresh()
end

function UI:Refresh()
  local f = self:Build()
  f.people:Hide()
  local plan = self.plan
  if not plan then
    f.title:SetText("Raid plan")
    f.sub:SetText("Make a plan on the website, copy it, and paste it below.")
    for _, part in ipairs({ f.map, f.before, f.next, f.now, f.mapNote }) do part:Hide() end
    for _, row in ipairs(f.rows) do row:Hide() end
    return
  end
  f.title:SetText(plan.boss)
  local seats = Plan.Seats(plan)
  f.sub:SetText(#seats == 0 and "Nobody needs a job of their own for this boss. Everybody gets the places and the plan."
    or string.format("%d in the group. %d jobs need a name. Click a name to change it.", #self.raid, #seats))
  f.send.label:SetText(#seats == 0 and "Show everyone the plan" or self:Behind() and "Send the changes" or "Show everyone their job")
  if self.viewed ~= plan then self.viewed, self.view = plan, 1 end
  local views = self:Views()
  local moment = views[self.view] or nil
  f.map:Show()
  -- Without the picture the list of names still works.
  local drawn = pcall(f.map.Draw, f.map, plan, nil, moment)
  f.map:SetShown(drawn)
  f.mapNote:SetShown(drawn)
  for _, part in ipairs({ f.before, f.next, f.now }) do part:SetShown(drawn and #views > 1) end
  f.now:SetText(moment and moment.title or "The usual places")
  f.from = math.max(0, math.min(f.from, #seats - ROWS))
  f.more:SetText(#seats > ROWS and string.format("%d to %d of %d. Scroll for the rest.", f.from + 1, f.from + ROWS, #seats) or "")
  local shown = math.min(ROWS, #seats)
  for i = 1, shown do
    local seat = seats[i + f.from]
    local row = f.rows[i]
    if not row then
      row = CreateFrame("Button", nil, f)
      row:SetSize(490, 22)
      row:SetPoint("TOPLEFT", 18, -64 - (i - 1) * 24)
      box(row, 0.09, 0.1, 0.13)
      row.seat = words(row, "GameFontHighlightSmall")
      row.seat:SetPoint("LEFT", 8, 0)
      row.name = words(row, "GameFontHighlight")
      row.name:SetPoint("LEFT", 74, 0)
      row.name:SetWidth(156)
      row.name:SetWordWrap(false)
      row.job = words(row, "GameFontHighlightSmall", GREY)
      row.job:SetPoint("LEFT", 236, 0)
      row.job:SetWidth(248)
      row.job:SetWordWrap(false)
      f.rows[i] = row
    end
    local color, name = ROLE_COLOR[seat:sub(1, 1)], self.names[seat]
    local person, labels = name and self:Person(name), {}
    for _, job in ipairs(Plan.JobsOf(plan, seat)) do labels[#labels + 1] = job.label end
    row.seat:SetText(Plan.SeatName(seat))
    row.seat:SetTextColor(color[1], color[2], color[3])
    row.name:SetText(not name and "Nobody yet" or self:Say(name) .. (person and person.offline and " (offline)" or person and person.guess and " ?" or ""))
    if person and not person.offline then row.name:SetTextColor(classColor(person.class)) else row.name:SetTextColor(1, 0.4, 0.3) end
    row.job:SetText(table.concat(labels, ", "))
    row:SetScript("OnClick", safe(function() self:ShowPeople(seat, row) end))
    row:Show()
  end
  for i = shown + 1, #f.rows do f.rows[i]:Hide() end
  -- A card opened from this window follows every change until the plan is sent.
  if self.card and self.card:IsShown() and self.card.draft and not inFight() then self:ShowDraft() end
end

function UI:Show()
  if inFight() then return say("the raid plan opens after the fight.") end
  self.leading = true
  if not self.plan and db().text then self:Open(db().text) end
  local ok, err = pcall(function() self:Build():Show() end)
  if not ok then
    if geterrorhandler then pcall(geterrorhandler(), err) end
    return say("the plan window doesn't open in this version of the game. The text for Discord on the website still works.")
  end
  self:RaidChanged()
  self:Refresh()
  if not self.sending and not self:Behind() then self:ShowHave() end
  if self.deaf then self:Status("The game didn't let WowCoach use its message channel, so sending won't work. Turn off an addon you don't need and reload.") end
end

-- A raider's card ------------------------------------------------------------------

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
    local head = "|cffff8000" .. moment.title .. "|r  "
    for _, job in ipairs(jobs) do
      if job.moment == moment then
        lines[#lines + 1] = head .. job.label .. (job.hint ~= "" and ", " .. job.hint or "") .. (goes[moment] and ". " .. goes[moment] or "")
        goes[moment] = nil
      end
    end
    if goes[moment] then lines[#lines + 1] = head .. goes[moment] end
  end
  local own = #lines
  for _, moment in ipairs(plan.moments) do
    if moment.note ~= "" then lines[#lines + 1] = "|cff9aa0b0" .. moment.title .. "|r  " .. moment.note end
  end
  return lines, seat, spot, own, moves
end

-- check: a card of its own for "/wowcoach plancheck", never the raider's real one.
function UI:ShowCard(plan, names, name, id, check, draft)
  local key = check and "checkCard" or "card"
  local c = self[key]
  if not c then
    c = window(check and "WowCoachPlanCheck" or "WowCoachPlanCard", 380, 330)
    c.boss = words(c, "GameFontHighlightSmall", GREY)
    c.boss:SetPoint("TOPLEFT", 18, -16)
    c.you = words(c, "GameFontNormalLarge", ORANGE)
    c.you:SetPoint("TOPLEFT", c.boss, "BOTTOMLEFT", 0, -4)
    c.map = map(c, 344, 150)
    c.map:SetPoint("TOPLEFT", 18, -62)
    c.jobs = words(c, "GameFontHighlight", WHITE)
    c.jobs:SetPoint("TOPLEFT", c.map, "BOTTOMLEFT", 0, -10)
    c.jobs:SetWidth(344)
    c.jobs:SetSpacing(4)
    c.ok = button(c, "Got it", 100, true, function()
      c:Hide()
      if c.planId then answer("R", c.planId) end
    end)
    c.ok:SetPoint("BOTTOMRIGHT", -18, 14)
    self[key] = c
  end
  c.planId, c.draft = id or false, draft or false
  local lines, seat, spot, own, moves = self:CardLines(plan, names, name)
  c.boss:SetText(check and "Only a check, not your job" or plan.boss .. (draft and ". " .. draft or ""))
  -- An open job, or a seat somebody with another role took, has no fitting name.
  local role = Plan.RoleOf(nil, UnitGroupRolesAssigned and UnitGroupRolesAssigned("player"), select(2, UnitClass("player")))
  c.you:SetText(self:Say(name) .. (seat and not Plan.IsOpen(seat) and seat:sub(1, 1) == role and ", " .. Plan.SeatName(seat) or ""))
  -- Without the picture the words move up and stay readable.
  local drawn = pcall(c.map.Draw, c.map, plan, spot, nil, moves)
  c.map:SetShown(drawn)
  c.jobs:ClearAllPoints()
  if drawn then c.jobs:SetPoint("TOPLEFT", c.map, "BOTTOMLEFT", 0, -10) else c.jobs:SetPoint("TOPLEFT", 18, -62) end
  local above = drawn and 272 or 112
  local function tall(n)
    local ok, height = pcall(c.jobs.GetStringHeight, c.jobs)
    return ok and tonumber(height) or n * 34
  end
  -- The height the text really takes, long lines wrapped. If it is too much
  -- for the screen, the raid's notes go first and your own jobs always stay.
  local count, height = #lines, 0
  repeat
    c.jobs:SetText(table.concat(lines, "\n", 1, count) .. (count < #lines and "\nThe rest is in raid chat." or ""))
    height = above + math.max(36, tall(count))
    count = count - 1
  until height <= CARD or count < own
  c:SetHeight(height)
  c:Show()
  return lines
end

function UI:FightStarted()
  if self.card then self.card:Hide() end
  if self.checkCard then self.checkCard:Hide() end
  if self.main then self.main:Hide() end
end

function UI:FightEnded()
  if inFight() then return end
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
    answer(kind, id)
  end
  self:ShowWaiting()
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
  if inFight() then return say("the check runs after the fight.") end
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
    try("your card", function() self:ShowCard(example, {}, me(), nil, true); return self.checkCard:GetHeight() end)
  else
    row("the map and your card", false, "paste a plan first, then check again")
  end
  try("seeing a boss fight", function() return (C_InstanceEncounter and C_InstanceEncounter.IsEncounterInProgress or IsEncounterInProgress) ~= nil end)
  if not (IsInGroup and IsInGroup()) then return sayLater("|cffffd100not checked|r  messages: join a group with somebody, then check again") end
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
    if not self.mine then say("nobody has sent a plan yet.")
    elseif inFight() then say("your card opens after the fight.")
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

function UI:ClickText() return self.mine and not self.mine.over and not mayLead() and "your job" or "raid plan" end

local events = CreateFrame("Frame")
UI.eventFrame = events
local HANDLERS = {
  CHAT_MSG_ADDON = function(...) UI:OnMessage(...) end,
  GROUP_ROSTER_UPDATE = function()
    -- Out of the group: a click no longer shows the job you had there.
    if UI.mine and IsInGroup and not IsInGroup() then UI.mine.over = true end
    UI:RaidChanged()
  end,
  PLAYER_REGEN_DISABLED = function() UI:FightStarted() end,
  ENCOUNTER_START = function() UI.encounter = true; UI:FightStarted() end,
  ENCOUNTER_END = function() UI.encounter = false; UI:FightEnded() end,
  -- After a reload or a loading screen the game says whether a boss is active.
  PLAYER_ENTERING_WORLD = function() UI.encounter = encounterNow() end,
  PLAYER_REGEN_ENABLED = function() UI:FightEnded() end,
}
events:SetScript("OnEvent", safe(function(_, event, ...) HANDLERS[event](...) end))
for event in pairs(HANDLERS) do pcall(events.RegisterEvent, events, event) end
if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
  -- 0 and 1 mean it works; the game allows only so many of these at once.
  local ok, result = pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
  UI.deaf = not ok or result == false or (type(result) == "number" and result > 1)
else
  UI.deaf = true
end
