-- The WowCoach button at the minimap, drawn by ourselves, no library: a click
-- opens the raid plan or your own job, a right-click the options.

local _, ns = ...
ns = ns or {}

local ICON = "Interface\\AddOns\\WowCoachLogger\\icon"

function ns.BuildMinimap(WCL)
  if not CreateFrame or not Minimap then return end
  local b = CreateFrame("Button", "WowCoachLoggerMinimapButton", Minimap)
  b:SetSize(30, 30)
  b:SetFrameStrata("MEDIUM")
  b:SetFrameLevel(8)
  b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  b:RegisterForDrag("LeftButton")

  local icon = b:CreateTexture(nil, "ARTWORK")
  icon:SetAllPoints()
  icon:SetTexture(ICON)
  local glow = b:CreateTexture(nil, "HIGHLIGHT")
  glow:SetAllPoints()
  glow:SetTexture(ICON)
  glow:SetBlendMode("ADD")
  glow:SetAlpha(0.35)

  -- On the edge of the minimap, at the angle the player chose.
  local function place()
    local angle = math.rad(WCL.db.minimapAngle)
    local radius = (Minimap:GetWidth() or 140) / 2 + 6
    b:ClearAllPoints()
    b:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
    if WCL.db.minimap then b:Show() else b:Hide() end
  end

  local function follow()
    local x, y = Minimap:GetCenter()
    local scale = Minimap:GetEffectiveScale()
    local cx, cy = GetCursorPosition()
    WCL.db.minimapAngle = math.deg(math.atan2(cy / scale - y, cx / scale - x)) % 360
    place()
  end

  b:SetScript("OnClick", function(_, button) WCL:Click(button) end)
  b:SetScript("OnDragStart", function()
    if GameTooltip then GameTooltip:Hide() end
    b:SetScript("OnUpdate", follow)
  end)
  b:SetScript("OnDragStop", function() b:SetScript("OnUpdate", nil) end)
  b:SetScript("OnEnter", function() WCL:ClickTip(b, "Drag to move.") end)
  b:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)

  WCL.minimapButton = b
  WCL:OnChange(place)
  place()
  -- Another size of the minimap, from the game's edit mode or another addon.
  pcall(Minimap.HookScript, Minimap, "OnSizeChanged", place)
end
