-- A controller in WowCoach's own windows: the D-pad moves a frame from button to
-- button, A presses, B goes back. The game gives a controller's buttons first to
-- a frame that asks for them, and that frame says for each press whether the game
-- gets it too. So no key binding is ever read or changed.
-- Nothing is taken from the game while none of our windows is open, in a fight,
-- or with a trigger held. And a player who steers a mouse pointer keeps A and B:
-- they are ours only after the D-pad was used, until the pointer moves again.

local _, ns = ...
local UI, Kit = ns.PlanUI, ns.PlanKit
if not UI or not Kit then return end

local Pad = { using = false, eaten = {} }
ns.Pad = Pad

local WAYS = { PADDUP = { 0, 1 }, PADDDOWN = { 0, -1 }, PADDLEFT = { -1, 0 }, PADDRIGHT = { 1, 0 } }
local OURS = { PAD1 = true, PAD2 = true, PAD3 = true, PAD4 = true, PADLSHOULDER = true, PADRSHOULDER = true }
local FIRST, NEXT = 0.35, 0.09       -- seconds a direction is held until it repeats, then between two
local STEP, SPEED = 5, 260           -- on the map: pixels of one press, and in a second with the stick

local LETTERS = { PAD1 = "A", PAD2 = "B", PAD3 = "X", PAD4 = "Y", PADLSHOULDER = "LB", PADRSHOULDER = "RB" }
local SHAPES = { PAD1 = "Cross", PAD2 = "Circle", PAD3 = "Square", PAD4 = "Triangle", PADLSHOULDER = "L1", PADRSHOULDER = "R1" }

local function ask(fn, ...)
  if type(fn) ~= "function" then return end
  local ok, value = pcall(fn, ...)
  return ok and value or nil
end

local function busy() return InCombatLockdown and InCombatLockdown() and true or false end

-- What is on the screen ----------------------------------------------------------

local function up(f) return f and f:IsVisible() and f or nil end

-- The part of our windows the buttons work in: what lies on top. The second
-- value is what B does there.
function Pad:Root()
  local main, settings = up(UI.main), up(ns.settingsWindow)
  if main then
    if up(main.people) then return main.people, function() main.people:Hide() end end
    local e = UI.editing and main.editor
    if e and up(e.out) then return e.out, function() e.out:Hide() end end
    if e and up(e.seats) then return e.seats, function() e.seats:Hide() end end
  end
  if settings then return settings, function() settings:Hide() end end
  for _, card in ipairs({ UI.checkCard or false, UI.card or false }) do
    if card and up(card) then
      -- A card that came by itself takes nothing from somebody who is playing.
      if card.unasked and not main then return nil, nil, card end
      return card, function() card:Hide() end
    end
  end
  if not main then return end
  if up(main.plans) then return main.plans, function() if UI.plan then UI:ShowPlans(false) else main:Hide() end end end
  return main, function() if UI.editing then UI:Edit(false) else main:Hide() end end
end

local function box(f)
  local left, right, top, bottom = f:GetLeft(), f:GetRight(), f:GetTop(), f:GetBottom()
  if not left or not right or not top or not bottom then return end
  local size = f:GetEffectiveScale()
  return { left * size, bottom * size, right * size, top * size }
end

