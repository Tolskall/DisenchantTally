-- Part of Disenchant Dealer, free software under the GNU GPL v3 (LICENSE.txt); credits in README.txt.
-- Disenchant Dealer: buttons, so nothing needs typing.
-- Minimap button: left-click opens the disenchant bar, right-click the statistics, middle- or Ctrl-click the button
-- board. The bar and the board can have a key binding too.

local _, ns = ...
local say = ns.say

-- Key bindings (Esc > Options > Key Bindings > AddOns > Disenchant Dealer) call these.
BINDING_NAME_DISENCHANTTALLY_BAR = "Open or close the disenchant bar"
function DisenchantTally_ToggleBar() if ns.commands.bar then ns.commands.bar() end end

----------------------------------------------------------------------------------------------
-- Minimap button (drag it around the minimap edge)
----------------------------------------------------------------------------------------------
local button

local function Settings()
  local db = ns.DB()
  db.minimap = db.minimap or { angle = 200 }
  return db.minimap
end

local function Place()
  local angle = math.rad(Settings().angle or 200)
  local radius = Minimap:GetWidth() / 2 + 10
  button:ClearAllPoints()
  button:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function Create()
  if button or not Minimap then return end
  button = CreateFrame("Button", "DisenchantTallyMinimapButton", Minimap)
  button:SetSize(31, 31)
  button:SetFrameStrata("MEDIUM")
  button:SetFrameLevel(8)
  button:RegisterForClicks("AnyUp")
  button:RegisterForDrag("LeftButton")
  button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  local background = button:CreateTexture(nil, "BACKGROUND")
  background:SetSize(20, 20)
  background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  background:SetPoint("TOPLEFT", 7, -5)
  local icon = button:CreateTexture(nil, "ARTWORK")
  icon:SetSize(17, 17)
  icon:SetTexture("Interface\\Icons\\INV_Enchant_Disenchant")
  icon:SetPoint("TOPLEFT", 7, -6)
  local border = button:CreateTexture(nil, "OVERLAY")
  border:SetSize(53, 53)
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetPoint("TOPLEFT")

  button:SetScript("OnClick", function(_, mouse)
    if mouse == "MiddleButton" or IsControlKeyDown() then
      if ns.ToggleBoard then ns.ToggleBoard() end
    elseif mouse == "RightButton" then
      if ns.ToggleStatsWindow then ns.ToggleStatsWindow() end
    elseif ns.commands.bar then
      ns.commands.bar()
    end
  end)
  button:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
      local mx, my = Minimap:GetCenter()
      local scale = Minimap:GetEffectiveScale()
      local cx, cy = GetCursorPosition()
      Settings().angle = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
      Place()
    end)
  end)
  button:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  button:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText("Disenchant Dealer")
    GameTooltip:AddLine("Left: disenchant bar", 1, 1, 1)
    GameTooltip:AddLine("Right: statistics", 1, 1, 1)
    GameTooltip:AddLine("Middle or Ctrl: all buttons", 1, 1, 1)
    GameTooltip:AddLine("Drag to move", 0.6, 0.6, 0.6)
    GameTooltip:Show()
  end)
  button:SetScript("OnLeave", function() GameTooltip:Hide() end)
  Place()
  if Settings().hide then button:Hide() end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", ns.Safe(function() if ns.DB() then Create() end end))

ns.commands.minimap = function()
  local s = Settings()
  s.hide = not s.hide or nil
  if not button then Create() end
  if s.hide then button:Hide() else button:Show() end
  say("Minimap button " .. (s.hide and "hidden. /ddealer minimap brings it back." or "shown."))
end
ns.loaded = ns.loaded or {}
ns.loaded.Buttons = true
