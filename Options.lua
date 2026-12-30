-- The options page, built from plain frames and stock templates.

local _, ns = ...
ns = ns or {}

local function label(parent, text, template)
  local fs = parent:CreateFontString(nil, "ARTWORK", template or "GameFontHighlight")
  fs:SetJustifyH("LEFT")
  fs:SetText(text)
  return fs
end

-- own: a window of ours that gets the same page. Without it, the page goes into
-- the game's options.
function ns.BuildOptions(WCL, own)
  if not CreateFrame then return end
  local outer = CreateFrame("Frame", own and "WowCoachSettingsPage" or "WowCoachOptions", own)
  outer.name = "WowCoach"
  -- Some Settings builds call these on every panel; they must exist.
  outer.OnCommit = function() end
  outer.OnDefault = function() end
  outer.OnRefresh = function() end

  local background = outer:CreateTexture(nil, "BACKGROUND")
  background:SetAllPoints()
  if own then background:SetColorTexture(0.055, 0.058, 0.07, 1) else background:SetColorTexture(0.025, 0.055, 0.085, 0.98) end
  -- Keep the live status and navigation visible even on short windows.
  local panel = outer
  local scroll = CreateFrame("ScrollFrame", own and "WowCoachSettingsScroll" or "WowCoachOptionsScroll", outer, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 0, -142)
  scroll:SetPoint("BOTTOMRIGHT", -28, 4)
  local content = CreateFrame("Frame", nil, scroll)
  content:SetSize(566, 1)
  scroll:SetScrollChild(content)

  local refreshers = {}
  local function onRefresh(fn) table.insert(refreshers, fn) end
  local function changed() WCL:Evaluate() end

  local y = -8
  local function place(widget, x, gap)
    widget:SetPoint("TOPLEFT", panel, "TOPLEFT", x or 16, y)
    y = y - (gap or 26)
  end

  local function bar(x, top, width, height, r, g, b, alpha)
    local bg = panel:CreateTexture(nil, "BACKGROUND")
    bg:SetPoint("TOPLEFT", panel, "TOPLEFT", x, top)
    bg:SetSize(width, height)
    bg:SetColorTexture(r, g, b, alpha)
  end

  local function heading(text)
    y = y - 5
    if own then
      bar(16, y, 548, 24, 0.11, 0.115, 0.13, 1)
      bar(16, y, 3, 24, 1, 0.5, 0, 1)
    else
      bar(16, y, 548, 24, 0.05, 0.24, 0.34, 0.52)
      bar(16, y, 3, 24, 0.12, 0.75, 0.98, 1)
    end
    y = y - 5
    place(label(panel, text, "GameFontNormal"), 28, 26)
  end

  local function note(text)
    local fs = label(panel, text, "GameFontHighlightSmall")
    fs:SetWidth(520)
    place(fs, 40, 20)
  end

  -- Clicking the words next to a box or radio also clicks it.
  local function clickableLabel(button, text)
    local fs = label(button, text)
    fs:SetPoint("LEFT", button, "RIGHT", 6, 0)
    button:SetHitRectInsets(0, -math.min(484, fs:GetStringWidth() + 12), 0, 0)
    button.label = fs
    return fs
  end

  local function checkbox(text, key, onChange, column)
    local box = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
    box:SetSize(24, 24)
    clickableLabel(box, text)
    box:SetScript("OnClick", function(self)
      WCL.db[key] = self:GetChecked() and true or false
      if onChange then onChange() else changed() end
    end)
    onRefresh(function() box:SetChecked(WCL.db[key] == true) end)
    if column then box:SetHitRectInsets(0, -210, 0, 0) end
    place(box, column == 2 and 294 or 30, column == 1 and 0 or 26)
    return box
  end

  -- A group of radio buttons that sets one setting to one of several values.
  local function radios(key, options, onPick, spacing)
    local buttons = {}
    for _, option in ipairs(options) do
      local button = CreateFrame("CheckButton", nil, panel, "UIRadioButtonTemplate")
      button:SetSize(18, 18)
      clickableLabel(button, option.text)
      button.value = option.value
      button:SetScript("OnClick", function()
        for _, other in ipairs(buttons) do other:SetChecked(other == button) end
        if onPick then
          onPick(option.value)
        else
          WCL.db[key] = option.value
          changed()
        end
      end)
      table.insert(buttons, button)
      button:SetHitRectInsets(0, 18 - spacing, 0, 0)
      place(button, 34 + (#buttons - 1) * spacing, #buttons == #options and 25 or 0)
    end
    onRefresh(function()
      for _, button in ipairs(buttons) do button:SetChecked(WCL.db[key] == button.value) end
    end)
    return buttons
  end

  -- Title and live status --------------------------------------------------
  if own then bar(16, y, 548, 90, 0.03, 0.032, 0.04, 1) else bar(16, y, 548, 90, 0.025, 0.075, 0.12, 0.94) end
  bar(16, y - 89, 548, 1, 0.95, 0.69, 0.18, 0.85)
  local logo = panel:CreateTexture(nil, "ARTWORK")
  logo:SetTexture(WCL.LOGO)
  logo:SetSize(60, 60)
  logo:SetPoint("TOPLEFT", panel, "TOPLEFT", 28, y - 14)
  y = y - 16
  place(label(panel, "WowCoach", "GameFontNormalLarge"), 100, 27)
  local status = label(panel, "", "GameFontHighlight")
  status:SetWidth(296)
  status:SetWordWrap(true)
  place(status, 100, 0)
  local toggle = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  toggle:SetSize(144, 26)
  toggle:SetPoint("TOPLEFT", panel, "TOPLEFT", 408, y + 12)
  toggle:SetScript("OnClick", function()
    WCL:Slash(WCL:IsLogging() and "stop" or "start")
  end)
  y = y - 50
  local function refreshStatus()
    local logging = WCL:IsLogging()
    status:SetText((logging and "|cffff796c" or "|cffc3d7e1") .. WCL:StatusText() .. "|r")
    toggle:SetText(logging and "Stop recording" or "Start recording")
  end
  onRefresh(refreshStatus)
  local elapsed = 0
  outer:SetScript("OnUpdate", function(_, dt)
    if not WCL.stopPending then return end
    elapsed = elapsed + dt
    if elapsed >= 1 then
      elapsed = 0
      refreshStatus()
    end
  end)

  local tabs, pages = {}, {}
  local function beginPage(index)
    if panel ~= outer then panel:SetHeight(-y + 8) end
    panel = CreateFrame("Frame", nil, content)
    panel:SetPoint("TOPLEFT")
    panel:SetWidth(566)
    panel:Hide()
    pages[index] = panel
    y = 0
  end

  local open = 1
  local function selectPage(index)
    open = index
    for n, page in ipairs(pages) do
      if index == n then
        page:Show()
        tabs[n]:LockHighlight()
        tabs[n]:SetText("|cffffd25c" .. tabs[n].caption .. "|r")
      else
        page:Hide()
        tabs[n]:UnlockHighlight()
        tabs[n]:SetText(tabs[n].caption)
      end
    end
    content:SetHeight(pages[index]:GetHeight())
    scroll:SetVerticalScroll(0)
  end

  for index, caption in ipairs({ "Recording", "Instance Rules", "Display" }) do
    local tab = CreateFrame("Button", nil, outer, "UIPanelButtonTemplate")
    tab.caption = caption
    tab:SetSize(180, 26)
    tab:SetPoint("TOPLEFT", outer, "TOPLEFT", 16 + (index - 1) * 184, -105)
    tab:SetScript("OnClick", function() selectPage(index) end)
    tabs[index] = tab
  end

  local function setAvailable(button, enabled)
    button:SetEnabled(enabled)
    local shade = enabled and 1 or 0.48
    button.label:SetTextColor(shade, shade, shade)
  end

  beginPage(1)
  -- When ---------------------------------------------------------------------
  heading("Recording mode")
  radios("mode", {
    { value = "auto", text = "Automatic" },
    { value = "ask", text = "Ask on entry" },
    { value = "off", text = "Manual only" },
  }, nil, 174)

  heading("Recording locations")
  checkbox("Dungeons", "dungeons", nil, 1)
  checkbox("Raids", "raids", nil, 2)
  checkbox("Battlegrounds", "battlegrounds", nil, 1)
  checkbox("Arenas", "arenas", nil, 2)
  checkbox("Scenarios", "scenarios", nil, 1)
  checkbox("Open world", "world", nil, 2)
  note("Open world includes travel and questing. Logs can grow quickly.")

  -- Stopping ------------------------------------------------------------------
  heading("After leaving")
  radios("stopWhen", {
    { value = "leave", text = "Stop automatically" },
    { value = "never", text = "Keep recording until I stop it" },
  }, nil, 258)

  local delayButtons = radios("stopDelay", {
    { value = 0, text = "Right away" },
    { value = 60, text = "1 minute" },
    { value = 120, text = "2 minutes" },
    { value = 300, text = "5 minutes" },
  }, function(seconds) WCL:SetStopDelay(seconds) end, 130)
  note("Return before the countdown ends to keep the same log.")

  local prompt = checkbox("Ask if I want to keep recording during the countdown", "askToKeep", function()
    if not WCL.db.askToKeep then WCL:HideKeep() end
    WCL:Notify()
  end)
  local corpse = checkbox("Keep recording while I run back to my body", "keepWhileDead")
  onRefresh(function()
    local timed = WCL.db.stopWhen == "leave"
    for _, button in ipairs(delayButtons) do setAvailable(button, timed) end
    setAvailable(prompt, timed and WCL.db.stopDelay > 0)
    setAvailable(corpse, timed)
  end)

  heading("Advanced Combat Logging  |  Health and position data")
  radios("advanced", {
    { value = "enable", text = "Turn on" },
    { value = "warn", text = "Remind me" },
    { value = "ignore", text = "Leave unchanged" },
  }, nil, 174)

  beginPage(2)
  heading("Instance and difficulty rules")
  local hint = label(panel, "", "GameFontHighlight")
  place(hint, 34, 28)
  local search = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
  search:SetSize(270, 24)
  search:SetAutoFocus(false)
  search:SetMaxLetters(64)
  search:SetScript("OnEscapePressed", function(box) box:ClearFocus() end)
  search:SetPoint("TOPLEFT", panel, "TOPLEFT", 40, y)
  local function action(text, left, width)
    local button = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    button:SetSize(width, 22)
    button:SetText(text)
    button:SetPoint("TOPLEFT", panel, "TOPLEFT", left, y)
    return button
  end
  local previous = action("Back", 338, 68)
  local pageLabel = label(panel, "", "GameFontHighlightSmall")
  pageLabel:SetPoint("TOPLEFT", panel, "TOPLEFT", 420, y - 5)
  local forward = action("Next", 482, 68)
  y = y - 30
  local page, query, rows = 1, "", {}
  local choices = { "Default", "Auto", "Ask", "Off" }
  for index = 1, 4 do
    local row = { title = label(panel, "", "GameFontHighlightSmall") }
    row.title:SetWidth(254)
    row.title:SetWordWrap(false)
    row.title:SetPoint("TOPLEFT", panel, "TOPLEFT", 34, y - 5)
    for n, caption in ipairs(choices) do
      local mode = n ~= 1 and caption:lower() or nil
      local button = action(caption, 292 + (n - 1) * 66, 66)
      button:SetScript("OnClick", function() WCL:SetRule(row.key, mode) end)
      row[n] = button
    end
    rows[index] = row
    y = y - 25
  end
  local function refreshRules()
    local keys, visited = {}, WCL.db.visited
    local available = next(visited) ~= nil
    if available then
      hint:SetText("Search by instance name or difficulty.")
      search:Show()
    else
      hint:SetText("Enter a dungeon or raid to add it here automatically.")
      search:Hide()
    end
    for key, name in pairs(visited) do
      if name:lower():find(query, 1, true) then table.insert(keys, key) end
    end
    table.sort(keys, function(a, b)
      if a == b then return false end
      if a == WCL.currentRule then return true end
      if b == WCL.currentRule then return false end
      if visited[a] == visited[b] then return a < b end
      return visited[a] < visited[b]
    end)
    local pageCount = math.max(1, math.ceil(#keys / #rows))
    page = math.max(1, math.min(page, pageCount))
    for _, control in ipairs({previous, pageLabel, forward}) do
      if pageCount > 1 then control:Show() else control:Hide() end
    end
    pageLabel:SetText(page .. " / " .. pageCount)
    previous:SetEnabled(page > 1)
    forward:SetEnabled(page < pageCount)
    for index, row in ipairs(rows) do
      local key = keys[(page - 1) * #rows + index]
      row.key = key
      local name = visited[key] or (available and index == 1 and "No matches. Try a shorter search." or "")
      if key and key == WCL.currentRule then name = "|cff52ceff" .. name .. "|r" end
      row.title:SetText(name)
      for n, button in ipairs(row) do
        if key then
          local active = (WCL.db.rules[key] or "default") == choices[n]:lower()
          button:SetText(active and ("|cffffd260" .. choices[n] .. "|r") or choices[n])
          if active then button:LockHighlight() else button:UnlockHighlight() end
          button:Show()
        else button:Hide() end
      end
    end
  end
  search:SetScript("OnTextChanged", function(box)
    query, page = box:GetText():lower(), 1
    refreshRules()
  end)
  previous:SetScript("OnClick", function() page = page - 1; refreshRules() end)
  forward:SetScript("OnClick", function() page = page + 1; refreshRules() end)
  onRefresh(refreshRules)
  heading("How rules work")
  note("Default uses your usual recording settings. Auto starts logging on entry.")
  note("Ask prompts you each visit. Off skips automatic recording.")
  note("A specific instance and difficulty takes priority over the instance alone.")
  note("Instance rules take priority over shared difficulty rules.")
  note("Manual only pauses all automatic starts.")
  search:SetScript("OnHide", function(box) box:ClearFocus() end)
  beginPage(3)

  -- Messages ---------------------------------------------------------------------
  heading("Chat and reminders")
  checkbox("Warn at ready checks if recording is unexpectedly off", "readyReminder", function() WCL:Notify() end)
  checkbox("Chat messages when recording starts and stops", "chat", function() WCL:Notify() end)
  checkbox("Show a run recap even when chat messages are off", "recap", function() WCL:Notify() end)
  checkbox("Warn after an hour outside recording locations", "longLogReminder", function() WCL:Notify() end)
  heading("Minimap and timer")
  checkbox("Show the minimap button and recording light", "minimap", function() WCL:Notify() end)
  checkbox("Show the recording timer on screen", "indicator", function() WCL:Notify() end)
  local lock = checkbox("Lock the timer and let clicks pass through", "indicatorLocked", function() WCL:Notify() end)

  onRefresh(function() setAvailable(lock, WCL.db.indicator) end)
  local reset = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  reset:SetSize(170, 22)
  reset:SetText("Reset icon and timer")
  reset:SetScript("OnClick", function()
    WCL.db.indicatorPoint = nil
    WCL.db.minimapAngle = WCL.DEFAULTS.minimapAngle
    WCL:PlaceIndicator()
    WCL:PlaceMinimapDot()
  end)
  place(reset, 34, 30)

  heading("Finding the icon")
  note("A minimap manager may move the icon into its own button bar.")
  note("OneForAll: open its bar, then hold Shift + Alt and drag the icon outside.")
  note("You can also check recording at any time with /wowcoach status.")

  local function refresh()
    local self = WCL
    if not self.db or not outer:IsShown() then return end
    for _, fn in ipairs(refreshers) do
      local ok, err = pcall(fn)
      if not ok and not self.optionsError then
        self.optionsError = true
        if geterrorhandler then geterrorhandler()(err) end
      end
    end
  end

  panel:SetHeight(-y + 8)
  selectPage(1)
  outer:SetScript("OnShow", refresh)
  WCL.optionPages = WCL.optionPages or {}
  table.insert(WCL.optionPages, refresh)
  function WCL:RefreshOptions()
    for _, fn in ipairs(self.optionPages) do fn() end
  end

  if own then
    own.padFirst = tabs[1]
    own.Turn = function(by) if pages[open + by] then selectPage(open + by) end end
    return outer
  end
  if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
    local category = Settings.RegisterCanvasLayoutCategory(outer, outer.name)
    Settings.RegisterAddOnCategory(category)
    WCL.optionsCategory = category
  elseif InterfaceOptions_AddCategory then
    InterfaceOptions_AddCategory(outer)
    WCL.optionsPanel = outer   -- only once it's registered, so /wowcoach can open it
  end
end

-- The same page in a window of our own, for the controller interface, where the
-- game's options can't be opened by an addon, and from the plan window. True
-- when it is open.
function ns.ShowSettings(WCL)
  local Kit = ns.PlanKit
  if not Kit or not Kit.window then return false end
  local f = ns.settingsWindow
  if not f then
    f = Kit.window("WowCoachSettings", 612, 600)
    f:SetFrameStrata("FULLSCREEN")
    local page = ns.BuildOptions(WCL, f)
    page:SetPoint("TOPLEFT", 0, 0)
    page:SetPoint("BOTTOMRIGHT", 0, 8)
    page:Show()
    Kit.finish(f)
    local function layer() if ns.PlanUI then ns.PlanUI:Layer() end end
    f:SetScript("OnShow", layer)
    f:SetScript("OnHide", layer)
    ns.settingsWindow = f
  end
  f:Show()
  if ns.PlanUI then ns.PlanUI:Layer() end
  if ns.Pad then ns.Pad:Wake() end
  WCL:RefreshOptions()
  return true
end
