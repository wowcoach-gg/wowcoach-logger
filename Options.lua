-- The options page, built from plain frames and stock templates.

local _, ns = ...
ns = ns or {}

local function label(parent, text, template)
  local fs = parent:CreateFontString(nil, "ARTWORK", template or "GameFontHighlight")
  fs:SetJustifyH("LEFT")
  fs:SetText(text)
  return fs
end

function ns.BuildOptions(WCL)
  if not CreateFrame then return end
  local outer = CreateFrame("Frame", "WowCoachLoggerOptions")
  outer.name = "WowCoach Logger"
  -- Some Settings builds call these on every panel; they must exist.
  outer.OnCommit = function() end
  outer.OnDefault = function() end
  outer.OnRefresh = function() end

  -- Everything sits in a scroll frame: the page is taller than the window.
  local scroll = CreateFrame("ScrollFrame", "WowCoachLoggerOptionsScroll", outer, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 0, -4)
  scroll:SetPoint("BOTTOMRIGHT", -28, 4)
  local panel = CreateFrame("Frame", nil, scroll)
  panel:SetSize(620, 900)
  scroll:SetScrollChild(panel)

  local refreshers = {}
  local function onRefresh(fn) table.insert(refreshers, fn) end
  local function changed() WCL:Evaluate() end

  local y = -16
  local function place(widget, x, gap)
    widget:SetPoint("TOPLEFT", panel, "TOPLEFT", x or 16, y)
    y = y - (gap or 26)
  end

  local function heading(text)
    y = y - 10
    place(label(panel, text, "GameFontNormal"), 16, 22)
  end

  local function note(text)
    local fs = label(panel, text, "GameFontDisableSmall")
    fs:SetWidth(560)
    place(fs, 40, 20)
  end

  -- Clicking the words next to a box or radio also clicks it.
  local function clickableLabel(button, text)
    local fs = label(button, text)
    fs:SetPoint("LEFT", button, "RIGHT", 6, 0)
    button:SetHitRectInsets(0, -360, 0, 0)
    button.label = fs
    return fs
  end

  local function checkbox(text, key, onChange)
    local box = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
    box:SetSize(24, 24)
    clickableLabel(box, text)
    box:SetScript("OnClick", function(self)
      WCL.db[key] = self:GetChecked() and true or false
      if onChange then onChange() else changed() end
    end)
    onRefresh(function() box:SetChecked(WCL.db[key] == true) end)
    place(box, 30)
    return box
  end

  -- A group of radio buttons that sets one setting to one of several values.
  local function radios(key, options, onPick, indent)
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
      place(button, indent or 34, 24)
    end
    onRefresh(function()
      for _, button in ipairs(buttons) do button:SetChecked(WCL.db[key] == button.value) end
    end)
    return buttons
  end

  -- Title and live status --------------------------------------------------
  place(label(panel, "WowCoach Logger", "GameFontNormalLarge"), 16, 24)
  local intro = label(panel, "Records a combat log for you, so every run can be coached on forever.wowcoach.gg.", "GameFontHighlightSmall")
  intro:SetWidth(580)
  place(intro, 16, 28)

  local status = label(panel, "", "GameFontHighlight")
  status:SetWidth(410)
  status:SetWordWrap(true)
  place(status, 16, 0)
  local toggle = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  toggle:SetSize(160, 22)
  toggle:SetPoint("TOPLEFT", panel, "TOPLEFT", 440, y + 4)
  toggle:SetScript("OnClick", function()
    WCL:Slash(WCL:IsLogging() and "stop" or "start")
  end)
  y = y - 40
  onRefresh(function()
    local logging = WCL:IsLogging()
    status:SetText((logging and "|cffef5350REC|r  " or "|cff9e9e9eOFF|r  ") .. WCL:StatusText())
    toggle:SetText(logging and "Stop recording now" or "Start recording now")
  end)

  -- When ---------------------------------------------------------------------
  heading("When should it record?")
  radios("mode", {
    { value = "auto", text = "Automatically, in the places below" },
    { value = "ask", text = "Ask me each time I enter one of them" },
    { value = "off", text = "Never, I'll use /combatlog myself" },
  })

  heading("Where?")
  checkbox("Dungeons", "dungeons")
  checkbox("Raids", "raids")
  checkbox("Battlegrounds", "battlegrounds")
  checkbox("Arenas", "arenas")
  checkbox("Scenarios", "scenarios")
  checkbox("Everywhere else (open world, makes big files)", "world")

  -- Stopping ------------------------------------------------------------------
  heading("When should it stop?")
  radios("stopWhen", {
    { value = "leave", text = "After I leave" },
    { value = "never", text = "Keep going until I stop it" },
  })

  local delayOptions = {}
  for _, seconds in ipairs(WCL.STOP_DELAYS) do
    local text
    if seconds == 0 then text = "Right away"
    elseif seconds < 60 then text = seconds .. " seconds after I leave"
    elseif seconds == 60 then text = "1 minute after I leave"
    else text = (seconds / 60) .. " minutes after I leave" end
    table.insert(delayOptions, { value = seconds, text = text })
  end
  local delayButtons = radios("stopDelay", delayOptions, function(seconds) WCL:SetStopDelay(seconds) end, 58)
  onRefresh(function()
    for _, button in ipairs(delayButtons) do
      local enabled = WCL.db.stopWhen == "leave"
      if button.SetEnabled then button:SetEnabled(enabled) end
      if enabled then button.label:SetTextColor(1, 1, 1) else button.label:SetTextColor(0.5, 0.5, 0.5) end
    end
  end)
  note("A wait keeps one log when you step out for a moment and come back.")

  checkbox("Keep recording while I'm dead or running back", "keepWhileDead")

  -- Advanced Combat Logging ----------------------------------------------------
  heading("Advanced Combat Logging")
  note("Adds health and positions to the log. WowCoach needs it for the full report.")
  radios("advanced", {
    { value = "enable", text = "Turn it on for me" },
    { value = "warn", text = "Just remind me when it's off" },
    { value = "ignore", text = "Leave it alone" },
  })

  -- Messages ---------------------------------------------------------------------
  heading("Messages, badge and minimap")
  checkbox("Chat messages when recording starts and stops", "chat", function() WCL:Notify() end)
  checkbox("A one-line recap when a run ends (time, boss kills, your deaths), even with chat messages off", "recap", function() WCL:Notify() end)
  checkbox("Tell me when a log has run over an hour outside the places I chose", "longLogReminder", function() WCL:Notify() end)
  checkbox("Show the recording badge on screen", "indicator", function() WCL:Notify() end)
  checkbox("Lock the badge (clicks pass through it)", "indicatorLocked", function() WCL:Notify() end)
  checkbox("Show the WowCoach button at the minimap", "minimap", function() WCL:Notify() end)

  local reset = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  reset:SetSize(170, 22)
  reset:SetText("Reset badge position")
  reset:SetScript("OnClick", function()
    WCL.db.indicatorPoint = nil
    WCL:PlaceIndicator()
  end)
  place(reset, 34, 30)

  function WCL:RefreshOptions()
    if not self.db then return end
    for _, fn in ipairs(refreshers) do pcall(fn) end
  end

  panel:SetHeight(-y + 20)
  outer:SetScript("OnShow", function() WCL:RefreshOptions() end)

  if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
    local category = Settings.RegisterCanvasLayoutCategory(outer, outer.name)
    Settings.RegisterAddOnCategory(category)
    WCL.optionsCategory = category
  elseif InterfaceOptions_AddCategory then
    InterfaceOptions_AddCategory(outer)
    WCL.optionsPanel = outer   -- only once it's registered, so /wowcoach can open it
  end
end
