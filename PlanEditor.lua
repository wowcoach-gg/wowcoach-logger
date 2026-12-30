-- Changing a raid plan in the game: moving groups and drawing on the map,
-- moments, notes, jobs and groups. Every change is made on the plan's own text
-- (Plan.Edit), so what the leader made is a plan like one from the website: it
-- can be sent, saved, copied out and pasted anywhere.

local _, ns = ...
ns = ns or {}
local Plan, UI, Kit = ns.Plan, ns.PlanUI, ns.PlanKit
if not UI or not Kit then return end

local Edit = Plan.Edit
local box, edges, words, button, safe = Kit.box, Kit.edges, Kit.words, Kit.button, Kit.safe
local INK, PANEL, RAISED, ORANGE, WHITE, GREY = Kit.INK, Kit.PANEL, Kit.RAISED, Kit.ORANGE, Kit.WHITE, Kit.GREY
local LEFT, RIGHT = Kit.LEFT, Kit.RIGHT
local JOBS, GROUPS = 4, 7   -- rows shown at once
local UNDO = 40             -- changes that can be taken back

-- One line under the map. It is cut off when it gets longer than about 90 letters.
local HINTS = {
  move = "Drag anything to move it. Right-click words, signs or drawings to remove them.",
  A = "Press where the arrow begins, let go where it points. Right-click removes it.",
  L = "Press and draw. Right-click a drawing to remove it.",
  C = "Press in the middle and pull it wide. Right-click a circle to remove it.",
  T = "Click, type, press Enter. Click words to change them, drag to move, right-click to remove.",
  M = "Click where the sign goes, once each on a map. Right-click a sign to remove it.",
}

-- Changing ---------------------------------------------------------------------

-- What is still being typed counts, whatever the leader clicks next.
function UI:Commit()
  local field = self.typing
  self.typing = nil
  if field then field:ClearFocus() end
end

-- The names after rows moved. An open job is called by its row: where says which
-- row it has now. Every other seat keeps its name.
-- given: the one seat whose job, with its person, went to another.
local function moved(names, where, given)
  local out = {}
  for seat, name in pairs(names or {}) do
    local at = given and seat == given[1] and given[2] or seat
    if Plan.IsOpen(seat) and where then
      local to = where[tonumber(seat:sub(2))]
      at = to and Plan.OPEN .. to
    end
    if at then out[at] = name end
  end
  if given then out[given[2]] = (names or {})[given[1]] end   -- whoever had that seat before has no job there now
  return out
end

local function last(plan, names)
  local all, key = WowCoachPlanDB.last, tostring(plan.encounter)
  if names then
    all[key] = names
    UI:Unkeep(plan)   -- other names than those on their way
  end
  return all[key]
end

-- A drag that was broken off: the copy that moved with the mouse goes.
function UI:Cancel()
  local press = self.press
  self.press = nil
  if self.main then self.main.map.draft = false end
  if press and self.plan and (press.group or press.job or press.mark) then
    self.plan = Plan.Read(self.plan.text)
    self.viewed = self.plan
  end
end

-- fn changes the rows of the plan and may return words for the leader instead:
-- then nothing changes. True when the plan is a new one.
function UI:Change(fn)
  -- What was typed when a fight began is still saved.
  if not self.plan or Kit.inFight() and not self.saving then return end
  local doc = Edit.Open(self.plan.text)
  local problem = fn(doc) or Edit.Problem(doc)
  local plan
  if not problem then
    plan, problem = Plan.Read(Edit.Text(doc))
  end
  if not plan then
    self:Refresh()
    if problem ~= "" then self:Status(problem) end
    return
  end
  if plan.text == self.plan.text then return end
  self:Before(doc.kept, nil, doc.given)
  if doc.kept or doc.given then
    -- Those on their way are kept when they have arrived, for the same jobs.
    local out = self.out
    local keep = self:OnTheWay(plan)
    if last(plan) then last(plan, moved(last(plan), doc.kept, doc.given)) end
    if keep then out.keep = moved(keep, doc.kept, doc.given) end
  end
  self:Use(plan, moved(self.names, doc.kept, doc.given))
  return true
end

-- For Undo: the plan and who had what. kept: where each open job went.
function UI:Before(kept, other, given)
  self.history = self.history or {}
  -- Also the names on their way, for this version's rows: they count if they arrive.
  local keep = self:OnTheWay(self.plan)
  table.insert(self.history, { text = self.plan.text, names = moved(self.names), last = moved(last(self.plan)), out = keep and self.out, keep = keep and moved(keep), kept = kept, other = other, given = given })
  if #self.history > UNDO then table.remove(self.history, 1) end
end