-- Every button and text field that can be used now.
function Pad:Collect(root)
  local list, main = {}, UI.main
  local function look(f)
    if not f:IsShown() or f.padSkip then return end
    -- The editor lies over the list of jobs.
    if main and UI.editing and f == main.side then return look(main.editor) end
    local kind = f:GetObjectType()
    if kind == "Slider" then return end
    if f.padMap or kind == "EditBox" or (kind == "Button" or kind == "CheckButton") and f:GetScript("OnClick") and f:IsEnabled() then
      local at = f:IsMouseEnabled() and box(f)
      if at then list[#list + 1] = { f = f, at = at } end
    end
    for _, child in ipairs({ f:GetChildren() }) do look(child) end
  end
  for _, child in ipairs({ root:GetChildren() }) do look(child) end
  return list
end

-- The next one in a direction: what lies straight ahead comes before what is
-- nearer but off to the side.
function Pad.Nearest(list, from, dx, dy)
  local best, least
  local cx, cy = (from[1] + from[3]) / 2, (from[2] + from[4]) / 2
  for _, one in ipairs(list) do
    local a = one.at
    local x, y = (a[1] + a[3]) / 2 - cx, (a[2] + a[4]) / 2 - cy
    local ahead = x * dx + y * dy
    if ahead > 4 then
      local gap, off, far
      if dx ~= 0 then
        gap, off = math.max(a[2] - from[4], from[2] - a[4], 0), math.abs(y)
        far = math.max(dx > 0 and a[1] - from[3] or from[1] - a[3], 0)
      else
        gap, off = math.max(a[1] - from[3], from[1] - a[3], 0), math.abs(x)
        far = math.max(dy > 0 and a[2] - from[4] or from[2] - a[4], 0)
      end
      local cost = far + gap * 3 + off * 0.15 + (gap > 0 and 60 or 0)
      if not least or cost < least then best, least = one, cost end
    end
  end
  return best
end

-- Where to begin ------------------------------------------------------------------

local function entry(list, f)
  for _, one in ipairs(list) do if one.f == f then return one end end
end

function Pad:Start(root, list)
  local main = UI.main
  local want = root.padFirst or root == main and (UI.editing and main.editor.under.tools.move or main.send) or nil
  local found = want and entry(list, want)
  if found then return found end
  -- The top left one.
  local least
  for _, one in ipairs(list) do
    local score = one.at[1] - one.at[4] * 4
    if not least or score < least then found, least = one, score end
  end
  return found
end

-- The one the frame is on, or what took its place after the window changed.
function Pad:Current(root, list)
  local editing = UI.editing or false
  if self.root ~= root or self.editing ~= editing then
    self.root, self.editing, self.focus = root, editing, nil
    self:LeaveMap()
  end
  local now = self.focus and entry(list, self.focus)
  if not now and self.at and self.focus then
    local least
    for _, one in ipairs(list) do
      local far = math.abs(one.at[1] - self.at[1]) + math.abs(one.at[4] - self.at[4])
      if not least or far < least then now, least = one, far end
    end
  end
  now = now or self:Start(root, list)
  self.focus, self.at = now and now.f, now and now.at
  return now
end

-- Scrolling -------------------------------------------------------------------------

-- In a page that scrolls: bring it into view.
local function reveal(f)
  local view = f:GetParent()
  while view and view:GetObjectType() ~= "ScrollFrame" do view = view:GetParent() end
  if not view or not f:GetTop() or not view:GetTop() then return end
  local at, high, low = view:GetVerticalScroll(), f:GetTop() - view:GetTop(), view:GetBottom() - f:GetBottom()
  local to = high > -14 and at - high - 14 or low > -14 and at + low + 14 or at
  if to ~= at then view:SetVerticalScroll(math.max(0, math.min(view:GetVerticalScrollRange() or to, to))) end
end

-- A list that shows some of its rows: the row f is in, and the list.
local function rowOf(f)
  local row
  while f do
    if f.padRow then row = f end
    if f.padList then return row, f end
    f = f:GetParent()
  end
end

-- What it does ----------------------------------------------------------------------

function Pad:Move(root, dx, dy)
  local list = self:Collect(root)
  local now = self:Current(root, list)
  if not now then return end
  local to = Pad.Nearest(list, now.at, dx, dy)
  if dy ~= 0 then
    local row, holder = rowOf(now.f)
    local nextRow, nextHolder
    if to then nextRow, nextHolder = rowOf(to.f) end
    if row and not (nextRow and nextHolder == holder) then
      local before = holder.padList.from
      holder:GetScript("OnMouseWheel")(holder, dy)
      if holder.padList.from ~= before then return end
    end
  end
  if to then
    self.focus, self.at = to.f, to.at
    reveal(to.f)
  end
end

-- The field somebody types in, if it is one of ours.
local function typing()
  local f = GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus() or nil
  local up = f
  while up do
    if up == UI.main or up == ns.settingsWindow then return f end
    up = up:GetParent()
  end
end

function Pad:EnterMap(touch)
  local map = UI.main.map
  map.pad = map.pad or { map:GetWidth() / 2, map:GetHeight() / 2 }
  self.map = touch
  if not busy() then ask(self.frame.EnableGamePadStick, self.frame, true) end
end

function Pad:LeaveMap()
  if not self.map then return end
  if UI.press then
    UI:Cancel()
    if UI.plan and UI.main:IsShown() then UI:Refresh() end
  end
  self.map, self.sticks = nil, {}
  UI.main.map.pad = nil
  if not busy() then ask(self.frame.EnableGamePadStick, self.frame, false) end
end

function Pad:Turn(root, by)
  local main = UI.main
  if root == main then
    local cell = main.steps.cells[(UI.view or 1) + by]
    if cell and cell:IsShown() then cell:Click() end
  elseif root.Step then root:Step(by)
  elseif root.Turn then root.Turn(by) end
end

-- Something opened over the map, or the editor closed: the buttons are not the
-- map's any more.
function Pad:CheckMap(root)
  if self.map and (root ~= UI.main or not UI.editing or not self.map:IsVisible()) then self:LeaveMap() end
end

function Pad:Press(button)
  local root, back = self:Root()
  self:CheckMap(root)
  if not root then return end
  local way = WAYS[button]
  -- Something is being drawn or dragged: B breaks it off, nothing else counts.
  if self.map and UI.press and not way and button ~= "PAD2" then return end
  local typed = typing()
  if typed and typed.ClearFocus then
    -- What was typed counts; A and B only end it.
    typed:ClearFocus()
    if not way then return end
  end
  if self.map and way then
    local at, map = UI.main.map.pad, UI.main.map
    at[1] = math.max(4, math.min(map:GetWidth() - 4, at[1] + way[1] * STEP))
    at[2] = math.max(4, math.min(map:GetHeight() - 4, at[2] - way[2] * STEP))
  elseif way and root.Scroll and way[2] ~= 0 and root:Scroll(-way[2]) then return
  elseif way then self:Move(root, way[1], way[2])
  elseif button == "PADLSHOULDER" then self:Turn(root, -1)
  elseif button == "PADRSHOULDER" then self:Turn(root, 1)
  elseif self.map then
    if button == "PAD1" then UI:Press("LeftButton")
    elseif button == "PAD3" then UI:Press("RightButton")
    elseif button == "PAD2" then self:LeaveMap() end
  elseif button == "PAD2" then back()
  elseif button == "PAD1" then
    local now = self:Current(root, self:Collect(root))
    local f = now and now.f
    if not f then return end
    if f.padMap then self:EnterMap(f)
    elseif f:GetObjectType() == "EditBox" then f:SetFocus()
    else f:Click("LeftButton") end
  elseif root == UI.main and UI.plan then
    if button == "PAD4" then UI:Edit(not UI.editing)
    elseif button == "PAD3" and UI.editing then UI:Undo() end
  end
end

-- What it looks like ------------------------------------------------------------------

function Pad:Name(button)
  local pads = C_GamePad
  local state = pads and ask(pads.GetDeviceMappedState, ask(pads.GetActiveDeviceID))
  return (type(state) == "table" and state.labelStyle == "Shapes" and SHAPES or LETTERS)[button]
end

function Pad:Hints(root)
  local main, list = UI.main, nil
  if self.map then list = { { "Stick", "move" }, { "PAD1", UI.tool == "T" and "write" or UI.tool == "M" and "place" or "hold to draw or drag" }, { "PAD3", "remove" }, { "PAD2", "leave the map" } }
  else
    list = { { "D-pad", "move" }, { "PAD1", "select" }, { "PAD2", root == main and UI.editing and "done" or "back" } }
    if root == main and UI.plan then
      list[#list + 1] = { "PADLSHOULDER", self:Name("PADRSHOULDER"), "phase" }
      if UI.editing then list[#list + 1] = { "PAD3", "undo" } else list[#list + 1] = { "PAD4", "edit" } end
    elseif root.Step then list[#list + 1] = { "PADLSHOULDER", self:Name("PADRSHOULDER"), "phase" }
    elseif root.Turn then list[#list + 1] = { "PADLSHOULDER", self:Name("PADRSHOULDER"), "page" } end
  end
  local out = {}
  for i, one in ipairs(list) do
    local name = "|cffffffff" .. (self:Name(one[1]) or one[1]) .. "|r"
    out[i] = one[3] and name .. " |cffffffff" .. one[2] .. "|r  " .. one[3] or name .. "  " .. one[2]
  end
  return table.concat(out, "      ")
end

function Pad:Paint(root)
  local ring, bar = self.ring, self.bar
  -- The hints are there from the start for somebody who plays with a controller.
  local shown = root and (self.using or ns.WCL and ns.WCL:UsesGamepadUI())
  bar:SetShown(shown and true or false)
  if shown then
    local window = root
    while window:GetParent() and window:GetParent() ~= UIParent do window = window:GetParent() end
    bar.text:SetText(self:Hints(root))
    bar:SetWidth(bar.text:GetStringWidth() + 32)
    if bar.under ~= window then
      bar.under = window
      bar:ClearAllPoints()
      bar:SetPoint("TOP", window, "BOTTOM", 0, -6)
    end
  end
  local now = root and self.using and not self.map and self:Current(root, self:Collect(root))
  ring:SetShown(now and true or false)
  if now then
    ring:ClearAllPoints()
    ring:SetPoint("TOPLEFT", now.f, "TOPLEFT", -3, 3)
    ring:SetPoint("BOTTOMRIGHT", now.f, "BOTTOMRIGHT", 3, -3)
  end
  local cross = self.cross
  cross:SetShown(self.map and true or false)
  if self.map then
    local at = UI.main.map.pad
    cross:ClearAllPoints()
    cross:SetPoint("CENTER", UI.main.map, "TOPLEFT", at[1], -at[2])
  end
end

-- The game's side ------------------------------------------------------------------------

-- Whether the game gets this press too. The game reads it when our handler ends.
local function pass(on)
  if not busy() then ask(Pad.frame.SetPropagateKeyboardInput, Pad.frame, on) end
end

local function trigger() return ask(IsKeyDown, "PADLTRIGGER") or ask(IsKeyDown, "PADRTRIGGER") end

function Pad:Down(button)
  local root = not busy() and self:Root()
  local way = WAYS[button]
  if not root or not way and not (self.using and OURS[button])
    or trigger() then return pass(true) end
  self.eaten[button] = GetTime()
  pass(false)
  local began = self.using
  self.using = true
  self.mouse = { GetCursorPosition() }
  if way then self.held, self.wait = button, FIRST end
  -- The first press only shows where you are.
  if began then self:Press(button) end
  self:Paint((self:Root()))
end

function Pad:Up(button)
  if self.held == button then self.held = nil end
  if not self.eaten[button] then return pass(true) end
  self.eaten[button] = nil
  pass(false)
  self:CheckMap((self:Root()))
  if button == "PAD1" and self.map and UI.press then
    if trigger() then self:Drop() else UI:Release() end
  end
end

-- A trigger gives the sticks back to the game: what was half drawn goes.
function Pad:Drop()
  UI:Cancel()
  UI:Refresh()
end

function Pad:Tick(dt)
  local root, _, waiting = self:Root()
  -- The pointer on a card that came by itself: now it was asked for.
  if waiting and waiting:IsMouseOver() then waiting.unasked = nil end
  if not root and not waiting then
    for button, since in pairs(self.eaten) do
      if GetTime() - since > 2 then self.eaten[button] = nil end
    end
    if not next(self.eaten) then return self:Sleep() end
  end
  self:CheckMap(root)
  if not root then self.using, self.held = false, nil end
  if self.held and trigger() then self.held = nil end
  if self.using then
    local x, y = GetCursorPosition()
    if math.abs(x - self.mouse[1]) + math.abs(y - self.mouse[2]) > 3 then
      self.using, self.held = false, nil
      self:LeaveMap()
    end
  end
  if self.using and self.held then
    self.wait = self.wait - dt
    if self.wait <= 0 then
      self.wait = NEXT
      self:Press(self.held)
    end
  end
  if self.map and UI.press and trigger() then self:Drop() end
  if self.map then
    local x, y, long = 0, 0, 0
    for _, at in pairs(self.sticks) do
      local far = at[1] * at[1] + at[2] * at[2]
      if far > long then x, y, long = at[1], at[2], far end
    end
    if long > 0.03 and not trigger() then
      local map, at = UI.main.map, UI.main.map.pad
      at[1] = math.max(4, math.min(map:GetWidth() - 4, at[1] + x * SPEED * dt))
      at[2] = math.max(4, math.min(map:GetHeight() - 4, at[2] - y * SPEED * dt))
    end
  end
  self:Paint(root)
end

function Pad:Sleep()
  local f = self.frame
  if not f then return end
  self.using, self.held, self.eaten, self.root, self.focus = false, nil, {}, nil, nil
  self:LeaveMap()
  self:Paint(nil)
  pass(true)
  if not busy() then ask(f.EnableGamePadButton, f, false) end
  f:Hide()
end

-- One of our windows opened.
function Pad:Wake()
  if busy() then return end
  local f = self.frame
  if not f then
    f = CreateFrame("Frame", "WowCoachPad")
    f:SetParent(UIParent)
    -- Without controller buttons in this version of the game there is nothing to do.
    if type(f.EnableGamePadButton) ~= "function" then f:Hide() return end
    f:SetFrameStrata("FULLSCREEN_DIALOG")
    self.frame, self.sticks = f, {}
    f:SetScript("OnGamePadButtonDown", Kit.safe(function(_, button) Pad:Down(button) end))
    f:SetScript("OnGamePadButtonUp", Kit.safe(function(_, button) Pad:Up(button) end))
    f:SetScript("OnGamePadStick", Kit.safe(function(_, stick, x, y) Pad.sticks[stick] = { x or 0, y or 0 } end))
    f:SetScript("OnUpdate", Kit.safe(function(_, dt) Pad:Tick(dt) end))
    ask(f.EnableGamePadStick, f, false)
    self.ring = CreateFrame("Frame", nil, f)
    for _, one in ipairs({ { "TOPLEFT", "TOPRIGHT" }, { "BOTTOMLEFT", "BOTTOMRIGHT" }, { "TOPLEFT", "BOTTOMLEFT" }, { "TOPRIGHT", "BOTTOMRIGHT" } }) do
      local line = self.ring:CreateTexture(nil, "OVERLAY")
      line:SetColorTexture(1, 0.85, 0.35, 1)
      line:SetPoint(one[1])
      line:SetPoint(one[2])
      line:SetSize(2, 2)
    end
    self.bar = CreateFrame("Frame", nil, f)
    self.bar:SetSize(100, 28)
    self.bar:SetClampedToScreen(true)
    Kit.box(self.bar, Kit.INK[1], Kit.INK[2], Kit.INK[3])
    Kit.edges(self.bar)
    self.bar.text = Kit.words(self.bar, "GameFontHighlight", Kit.GREY, 12)
    self.bar.text:SetPoint("CENTER")
    self.cross = CreateFrame("Frame", nil, f)
    self.cross:SetSize(22, 22)
    for _, one in ipairs({ { 22, 4, 0 }, { 4, 22, 0 }, { 20, 2, 1 }, { 2, 20, 1 } }) do
      local line = self.cross:CreateTexture(nil, one[3] == 0 and "ARTWORK" or "OVERLAY")
      line:SetColorTexture(one[3], one[3], one[3], 1)
      line:SetSize(one[1], one[2])
      line:SetPoint("CENTER")
    end
    f:RegisterEvent("PLAYER_REGEN_DISABLED")
    f:RegisterEvent("PLAYER_REGEN_ENABLED")
    f:SetScript("OnEvent", Kit.safe(function(_, event)
      if event == "PLAYER_REGEN_DISABLED" then Pad:Sleep() else Pad:Wake() end
    end))
    f:Hide()
  end
  local root, _, waiting = self:Root()
  self:CheckMap(root)
  if not root and not waiting then
    -- A fight can begin in the middle of a press: the game has everything back.
    if not next(self.eaten) then pass(true) ask(f.EnableGamePadButton, f, false) end
    return
  end
  f:Show()
  ask(f.EnableGamePadButton, f, true)
  if not self.map then ask(f.EnableGamePadStick, f, false) end
  -- The press that opened the window is still ours, not the game's.
  if not next(self.eaten) then pass(true) end
  self:Paint(root)
end