function UI:Use(plan, names)
  local saved = WowCoachPlanDB.plans[tostring(plan.encounter)]
  self:Keep(plan, saved and saved.base or plan.text)
  self.names = Plan.Fill(plan, self.raid, names)
  self.view = math.min(self.view or 1, #plan.moments + 1)
  self.viewed = plan
  self:Refresh()
  self:Status(self:Behind() and "Changed. The raid still has the old plan until you send it." or "")
end

-- Somebody was chosen for a job: Undo keeps that, back to where the job was new.
function UI:Picked(seat, name)
  for i = #(self.history or {}), 1, -1 do
    local was, from = self.history[i], seat
    if was.other then return end
    if was.given and seat == was.given[2] then from = was.given[1]
    elseif Plan.IsOpen(seat) and was.kept then
      from = nil
      for old, new in pairs(was.kept) do if Plan.OPEN .. new == seat then from = Plan.OPEN .. old end end
    end
    local plan = from and Plan.Read(was.text)
    if not plan or #Plan.JobsOf(plan, from) == 0 then return end
    -- Only with the role they have now: Put would give them another one.
    local person = self:Person(name)
    if not person or not Plan.Fits(plan, from, person.role) then return end
    local names, cannot = Plan.Put(plan, self.raid, was.names or {}, from, name)
    if cannot then return end
    was.names, was.last, was.keep, seat = names, moved(names), nil, from
  end
end

function UI:Undo()
  self:Commit()
  local was = self.history and table.remove(self.history)
  local plan = was and Plan.Read(was.text)
  if not plan then return self:Status("There is nothing to undo.") end
  -- The names kept for next week change only if a job changed its seat: after
  -- any other change they still belong to the same ones.
  local seats = was.other or #plan.jobs ~= #self.plan.jobs
  for i, job in ipairs(plan.jobs) do seats = seats or job.seat ~= self.plan.jobs[i].seat end
  if seats then
    last(plan, was.keep and was.out.done and was.keep or was.last or {})
    if was.keep and was.out == self.out then self.out.keep = was.keep end
  end
  local saved = WowCoachPlanDB.plans[tostring(plan.encounter)]
  if was.base and saved then saved.base = was.base end   -- another plan was pasted over this one
  self:Reframe()
  self:Use(plan, was.names or was.last)
end

-- Another plan in the editor: the map fits itself to it again, then stays.
function UI:Reframe()
  local map = self.main and self.main.map
  if map and map.hold then map.hold, map.x1, map.y1, map.scale = true, false, false, false end
end

function UI:StartOver()
  self:Commit()
  local saved = WowCoachPlanDB.plans[tostring(self.plan.encounter)]
  local plan = saved and Plan.Read(saved.base)
  if not plan or plan.text == self.plan.text then return self:Status("This is the plan as you pasted it.") end
  self:Before(nil, true)
  last(plan, self.Carry(self.plan, plan, last(plan)))
  self:Reframe()
  self:Use(plan, self.Carry(self.plan, plan, self.names))
  self:Status("Back to the plan as you pasted it. Undo brings your changes back.")
end

local function row() return UI.view and UI.view - 1 or 0 end

-- Fields -------------------------------------------------------------------------

local function field(parent, width, height, hint, many)
  local e = CreateFrame("EditBox", nil, parent)
  e:SetSize(width, height)
  e:SetFontObject("ChatFontNormal")
  pcall(function() e:SetFont((e:GetFont()), 12, "") end)
  e:SetAutoFocus(false)
  e:SetTextInsets(8, 8, many and 6 or 0, many and 6 or 0)
  if many then e:SetMultiLine(true) end
  box(e, INK[1], INK[2], INK[3])
  edges(e)
  e.hint = words(e, "GameFontHighlight", { 0.42, 0.44, 0.5 }, 12)
  e.hint:SetPoint(many and "TOPLEFT" or "LEFT", 8, many and -7 or 0)
  e.hint:SetText(hint)
  local function show() e.hint:SetShown((e:GetText() or "") == "" and UI.typing ~= e) end
  -- value: what the plan says now. save: gets what was typed.
  function e:Fill(value, save)
    self.value, self.save = value, save
    if UI.typing ~= self then
      self:SetText(value)
      self:SetCursorPosition(0)  -- a long text shows its beginning
    end
    show()
  end
  e:SetScript("OnEditFocusGained", function()
    UI.typing = e
    show()
  end)
  e:SetScript("OnEnterPressed", function() e:ClearFocus() end)
  e:SetScript("OnEscapePressed", function()
    e:SetText(e.value or "")
    e:ClearFocus()
  end)
  e:SetScript("OnEditFocusLost", safe(function()
    if UI.typing == e then UI.typing = nil end
    show()
    e:SetCursorPosition(0)
    local text = e:GetText() or ""
    if e.save and text ~= e.value then
      e.value = text
      UI.saving = true
      local ok, err = pcall(e.save, text)
      UI.saving = false
      if not ok then error(err, 0) end
    end
  end))
  return e
end

local function tool(parent, text, width, onClick)
  local b = button(parent, text, width, false, function()
    UI:Commit()
    onClick()
  end)
  b:SetSize(width, 24)
  b.on = CreateFrame("Frame", nil, b)
  b.on:SetAllPoints(b)
  edges(b.on, nil, ORANGE)
  b.on:Hide()
  return b
end

-- The panel ------------------------------------------------------------------------

function UI:BuildEditor()
  local f = self:Build()
  if f.editor then return f.editor end
  local level = f:GetFrameLevel() or 1

  -- Under the map: what the mouse does on it.
  local t = CreateFrame("Frame", nil, f)
  t:SetPoint("TOPLEFT", 0, -Kit.MAP - Kit.STEPS)
  t:SetSize(LEFT, Kit.HEIGHT - Kit.MAP - Kit.STEPS - Kit.FOOT)
  t:SetFrameLevel(level + 10)
  t:EnableMouse(true)
  box(t, PANEL[1], PANEL[2], PANEL[3])
  t.tools, t.signs, t.pens = {}, {}, {}
  local x = 16
  for _, one in ipairs({ { "move", "Move", 52 }, { "A", "Arrow", 56 }, { "L", "Draw", 52 }, { "C", "Circle", 56 }, { "T", "Words", 56 } }) do
    local b = tool(t, one[2], one[3], function() self:Tool(one[1]) end)
    b:SetPoint("TOPLEFT", x, -11)
    t.tools[one[1]] = b
    x = x + one[3] + 5
  end
  x = LEFT - 16
  for _, one in ipairs({ { "Start over", 76, function() self:StartOver() end }, { "Clear map", 74, function()
    self:Change(function(doc)
      for i = #doc.marks, 1, -1 do if doc.marks[i].moment == row() then table.remove(doc.marks, i) end end
    end)
  end }, { "Undo", 50, function() self:Undo() end } }) do
    local b = tool(t, one[1], one[2], one[3])
    b:SetPoint("TOPRIGHT", x - LEFT, -11)
    x = x - one[2] - 5
    t[one[1]] = b
  end
  for i = 1, 8 do
    local b = tool(t, "", 26, function() self:Tool("M", i) end)
    b:SetPoint("TOPLEFT", 16 + (i - 1) * 30, -42)
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(Kit.SIGN .. i)
    icon:SetSize(18, 18)
    icon:SetPoint("CENTER")
    t.signs[i] = b
  end
  for i, color in ipairs(Kit.PEN) do
    local b = tool(t, "", 26, function()
      self.pen = i
      if self.tool == "move" or self.tool == "M" then self.tool = "A" end
      self:DrawEditor()
    end)
    b:SetPoint("TOPLEFT", 272 + (i - 1) * 30, -42)
    local dot = b:CreateTexture(nil, "ARTWORK")
    dot:SetTexture(Kit.DISC)
    dot:SetVertexColor(color[1], color[2], color[3])
    dot:SetSize(14, 14)
    dot:SetPoint("CENTER")
    t.pens[i] = b
  end
  t.hint = words(t, "GameFontHighlight", GREY, 12)
  t.hint:SetPoint("TOPLEFT", 17, -78)
  t.hint:SetWidth(LEFT - 34)
  t.hint:SetWordWrap(false)

  -- Over the map: the mouse itself. It ends above the window's own buttons.
  local touch = CreateFrame("Frame", nil, f.map)
  touch:SetAllPoints(f.map)
  touch:SetFrameLevel(level + 8)
  touch:EnableMouse(true)
  touch.padMap = true
  touch:SetScript("OnMouseDown", safe(function(_, key) self:Press(key) end))
  touch:SetScript("OnMouseUp", safe(function() self:Release() end))
  touch:SetScript("OnUpdate", safe(function() self:Pull() end))
  t.touch = touch
  t.write = field(touch, 190, 24, "Words, then Enter")
  t.write:SetMaxLetters(Plan.MAX_WORDS)
  t.write:HookScript("OnEditFocusLost", function(e) e:Hide() end)
  t.write:Hide()

  -- In place of the job list: the words of the plan.
  local e = CreateFrame("Frame", nil, f.side)
  e:SetAllPoints(f.side)
  e:SetFrameLevel(level + 10)
  e:EnableMouse(true)
  box(e, PANEL[1], PANEL[2], PANEL[3])
  edges(e, "L")
  f.editor, e.under = e, t
  e.head = words(e, "GameFontHighlight", WHITE, 15)
  e.head:SetPoint("TOPLEFT", 18, -20)
  e.head:SetWidth(RIGHT - 60)
  e.head:SetWordWrap(false)
  local sub = words(e, "GameFontHighlight", GREY, 12)
  sub:SetPoint("TOPLEFT", 18, -41)
  sub:SetText("Saved as you go. The raid sees it when you send it.")
  e.copy = tool(e, "Copy the plan", 157, function() self:CopyOut() end)
  e.copy:SetPoint("BOTTOMLEFT", 18, 18)
  e.done = tool(e, "Done", 157, function() self:Edit(false) end)
  e.done:SetPoint("BOTTOMRIGHT", -18, 18)

  -- One moment.
  local m = CreateFrame("Frame", nil, e)
  m:SetPoint("TOPLEFT", 0, -62)
  m:SetSize(RIGHT, 480)
  e.moment = m
  m.title = field(m, 200, 26, "Name of the moment")
  m.title:SetPoint("TOPLEFT", 18, 0)
  m.when = field(m, 118, 26, "When, like 0:21")
  m.when:SetPoint("TOPRIGHT", -18, 0)
  local notes = words(m, "GameFontHighlight", GREY, 12)
  notes:SetPoint("TOPLEFT", 18, -35)
  notes:SetText("Notes for everybody")
  m.note = field(m, RIGHT - 36, 84, "What the raid should know or do here", true)
  m.note:SetPoint("TOPLEFT", 18, -54)
  m.note:SetMaxLetters(Plan.MAX_NOTE)
  local function addMoment()
    if #self.plan.moments >= Plan.MAX_MOMENTS then return self:Status("A plan holds " .. Plan.MAX_MOMENTS .. " moments.") end
    local at = row()
    local view = self.view
    self.view = at + 2
    if not self:Change(function(doc) Edit.AddMoment(doc, at) end) then
      local why = self.main.status:GetText()
      self.view = view
      self:Refresh()
      self:Status(why)
    end
  end
  x = 18
  for _, one in ipairs({
    { "Add moment", 92, addMoment },
    { "Earlier", 68, function() self:Shift(-1) end },
    { "Later", 60, function() self:Shift(1) end },
    { "Delete", 66, function()
      if #self.plan.moments < 2 then return self:Status("A plan needs at least one moment.") end
      self:Change(function(doc) Edit.RemoveMoment(doc, row()) end)
    end },
  }) do
    local b = tool(m, one[1], one[2], one[3])
    b:SetPoint("TOPLEFT", x, -146)
    x = x + one[2] + 13
    m[one[1]] = b
  end
  m.head = words(m, "GameFontHighlight", GREY, 12)
  m.head:SetPoint("TOPLEFT", 18, -184)
  m.rows, m.from = {}, 0
  for i = 1, JOBS do
    local r = CreateFrame("Frame", nil, m)
    r:SetPoint("TOPLEFT", 18, -202 - (i - 1) * 60)
    r:SetSize(RIGHT - 36, 56)
    r.label = field(r, 206, 25, "The job")
    r.label:SetPoint("TOPLEFT")
    r.hint = field(r, RIGHT - 36, 25, "A hint for whoever has it")
    r.hint:SetPoint("TOPLEFT", 0, -27)
    r.seat = tool(r, "", 84, function() self:ShowSeats(r) end)
    r.seat:SetPoint("TOPLEFT", 210, 0)
    r.gone = tool(r, "×", 26, function() self:Change(function(doc) Edit.RemoveJob(doc, r.job) end) end)
    r.gone:SetPoint("TOPRIGHT")
    m.rows[i], r.padRow = r, true
  end
  m.add = tool(m, "Add a job", 92, function()
    if #self.plan.jobs >= Plan.MAX_JOBS then return self:Status("A plan holds " .. Plan.MAX_JOBS .. " jobs.") end
    m.from = 1000
    self:Change(function(doc) Edit.AddJob(doc, row()) end)
  end)
  m.add:SetPoint("TOPLEFT", 18, -446)

  -- The start: how many the plan is for, and the groups.
  local g = CreateFrame("Frame", nil, e)
  g:SetPoint("TOPLEFT", 0, -62)
  g:SetSize(RIGHT, 480)
  e.setup = g
  local people = words(g, "GameFontHighlight", GREY, 12)
  people:SetPoint("TOPLEFT", 18, -2)
  people:SetText("The raid this plan is for")
  g.counts = {}
  for i, role in ipairs(Plan.ROLES) do
    local at, color = 18 + (i - 1) * 82, Kit.ROLE_COLOR[role]
    local name = words(g, "GameFontHighlight", color, 12)
    name:SetPoint("TOPLEFT", at, -24)
    name:SetText(Plan.ROLE_NAMES[role])
    for _, by in ipairs({ -1, 1 }) do
      local b = tool(g, by < 0 and "-" or "+", 22, function() self:Change(function(doc) return Edit.SetCount(doc, role, by) end) end)
      b:SetPoint("TOPLEFT", at + (by < 0 and 0 or 50), -42)
    end
    local n = words(g, "GameFontHighlight", WHITE, 14)
    n:SetPoint("CENTER", g, "TOPLEFT", at + 36, -54)
    g.counts[role] = n
  end
  g.head = words(g, "GameFontHighlight", GREY, 12)
  g.head:SetPoint("TOPLEFT", 18, -84)
  g.head:SetText("Groups, and who stands there")
  g.rows, g.from = {}, 0
  for i = 1, GROUPS do
    local r = CreateFrame("Frame", nil, g)
    r:SetPoint("TOPLEFT", 18, -104 - (i - 1) * 32)
    r:SetSize(RIGHT - 36, 28)
    r.label = field(r, 172, 26, "Name of the group")
    r.label:SetPoint("TOPLEFT")
    r.roles = {}
    for k, role in ipairs(Plan.ROLES) do
      local b = tool(r, role, 26, function() self:Change(function(doc) Edit.SetRole(doc, r.spot, role) end) end)
      b:SetSize(26, 26)
      b:SetPoint("TOPLEFT", 177 + (k - 1) * 29, 0)
      b:SetScript("OnEnter", function()
        if not GameTooltip then return end
        GameTooltip:SetOwner(b, "ANCHOR_TOP")
        GameTooltip:AddLine(Plan.ROLE_NAMES[role] .. (r.has[role] and " stands here" or ": click to put them here"))
        GameTooltip:Show()
      end)
      b:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
      r.roles[role] = b
    end
    r.gone = tool(r, "×", 26, function() self:Change(function(doc) return Edit.RemoveGroup(doc, r.spot) end) end)
    r.gone:SetSize(26, 26)
    r.gone:SetPoint("TOPRIGHT")
    g.rows[i], r.padRow = r, true
  end
  g.add = tool(g, "Add a group", 100, function()
    if #self.plan.spots + #self.plan.enemies >= Plan.MAX_SPOTS then return self:Status("The map holds " .. Plan.MAX_SPOTS .. " groups and bosses.") end
    g.from = 1000
    self:Change(function(doc) Edit.AddGroup(doc) end)
  end)
  g.add:SetPoint("TOPLEFT", 18, -104 - GROUPS * 32 - 4)
  g.moment = tool(g, "Add a moment", 110, addMoment)
  g.moment:SetPoint("TOPLEFT", 124, -104 - GROUPS * 32 - 4)
  for _, part in ipairs({ m, g }) do
    part.padList = part
    part:EnableMouseWheel(true)
    part:SetScript("OnMouseWheel", safe(function(_, delta)
      self:Commit()
      part.from = part.from - delta
      self:DrawEditor()
    end))
  end

  -- Who gets a job.
  local seats = CreateFrame("Frame", nil, f)
  seats:SetFrameStrata("FULLSCREEN_DIALOG")
  seats:SetClampedToScreen(true)
  seats:EnableMouse(true)
  box(seats, RAISED[1], RAISED[2], RAISED[3])
  edges(seats)
  seats.buttons = {}
  seats:Hide()
  e.seats = seats

  -- The whole plan as one line.
  local c = CreateFrame("Frame", nil, f)
  c:SetSize(460, 150)
  c:SetPoint("CENTER")
  c:SetFrameStrata("FULLSCREEN_DIALOG")
  c:EnableMouse(true)
  box(c, PANEL[1], PANEL[2], PANEL[3])
  edges(c)
  local title = words(c, "GameFontHighlight", WHITE, 15)
  title:SetPoint("TOPLEFT", 18, -16)
  title:SetText("Press Ctrl+C to copy the plan")
  local how = words(c, "GameFontHighlight", GREY, 12)
  how:SetPoint("TOPLEFT", 18, -38)
  how:SetWidth(424)
  how:SetText("The whole plan with your changes and drawings, without anybody's name.")
  c.line = CreateFrame("EditBox", nil, c)
  c.line:SetSize(424, 32)
  c.line:SetPoint("TOPLEFT", 18, -64)
  c.line:SetFontObject("ChatFontNormal")
  c.line:SetAutoFocus(false)
  c.line:SetMaxLetters(0)
  c.line:SetTextInsets(10, 10, 0, 0)
  box(c.line, INK[1], INK[2], INK[3])
  edges(c.line, nil, { 0.5, 0.27, 0.05 })
  c.line:SetScript("OnEscapePressed", function() c:Hide() end)
  -- Only for copying: what is typed into it goes away again.
  c.line:SetScript("OnTextChanged", function(line, typed)
    if typed then
      line:SetText(c.text)
      line:HighlightText()
    end
  end)
  c.close = tool(c, "Close", 90, function() c:Hide() end)
  c.close:SetPoint("BOTTOMRIGHT", -18, 14)
  c:Hide()
  e.out = c
  return e
end

function UI:Edit(on)
  if on == (self.editing or false) then return end
  if on and not self.plan then return end
  self:Commit()
  self:Cancel()
  self.editing = on
  local f = self.main
  if on then
    self:BuildEditor()
    self.tool, self.pen = "move", self.pen or 1
    f.editor.moment.from, f.editor.setup.from = 0, 0
  end
  if f.editor then
    f.editor:SetShown(on)
    f.editor.under:SetShown(on)
    f.editor.under.touch:SetShown(on)
    f.editor.under.write:Hide()
    f.editor.seats:Hide()
    f.editor.out:Hide()
  end
  f.map.draft = false
  f.map.hold = on
  f.edit.label:SetText(on and "Done" or "Edit")
  if f:IsShown() and self.plan then self:Refresh() end
end

-- From the plan itself: the notes of the moment in view, ready to type.
function UI:EditNote()
  if not self.editing then self:Edit(true) end
  if self.editing and row() > 0 then self.main.editor.moment.note:SetFocus() end
end

function UI:Tool(name, sign)
  self.tool, self.sign = name, sign or self.sign
  self.main.editor.under.write:Hide()
  self:DrawEditor()
end

function UI:Shift(by)
  local at = row()
  if at + by < 1 or at + by > #self.plan.moments then return end
  self.view = self.view + by
  -- Two moments that are the same: only the view goes on.
  if not self:Change(function(doc) Edit.MoveMoment(doc, at, by) end) then self:Refresh() end
end

function UI:DrawEditor()
  local e, plan = self.main.editor, self.plan
  local t, m, g = e.under, e.moment, e.setup
  e.seats:Hide()
  for name, b in pairs(t.tools) do b.on:SetShown(self.tool == name) end
  for i, b in ipairs(t.signs) do b.on:SetShown(self.tool == "M" and self.sign == i) end
  for i, b in ipairs(t.pens) do b.on:SetShown(self.pen == i and self.tool ~= "M" and self.tool ~= "move") end
  t.hint:SetText(HINTS[self.tool])
  -- The line for copying is always the plan as it is now.
  if e.out:IsShown() and e.out.text ~= plan.text then
    e.out.text = plan.text
    e.out.line:SetText(plan.text)
  end
  local at = row()
  local moment = plan.moments[at]
  m:SetShown(moment ~= nil)
  g:SetShown(moment == nil)
  if moment then
    e.head:SetText("Edit: " .. moment.title)
    m.title:Fill(moment.title, function(text)
      if text:match("^%s*$") then return self:Refresh() end
      self:Change(function(doc) Edit.Set(doc.moments[at], 1, text) end)
    end)
    m.when:Fill(moment.when, function(text) self:Change(function(doc) Edit.Set(doc.moments[at], 2, text) end) end)
    m.note:Fill(moment.note, function(text) self:Change(function(doc) Edit.Set(doc.moments[at], 3, text, Plan.MAX_NOTE) end) end)
    local jobs = {}
    for _, job in ipairs(plan.jobs) do if job.moment == moment then jobs[#jobs + 1] = job end end
    m.from = math.max(0, math.min(m.from, #jobs - JOBS))
    m.head:SetText(#jobs == 0 and "Nobody has a job of their own here yet" or #jobs > JOBS and string.format("Jobs, %d to %d of %d. Scroll for the rest.", m.from + 1, m.from + JOBS, #jobs) or "Jobs")
    for i, r in ipairs(m.rows) do
      local job = jobs[i + m.from]
      r:SetShown(job ~= nil)
      if job then
        local n = job.row
        r.job, r.now = n, job.seat
        r.label:Fill(job.label, function(text)
          if text:match("^%s*$") then return self:Refresh() end
          self:Change(function(doc) Edit.Set(doc.jobs[n], 4, text) end)
        end)
        r.hint:Fill(job.hint, function(text) self:Change(function(doc) Edit.Set(doc.jobs[n], 5, text) end) end)
        local color = Kit.ROLE_COLOR[job.seat:sub(1, 1)]
        r.seat.label:SetText(Plan.SeatName(job.seat))
        r.seat.label:SetTextColor(color[1], color[2], color[3])
      end
    end
  else
    e.head:SetText("Edit: Setup")
    for role, n in pairs(g.counts) do n:SetText(tostring(plan.counts[role])) end
    g.from = math.max(0, math.min(g.from, #plan.spots - GROUPS))
    for i, r in ipairs(g.rows) do
      local spot = plan.spots[i + g.from]
      r:SetShown(spot ~= nil)
      if spot then
        local n = spot.row
        r.spot, r.has = n, {}
        r.label:Fill(spot.label, function(text)
          if text:match("^%s*$") then return self:Refresh() end
          self:Change(function(doc) Edit.Set(doc.spots[n], 1, text) end)
        end)
        for role, b in pairs(r.roles) do
          local here = plan.home[role] == spot
          r.has[role] = here
          b.on:SetShown(here)
          local color = here and Kit.ROLE_COLOR[role] or { 0.4, 0.42, 0.47 }
          b.label:SetTextColor(color[1], color[2], color[3])
        end
      end
    end
  end
end

-- Every seat the plan has, a column for each role.
function UI:ShowSeats(r)
  local p = self.main.editor.seats
  if p:IsShown() and p.job == r.job then return p:Hide() end
  p.job = r.job
  local list, wide = { { "-", "Open job", 0, 0 } }, 0
  for _, role in ipairs(Plan.ROLES) do
    local count = self.plan.counts[role]
    for n = 1, count do list[#list + 1] = { role .. n, Plan.SeatName(role .. n), wide + math.floor((n - 1) / 15), (n - 1) % 15 + 1 } end
    wide = wide + math.ceil(count / 15)
  end
  for i, one in ipairs(list) do
    local b = p.buttons[i]
    if not b then
      b = tool(p, "", 78, function()
        p:Hide()
        self:Change(function(doc) Edit.SetSeat(doc, p.job, b.seat) end)
      end)
      p.buttons[i] = b
    end
    b.seat = one[1]
    b.label:SetText(one[2])
    b.on:SetShown(one[1] == r.now or one[1] == "-" and Plan.IsOpen(r.now))
    local color = Kit.ROLE_COLOR[one[1]:sub(1, 1)] or GREY
    b.label:SetTextColor(color[1], color[2], color[3])
    b:ClearAllPoints()
    b:SetPoint("TOPLEFT", 6 + one[3] * 82, -6 - one[4] * 27)
    b:Show()
  end
  for i = #list + 1, #p.buttons do p.buttons[i]:Hide() end
  local tall = 0
  for _, role in ipairs(Plan.ROLES) do tall = math.max(tall, math.min(15, self.plan.counts[role])) end
  p:SetSize(8 + math.max(1, wide) * 82, 10 + (tall + 1) * 27)
  p:ClearAllPoints()
  p:SetPoint("TOPRIGHT", r.seat, "TOPLEFT", -6, 0)
  p:Show()
end

function UI:CopyOut()
  local c = self.main.editor.out
  c.text = self.plan.text
  c.line:SetText(c.text)
  c:Show()
  c.line:SetFocus()
  c.line:HighlightText()
end

-- The mouse on the map ---------------------------------------------------------------

local function round(v) return math.max(-Plan.MAX_YARDS, math.min(Plan.MAX_YARDS, math.floor(v * 10 + 0.5) / 10)) end

local function add(mark)
  mark.moment, mark.text = row(), mark.text or ""
  UI:Change(function(doc)
    if mark.kind == "M" then
      for i = #doc.marks, 1, -1 do
        local other = doc.marks[i]
        if other.kind == "M" and other.moment == mark.moment and other.color == mark.color then table.remove(doc.marks, i) end
      end
    end
    doc.marks[#doc.marks + 1] = mark
  end)
end

local write

-- Opens the box for words on the map; save gets them.
function write(text, px, py, save)
  local e = UI.main.editor.under.write
  e:ClearAllPoints()
  e:SetPoint("TOPLEFT", math.max(4, math.min(px, LEFT - 200)), -math.max(4, py - 12))
  e:Fill(text, function(new)
    e:Hide()
    save(new)
  end)
  e:Show()
  e:SetFocus()
end

function UI:Press(key)
  self:Commit()
  local map = self.main.map
  self.main.editor.under.write:Hide()
  if self.press then return end
  local x, y, px, py = map:Cursor()
  if key == "RightButton" then
    local i = map:Mark(self.plan, row(), px, py)
    if i then self:Change(function(doc) table.remove(doc.marks, i) end) end
    return
  end
  if self.tool == "move" then
    local group, job = map:Under(px, py)
    local mark = not group and not job and map:Mark(self.plan, row(), px, py) or nil
    if not group and not job and not mark then return end
    -- A copy of the plan moves with the mouse: the raid's own copy, which may be
    -- the same table, never does.
    self.plan = Plan.Read(self.plan.text)
    self.viewed = self.plan
    self.press = { group = group, job = job, mark = mark, px = px, py = py }
    if mark then self:Grab(x, y) end
  elseif self.tool == "M" then
    add({ kind = "M", color = self.sign or 8, at = { round(x), round(y) } })
  elseif self.tool == "T" then
    local mark = map:Mark(self.plan, row(), px, py)
    if mark and self.plan.marks[mark].kind == "T" then
      self.plan = Plan.Read(self.plan.text)
      self.viewed = self.plan
      self.press = { mark = mark, write = true, px = px, py = py }
      return self:Grab(x, y)
    end
    write("", px, py, function(text)
      if not Edit.Words(text):match("^%s*$") then add({ kind = "T", color = self.pen, at = { round(x), round(y) }, text = Edit.Words(text) }) end
    end)
  else
    self.press = { px = px, py = py, points = { { px, py } } }
    map.draft = { kind = self.tool, color = self.pen, at = { x, y, self.tool == "C" and 0.1 or x, self.tool ~= "C" and y or nil } }
  end
end

-- While the button is down.
-- A drawing under the mouse is about to move: remember where it was.
function UI:Grab(x, y)
  local press, at = self.press, self.plan.marks[self.press.mark].at
  press.x0, press.y0, press.px0, press.py0, press.at = x, y, press.px, press.py, {}
  for i, v in ipairs(at) do press.at[i] = v end
end

-- The whole drawing by the same way. It stops at the edge without losing its shape.
local function shifted(mark, from, dx, dy)
  local last = mark.kind == "C" and 2 or #from
  local function within(first, by)
    for i = first, last, 2 do by = math.max(-Plan.MAX_YARDS - from[i], math.min(Plan.MAX_YARDS - from[i], by)) end
    return by
  end
  dx, dy = within(1, dx), within(2, dy)
  local out = {}
  for i, v in ipairs(from) do out[i] = i > last and v or round(v + (i % 2 == 1 and dx or dy)) end
  return out
end

function UI:Pull()
  local press = self.press
  if not press then return end
  local map = self.main.map
  local x, y, px, py = map:Cursor()
  if px == press.px and py == press.py then return end
  -- A click on a drawing that shakes a little is still a click.
  if press.mark and not press.moved and (px - press.px0) ^ 2 + (py - press.py0) ^ 2 < 9 then return end
  press.px, press.py, press.moved = px, py, true
  local plan, moment = self.plan, self.plan.moments[row()]
  if press.mark then
    local mark = plan.marks[press.mark]
    mark.at = shifted(mark, press.at, x - press.x0, y - press.y0)
  elseif press.job then
    plan.jobs[press.job].at = { x = x, y = y }
  elseif press.group then
    for _, spot in ipairs(plan.spots) do
      if spot.row == press.group then
        if moment then moment.moves[spot] = { x = x, y = y } else spot.x, spot.y = x, y end
      end
    end
  else
    local at, first = map.draft.at, press.points[1]
    if self.tool == "C" then at[3] = math.max(0.1, math.sqrt((px - first[1]) ^ 2 + (py - first[2]) ^ 2) / map.scale)
    elseif self.tool == "A" then at[3], at[4] = x, y
    else
      local last = press.points[#press.points]
      if (px - last[1]) ^ 2 + (py - last[2]) ^ 2 >= 25 and #press.points < 400 then
        press.points[#press.points + 1] = { px, py }
        if #press.points == 2 then at[3], at[4] = x, y else at[#at + 1], at[#at + 2] = x, y end
      end
    end
  end
  press.x, press.y = x, y
  map:Draw(plan, nil, moment)
end

function UI:Release()
  local press, map = self.press, self.main.map
  if not press then return end
  self.press = nil
  local draft = map.draft
  map.draft = false
  if not press.moved then
    -- A click without a pull: a circle of five yards, and nothing else.
    if draft and draft.kind == "C" then return add({ kind = "C", color = draft.color, at = { round(draft.at[1]), round(draft.at[2]), 5 } }) end
    self:Refresh()
    if press.write then
      write(self.plan.marks[press.mark].text, press.px0, press.py0, function(text)
        self:Change(function(doc)
          text = Edit.Words(text)
          if text:match("^%s*$") then table.remove(doc.marks, press.mark) else doc.marks[press.mark].text = text end
        end)
      end)
    end
    return
  end
  local at, x, y = row(), press.x, press.y
  -- Not changed after all: everything is where it was.
  local function change(fn)
    if self:Change(fn) then return end
    self.press = press
    self:Cancel()
    self:Refresh()
  end
  if press.mark then
    local to = self.plan.marks[press.mark].at
    change(function(doc) doc.marks[press.mark].at = to end)
  elseif press.job then
    change(function(doc) Edit.MovePerson(doc, press.job, x, y) end)
  elseif press.group then
    change(function(doc) Edit.MoveGroup(doc, press.group, at, x, y) end)
  else
    -- A long line keeps its shape with fewer corners.
    local out, points = {}, #draft.at / 2
    if draft.kind == "L" and points > Plan.MAX_POINTS then
      for i = 0, Plan.MAX_POINTS - 1 do
        local k = math.floor(i * (points - 1) / (Plan.MAX_POINTS - 1) + 0.5)
        out[#out + 1], out[#out + 2] = round(draft.at[k * 2 + 1]), round(draft.at[k * 2 + 2])
      end
    else
      for i, v in ipairs(draft.at) do out[i] = round(v) end
    end
    local wide = draft.kind == "C" and out[3] * map.scale or 0
    if draft.kind ~= "C" then
      for i = 3, #out, 2 do wide = math.max(wide, math.sqrt((out[i] - out[1]) ^ 2 + (out[i + 1] - out[2]) ^ 2) * map.scale) end
    end
    if wide < 8 then return self:Refresh() end   -- a slip of the hand
    add({ kind = draft.kind, color = draft.color, at = out })
  end
end
