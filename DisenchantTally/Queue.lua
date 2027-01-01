-- Part of Disenchant Dealer, free software under the GNU GPL v3 (LICENSE.txt); credits in README.txt.
-- Disenchant Dealer: the disenchant bar
-- A small movable bar with one button that disenchants the next eligible item in your bags.
-- One click or key press does one disenchant: Blizzard requires a press per cast, so nothing is automatic.
-- Left-click: disenchant the item shown. Right-click: block that item (it stays in your bags).
--
-- Feature ideas from Disenchantry's description (queue bar, hotkey, protection, blacklist).
-- Some code here is adapted from Pint's Disenchant 1.2.5 (PintsDisenchant.lua) by Jake (Pint's Add-ons), GPL-3.0:
-- https://github.com/Pints-Addons/PintsDisenchant . It is IsDoomed, SlotHolds, Busy, the start and end of the button's
-- PreClick (refuse a click while busy, re-aim, note what was clicked), and the steps that block an item after two
-- refusals and skip a slot that was just disenchanted. Changed for this addon by Tolskall in December 2026.
-- Ideas from it too: cast and target in one step, disarm in combat.

local _, ns = ...
local GetItemInfo = C_Item.GetItemInfo
local say, Money, Usable = ns.say, ns.Money, ns.Usable

local queue = {}          -- eligible items in bag order
local held = {}           -- items kept back, each with a reason (for /ddealer protect list)
local doomed = {}         -- ["bag:slot"] = { id, t }: just disenchanted, still sitting in the slot
local lastClicked         -- { id, bag, slot, at } for the last item the button was fired at
local bar, nextBtn, refreshPending
local priceOverride       -- "disenchant them anyway": price check off until /reload or logout

BINDING_HEADER_DISENCHANTTALLY = "Disenchant Dealer"
_G["BINDING_NAME_CLICK DisenchantTallyNext:LeftButton"] = "Disenchant next item (bar must be open)"

local function S()
  local db = ns.DB()
  db.queue = db.queue or {}
  local s = db.queue
  if s.blues == nil then s.blues = true end
  if s.protect == nil then s.protect = true end
  s.blocked = s.blocked or {}   -- [itemID] = "you" or "refused"
  s.fails = s.fails or {}       -- [itemID] = refusals so far
  return s
end

----------------------------------------------------------------------------------------------
-- Which bag items are worth disenchanting
----------------------------------------------------------------------------------------------
-- Adapted from Pint's Disenchant (GPL-3.0; see the top of the file).
local function IsDoomed(bag, slot, id)
  local key = bag .. ":" .. slot
  local d = doomed[key]
  if not d then return false end
  if d.id ~= id or GetTime() - d.t > 6 then doomed[key] = nil; return false end
  return true
end

-- Items the game hadn't loaded at the last scan: their GET_ITEM_INFO_RECEIVED brings a rescan, others don't.
local waitingInfo = {}
-- What one scan has already worked out per item link: copies of a link are worth the same within a scan.
-- [link] = { value, iv, paidDone, paid }
local valued = {}

local function Consider(bag, slot, info, s, salv)
  local id, link = info.itemID, info.hyperlink
  if not (Usable(id) and Usable(link)) then return end
  local name, _, q, ilvl, _, _, _, _, equipLoc, icon, _, class = GetItemInfo(link)
  if not (q and ilvl and class) then waitingInfo[id] = true; return end  -- not loaded yet; its info event rescans
  if (class ~= 2 and class ~= 4) or q < 2 or q > 4 then return end
  if equipLoc == "" or equipLoc == "INVTYPE_BODY" or equipLoc == "INVTYPE_TABARD" then return end
  if ns.NoDE and ns.NoDE[id] then return end            -- can never be disenchanted
  local e = { bag = bag, slot = slot, id = id, link = link, name = name, q = q, ilvl = ilvl, class = class,
              icon = icon or info.iconFileID }
  local function hold(why) e.why = why; held[#held + 1] = e end
  if s.blocked[id] then return hold(s.blocked[id] == "refused" and "the game refused it" or "you blocked it") end
  if info.isLocked or IsDoomed(bag, slot, id) then return end
  if q == 4 and not s.epics then return hold("epic") end
  if q == 3 and not s.blues then return hold("blue") end
  if s.maxIlvl and ilvl > s.maxIlvl then return hold("above item level " .. s.maxIlvl) end
  local v = valued[link]
  if not v then
    v = {}
    local m = ns.Expected(ilvl, q, class, salv) or ns.Expected(ilvl, q, class, false)
    if m then v.value = (ns.ValueOf(m)) end
    v.iv = ns.ItemSaleValue(link)
    valued[link] = v
  end
  e.value, e.iv = v.value, v.iv
  if s.protect and not priceOverride and e.iv and e.value and e.value > 0 and e.iv * ns.AH_CUT > e.value then
    -- Bought for less than it disenchants for? Then you bought it to disenchant: don't hold it back.
    if not v.paidDone then v.paidDone, v.paid = true, ns.PaidFor(link) end
    local paid = v.paid
    if not (paid and paid < e.value) then
      e.price = true
      return hold(string.format("sells for %s, disenchants for %s", Money(e.iv * ns.AH_CUT), Money(e.value)))
    end
  end
  queue[#queue + 1] = e
end

local function Scan()
  wipe(queue); wipe(held); wipe(waitingInfo); wipe(valued)
  local s = S()
  local salv = ns.SalvagerActive()
  for bag = 0, NUM_BAG_SLOTS do
    for slot = 1, C_Container.GetContainerNumSlots(bag) do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info then Consider(bag, slot, info, s, salv) end
    end
  end
end

----------------------------------------------------------------------------------------------
-- The secure button. Attributes may only change out of combat.
----------------------------------------------------------------------------------------------
local function ClearSalvager()
  nextBtn:SetAttribute("item1", nil)
  nextBtn:SetAttribute("shift-type1", nil)
  nextBtn:SetAttribute("shift-spell1", nil)
  nextBtn:SetAttribute("shift-macrotext1", nil)
  nextBtn.salvager = nil
end

local function Arm(e)
  ClearSalvager()
  nextBtn:SetAttribute("macrotext1", nil)
  nextBtn:SetAttribute("type1", "spell")
  nextBtn:SetAttribute("spell1", ns.DE_NAME)
  nextBtn:SetAttribute("target-bag", e.bag)
  nextBtn:SetAttribute("target-slot", e.slot)
  nextBtn.item = e
end

-- The Salvager's buff is gone and you have one in your bags: the click places it (a 10-second cast).
-- Shift-click still disenchants e without it.
local function ArmSalvager(e)
  Arm(e)
  nextBtn:SetAttribute("type1", "item")
  nextBtn:SetAttribute("item1", "item:" .. ns.SALVAGER_ITEM_ID)
  nextBtn:SetAttribute("shift-type1", "spell")
  nextBtn:SetAttribute("shift-spell1", ns.DE_NAME)
  nextBtn.salvager = true
end

local function Disarm()
  ClearSalvager()
  nextBtn:SetAttribute("macrotext1", nil)
  nextBtn:SetAttribute("type1", nil)
  nextBtn:SetAttribute("spell1", nil)
  nextBtn:SetAttribute("target-bag", nil)
  nextBtn:SetAttribute("target-slot", nil)
  nextBtn.item = nil
end

-- A spell cursor already up (the glowing hand) when you press the bar. SpellStopTargeting() is protected
-- since patch 2.0.1: called from the PreClick, which is addon code, the game blocked it ("blocked from an action
-- only available to the Blizzard UI"). /stopspelltarget is Blizzard's own secure slash command, so for this
-- one press the button runs it as a macro, then the same cast as always. target-bag and target-slot stay set, so
-- the secure click still aims at the bar's item. PostClick puts the button back; Arm and Disarm clear it too.
local STOP = "/stopspelltarget\n"
local function Unstick(self)
  if self.salvager and not IsShiftKeyDown() then       -- this press places the Salvager
    self:SetAttribute("type1", "macro")
    self:SetAttribute("macrotext1", STOP .. "/use item:" .. ns.SALVAGER_ITEM_ID)
  elseif self.salvager then                            -- Shift: disenchant without it
    self:SetAttribute("shift-type1", "macro")
    self:SetAttribute("shift-macrotext1", STOP .. "/cast " .. ns.DE_NAME)
  else
    self:SetAttribute("type1", "macro")
    self:SetAttribute("macrotext1", STOP .. "/cast " .. ns.DE_NAME)
  end
  self.unstuck = true
end

-- What the bar does about the Salvager (ns.SalvagerPlan): "on", "away", "place" or "none".
-- With "Place a Salvager from the bar" off (/ddealer salvplace) it never places one or asks.
local function Plan()
  if S().noSalvPlace or not ns.SalvagerPlan then return "off" end
  return ns.SalvagerPlan()
end
local awayAsked, awayOK      -- stepped away: when the bar last asked, and whether you said "without it"

-- Is the item the button points at still in that slot? (SlotHolds and Busy: adapted from Pint's Disenchant, GPL-3.0.)
local function SlotHolds(e)
  if type(e) ~= "table" then return false end
  local info = C_Container.GetContainerItemInfo(e.bag, e.slot)
  return info ~= nil and info.itemID == e.id and not info.isLocked and not IsDoomed(e.bag, e.slot, e.id)
end

-- Clicking while a cast or the loot window is still going makes the game refuse the next item.
local function Busy()
  if UnitCastingInfo("player") then return "still casting" end
  if UnitChannelInfo("player") then return "still channeling" end
  if LootFrame and LootFrame:IsShown() then return "loot window open" end
end

----------------------------------------------------------------------------------------------
-- Hover help for the button. A full item tooltip picks up lines from every price addon (and the
-- "currently equipped" comparisons) and sits over the screen while you click, so by default the
-- button only shows how to use it, in a tooltip of its own that holds no item and that other
-- addons don't touch. The hint goes away on the first click. Hold Shift for the item's full tooltip.
-- /ddealer bartip short | off | full
----------------------------------------------------------------------------------------------
---@type GameTooltip?
local tip

local function TipMode() return S().tip or "short" end

local function HideTips()
  if tip then tip:Hide() end
  if nextBtn and GameTooltip:IsOwned(nextBtn) then GameTooltip:Hide() end
end

local function ShowTip(btn)
  HideTips()
  local mode = TipMode()
  if IsShiftKeyDown() or mode == "full" then
    local e = btn.item
    GameTooltip:SetOwner(btn, "ANCHOR_TOP")
    if e then GameTooltip:SetBagItem(e.bag, e.slot) else GameTooltip:SetText("Disenchant Dealer") end
    GameTooltip:AddLine("Left-click: disenchant. Right-click: block this item.", 0.61, 0.48, 1, true)
    GameTooltip:Show()
    return
  end
  if mode == "off" then return end
  if not tip then tip = CreateFrame("GameTooltip", "DisenchantTallyTip", UIParent, "GameTooltipTemplate") --[[@as GameTooltip]] end
  tip:SetOwner(btn, "ANCHOR_TOP")
  if btn.salvager then
    tip:SetText("Left-click: place a Salvager", 1, 1, 1)
    tip:AddLine("Shift-click: disenchant without it", 1, 1, 1)
  else
    tip:SetText("Left-click: disenchant", 1, 1, 1)
  end
  tip:AddLine("Right-click: block this item", 1, 1, 1)
  tip:AddLine("Hold Shift: item details", 0.6, 0.6, 0.6)
  tip:Show()
end

-- The Salvager clock has the bar's third line to itself: on the end of the second line it was cut off.
-- What it says is worked out in DisenchantTally.lua (ns.SalvagerClock), the same line as at the top of the board.
local function Clock(secs) return string.format("%d:%02d", math.floor(secs / 60), math.floor(secs % 60)) end

-- Gold and silver only, to fit the bar: 1g 4s, 95s.
local function Rounded(c)
  c = math.floor((c or 0) / 100 + 0.5)
  if c >= 100 then return string.format("%dg %ds", math.floor(c / 100), c % 100) end
  return c .. "s"
end

-- "  |  session +12g 30s, 21g/h": this session's profit on the bar (/ddealer barprofit to hide it).
local function ProfitTag()
  if S().noProfit or not ns.SessionProfit then return "" end
  local p = ns.SessionProfit()
  if not p then return "" end
  local sign = p.profit >= 0 and "|cff40ff40+" or "|cffff6060-"
  local hour = p.hourly and string.format(", %s%s/h", p.hourly >= 0 and "" or "-", Rounded(math.abs(p.hourly))) or ""
  return string.format("  |  session %s%s%s|r", sign, Rounded(math.abs(p.profit)), hour)
end

-- The bar is redrawn every second; its text and icon are only handed to the game when they change.
local function Put(fs, text)
  if fs.shownText ~= text then fs.shownText = text; fs:SetText(text) end
end
local function PutIcon(icon)
  if bar.shownIcon ~= icon or bar.iconSet == nil then bar.shownIcon, bar.iconSet = icon, true; bar.icon:SetTexture(icon) end
end

local function UpdateBar(tick)
  if not bar then return end
  -- The plan changes on its own too (your Salvager runs out while you're away): re-aim the button then.
  local plan, left = Plan()
  if tick and nextBtn and not InCombatLockdown() and plan ~= bar.plan then ns.RefreshQueue() end
  -- A full tooltip that is up (Shift or "full" mode) follows the button to the next item.
  if not tick and nextBtn and GameTooltip:IsOwned(nextBtn) and (IsShiftKeyDown() or TipMode() == "full") then ShowTip(nextBtn) end
  local e = queue[1]
  if InCombatLockdown() then
    Put(bar.text, "|cffff6060In combat: paused|r")
    Put(bar.sub, "")
    Put(bar.clock, "")
    PutIcon(nil)
    return
  end
  Put(bar.clock, ns.SalvagerClock and ns.SalvagerClock() or "")
  local priceHeld, nPrice = nil, 0
  for _, h in ipairs(held) do if h.price then priceHeld = priceHeld or h; nPrice = nPrice + 1 end end
  if e and nextBtn.salvager then
    local _, _, count = Plan()
    PutIcon(C_Item.GetItemIconByID(ns.SALVAGER_ITEM_ID))
    Put(bar.text, "|cff40c040Place a Salvager|r  (" .. (count or 0) .. " in bags)")
    Put(bar.sub, string.format("%d to disenchant  |  Shift-click: without it", #queue))
  elseif e and plan == "away" and not awayOK then
    PutIcon(e.icon)
    Put(bar.text, "|cffff6060Salvager out of reach|r  " .. Clock(left or 0))
    Put(bar.sub, "Or click twice to disenchant without it")
  elseif e then
    PutIcon(e.icon)
    Put(bar.text, string.format("%s (%d)", e.link, e.ilvl))
    local worth = e.value and e.value > 0 and ("~" .. Money(e.value)) or "value unknown"
    Put(bar.sub, string.format("%s  |  %d in queue%s%s", worth, #queue, ProfitTag(),
      priceOverride and "  |  price check off" or ""))
  elseif priceHeld then
    -- Everything left is held back for price. Say so plainly; one click on the bar lets them through.
    PutIcon(priceHeld.icon)
    Put(bar.text, string.format("|cffffd040%d held back: sell %s, DE %s|r", nPrice,
      Rounded(priceHeld.iv * ns.AH_CUT), Rounded(priceHeld.value)))
    Put(bar.sub, "Click to disenchant them anyway")
  else
    PutIcon(nil)
    Put(bar.text, "Nothing to disenchant")
    Put(bar.sub, #held > 0 and (#held .. " kept back: /ddealer protect list") or (ProfitTag():gsub("^  |  ", "")))
  end
end

local function Refresh()
  refreshPending = nil
  if not nextBtn then return end
  if InCombatLockdown() then UpdateBar(); return end
  Scan()
  local plan = Plan()
  bar.plan = plan
  if plan ~= "away" then awayOK = nil end
  if queue[1] and plan == "place" then ArmSalvager(queue[1])
  elseif queue[1] then Arm(queue[1]) else Disarm() end
  UpdateBar()
end

local SafeRefresh = ns.Safe(Refresh, "bar refresh")
local function Soon(delay)
  if refreshPending then return end
  refreshPending = true
  C_Timer.After(delay or 0.2, SafeRefresh)
end
ns.RefreshQueue = Soon
ns.QueueSettings = S

local function Block(id, why)
  local s = S()
  s.blocked[id] = why
  s.fails[id] = nil
end

local function CreateBar()
  bar = CreateFrame("Frame", "DisenchantTallyBar", UIParent, "BackdropTemplate")
  bar:SetSize(312, 66)                               -- three lines: item, worth and queue, the Salvager clock
  bar:SetFrameStrata("MEDIUM")
  ns.StyleWindow(bar)
  bar:SetMovable(true)
  bar:SetClampedToScreen(true)
  bar:EnableMouse(true)
  bar:RegisterForDrag("LeftButton")
  bar:SetScript("OnDragStart", function(self) if not InCombatLockdown() then self:StartMoving() end end)
  -- Once a second while the bar is on screen, keeps the Salvager's time left current. A timer, not
  -- OnUpdate, so nothing runs on the frames in between; it stops when the bar is hidden, and showing
  -- the bar starts it again.
  local Tick = ns.Safe(UpdateBar, "bar tick")
  local ticking
  local function TickLoop()
    if not bar:IsVisible() then ticking = nil return end
    if ns.TickBarStats then ns.TickBarStats() end
    Tick(true)
    C_Timer.After(1, TickLoop)
  end
  bar:SetScript("OnShow", function()
    if ticking then return end
    ticking = true
    C_Timer.After(1, TickLoop)
  end)
  bar:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint()
    S().pos = { point, relPoint, x, y }
    if ns.UpdateBarStats then ns.UpdateBarStats() end        -- under or above, where there is room now
  end)
  local pos = S().pos
  if pos then bar:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4]) else bar:SetPoint("CENTER", UIParent, "CENTER", 0, -180) end

  -- The secure button covers the icon and text; the bar's edges and the strip left of it stay draggable. It starts right of
  -- the statistics arrow, so a click on the arrow can never disenchant.
  nextBtn = CreateFrame("Button", "DisenchantTallyNext", bar, "SecureActionButtonTemplate")
  nextBtn:SetPoint("TOPLEFT", 30, -6)
  nextBtn:SetPoint("BOTTOMRIGHT", -46, 6)
  nextBtn:RegisterForClicks("AnyUp", "AnyDown")
  nextBtn:SetAttribute("useOnKeyDown", false) -- act once, on release, for mouse and key binding alike
  nextBtn:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")

  bar.icon = nextBtn:CreateTexture(nil, "ARTWORK")
  bar.icon:SetSize(36, 36)
  bar.icon:SetPoint("LEFT", 2, 0)
  bar.text = nextBtn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  bar.text:SetPoint("TOPLEFT", nextBtn, "TOPLEFT", 46, -4)
  bar.text:SetPoint("RIGHT", nextBtn, "RIGHT", -2, 0)
  bar.text:SetJustifyH("LEFT")
  bar.text:SetWordWrap(false)
  bar.sub = nextBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  bar.sub:SetPoint("TOPLEFT", bar.text, "BOTTOMLEFT", 0, -4)
  bar.sub:SetPoint("RIGHT", nextBtn, "RIGHT", -2, 0)
  bar.sub:SetJustifyH("LEFT")
  bar.sub:SetWordWrap(false)                         -- one line: the end is cut, never spills off the bar
  bar.clock = nextBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  bar.clock:SetPoint("TOPLEFT", bar.sub, "BOTTOMLEFT", 0, -4)
  bar.clock:SetPoint("RIGHT", nextBtn, "RIGHT", -2, 0)
  bar.clock:SetJustifyH("LEFT")
  bar.clock:SetWordWrap(false)

  -- Partly adapted from Pint's Disenchant (GPL-3.0; see the top of the file); the Salvager steps are this addon's own.
  nextBtn:SetScript("PreClick", ns.Safe(function(self, button, down)
    if down or InCombatLockdown() then return end
    if button ~= "LeftButton" then return end
    local why = Busy()
    if why then
      Disarm()
      UIErrorsFrame:AddMessage("Disenchant Dealer: wait, " .. why, 1, 0.82, 0)
      Soon(0.3)
      return
    end
    if not SlotHolds(self.item) then Refresh() end      -- re-aim before the click goes through
    if self.salvager and not IsShiftKeyDown() then      -- this click places the Salvager
      if self.item and SpellIsTargeting() then Unstick(self) end
      lastClicked = nil
      return
    end
    local plan, left = Plan()
    if plan ~= "away" then awayOK = nil
    elseif self.item and not awayOK then                -- the buff is gone but yours is still up
      if awayAsked and GetTime() - awayAsked < 5 then
        awayOK = true                                   -- pressed again: without it, until things change
      else
        awayAsked = GetTime()
        Disarm()
        UIErrorsFrame:AddMessage("Disenchant Dealer: your Salvager is out of reach (" .. Clock(left) .. " left: stepped"
          .. " away, or another layer?). Go back to it, or click again to disenchant without it.", 1, 0.35, 0.35)
        Soon(0.3)
        return
      end
    end
    if self.item and SpellIsTargeting() then Unstick(self) end   -- the cursor is cleared inside this same press
    local it = self.item
    lastClicked = it and { id = it.id, bag = it.bag, slot = it.slot, at = GetTime() } or nil
  end))
  nextBtn:SetScript("PostClick", ns.Safe(function(self, button, down)
    if down then return end
    if tip then tip:Hide() end                        -- the hint has done its job once you click
    if InCombatLockdown() then return end
    if self.unstuck then                              -- back from this press's macro to the usual spell or item
      self.unstuck = nil
      local e = self.item
      if e and self.salvager then ArmSalvager(e) elseif e then Arm(e) end
    end
    if button == "LeftButton" and not self.item and not priceOverride then
      for _, h in ipairs(held) do
        if h.price then                               -- the bar said "click to do them anyway"
          priceOverride = true
          say("Price check off until you /reload or log out: the held-back items are on the bar now. "
            .. "Click again to disenchant. (/ddealer protect price turns the check off for good.)")
          Refresh()
          return
        end
      end
    end
    if button == "RightButton" and self.item then
      Block(self.item.id, "you")
      say("Blocked " .. (self.item.link or "item") .. ". /ddealer unblock to undo.")
      Refresh()
    end
  end))
  nextBtn:SetScript("OnEnter", ns.Safe(ShowTip))
  nextBtn:SetScript("OnLeave", HideTips)

  local close = CreateFrame("Button", nil, bar, "UIPanelCloseButton")
  close:SetSize(22, 22)
  close:SetPoint("TOPRIGHT", 0, 0)
  close:SetScript("OnClick", function()
    if InCombatLockdown() then return end
    bar:Hide()
    S().shown = nil
  end)
  local stats = CreateFrame("Button", nil, bar)
  stats:SetSize(18, 18)
  stats:SetPoint("BOTTOMRIGHT", -5, 6)
  stats:SetNormalTexture("Interface\\Icons\\INV_Misc_Note_02")
  stats:SetScript("OnClick", function() if ns.ToggleStatsWindow then ns.ToggleStatsWindow() end end)
  stats:SetScript("OnEnter", function(self) GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:SetText("Statistics"); GameTooltip:Show() end)
  stats:SetScript("OnLeave", function() GameTooltip:Hide() end)
  if ns.BoardGear then ns.BoardGear(bar, "TOPRIGHT", -25, -4) end   -- the button board
  -- The arrow: this session's statistics under the bar, live while you disenchant. It stays as you left it.
  -- In the very corner, on the bar's border, clear of the secure button (which starts at x = 30).
  local arrow = CreateFrame("Button", nil, bar)
  arrow:SetSize(24, 24)
  arrow:SetPoint("TOPLEFT", 0, 0)
  local function Point()
    local way = S().stats and "Up" or "Down"
    arrow:SetNormalTexture("Interface\\Buttons\\UI-ScrollBar-Scroll" .. way .. "Button-Up")
    arrow:SetPushedTexture("Interface\\Buttons\\UI-ScrollBar-Scroll" .. way .. "Button-Down")
  end
  arrow:SetHighlightTexture("Interface\\Buttons\\UI-ScrollBar-ScrollDownButton-Highlight", "ADD")
  local function Label(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText(S().stats and "Close below bar" or "Session statistics")
    GameTooltip:Show()
  end
  arrow:SetScript("OnClick", ns.Safe(function(self)
    S().stats = not S().stats or nil
    Point()
    ns.ShowBarStats(bar, S().stats == true)
    if GameTooltip:IsOwned(self) then Label(self) end        -- the mouse is still on it: what the next click does
  end, "bar stats"))
  arrow:SetScript("OnEnter", Label)
  arrow:SetScript("OnLeave", function() GameTooltip:Hide() end)
  bar.arrow = arrow
  Point()
  bar:Hide()
end

local function ShowBar(show)
  if InCombatLockdown() then say("Can't open or close the bar in combat.") return end
  if not bar then CreateBar() end
  if show == nil then show = not bar:IsShown() end
  if show then
    bar:Show(); S().shown = true; Refresh()
    if S().stats and ns.ShowBarStats then ns.ShowBarStats(bar, true); ns.UpdateBarStats() end
  else bar:Hide(); S().shown = nil end
end

----------------------------------------------------------------------------------------------
-- The mailbox: auction house purchases come in the mail. Leave the mailbox with more to disenchant
-- than you came with, and the bar opens by itself. /ddealer barmail turns that off.
----------------------------------------------------------------------------------------------
local atMailbox, queuedAtMail

local function LeftMailbox()
  if S().noMail or InCombatLockdown() or (bar and bar:IsShown()) or not queuedAtMail then return end
  Scan()
  local gained = #queue - queuedAtMail
  queuedAtMail = nil
  if gained > 0 then
    ShowBar(true)
    say(string.format("%d new item%s from the mail to disenchant.", gained, gained == 1 and "" or "s"))
  end
end

----------------------------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("BAG_UPDATE_DELAYED")
ev:RegisterEvent("PLAYER_REGEN_DISABLED")
ev:RegisterEvent("PLAYER_REGEN_ENABLED")
ev:RegisterEvent("UI_ERROR_MESSAGE")
ev:RegisterEvent("GET_ITEM_INFO_RECEIVED")
ev:RegisterEvent("MODIFIER_STATE_CHANGED")
ev:RegisterEvent("MAIL_SHOW")
ev:RegisterEvent("MAIL_CLOSED")
ev:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
ev:SetScript("OnEvent", ns.Safe(function(_, event, a1, a2, a3)
  if not ns.DB() then return end
  if event == "MODIFIER_STATE_CHANGED" then
    -- Shift pressed over the button: full item tooltip. Released: back to nothing (or "full" mode).
    if not (nextBtn and bar:IsShown() and (a1 == "LSHIFT" or a1 == "RSHIFT")) then return end
    if a2 == 1 and nextBtn:IsMouseOver() then ShowTip(nextBtn)
    elseif a2 == 0 and GameTooltip:IsOwned(nextBtn) and TipMode() ~= "full" then GameTooltip:Hide() end
    return
  end
  if event == "PLAYER_LOGIN" then
    if S().shown then ShowBar(true) end
  elseif event == "MAIL_SHOW" then
    if not atMailbox then
      atMailbox = true
      Scan()
      queuedAtMail = #queue
    end
  elseif event == "MAIL_CLOSED" then
    if atMailbox then                                -- the game can send this twice
      atMailbox = nil
      C_Timer.After(1, ns.Safe(LeftMailbox))         -- give the last items a moment to settle in the bags
    end
  elseif event == "PLAYER_REGEN_DISABLED" then
    -- Still allowed to change the button here; combat lockdown starts after this event.
    if nextBtn then Disarm(); UpdateBar() end
  elseif event == "PLAYER_REGEN_ENABLED" then
    if bar and bar:IsShown() then Refresh() end
  -- The next two events: adapted from Pint's Disenchant (GPL-3.0; see the top of the file).
  elseif event == "UI_ERROR_MESSAGE" then
    local msg = a2
    if not (Usable(msg) and lastClicked and GetTime() - lastClicked.at < 3) then return end
    if msg == SPELL_FAILED_CANT_BE_DISENCHANTED or msg == ERR_CANT_BE_DISENCHANTED then
      local s = S()
      s.fails[lastClicked.id] = (s.fails[lastClicked.id] or 0) + 1
      if s.fails[lastClicked.id] >= 2 then           -- once can be bad timing; twice means it really can't
        Block(lastClicked.id, "refused")
        say("The game refused that item twice, so it's blocked. /ddealer blocked to see the list.")
      end
      lastClicked = nil
      Soon()
    end
  elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
    if lastClicked and ns.IsDisenchant(a3) then
      S().fails[lastClicked.id] = nil
      doomed[lastClicked.bag .. ":" .. lastClicked.slot] = { id = lastClicked.id, t = GetTime() }
      lastClicked = nil
      Soon(0.1)                                        -- aim at the next item straight away
    end
  elseif event == "GET_ITEM_INFO_RECEIVED" then
    -- Comes for every item any addon or window asks about: rescan only for one the last scan was missing.
    if bar and bar:IsShown() and Usable(a1) and waitingInfo[a1] then Soon() end
  elseif bar and bar:IsShown() then                   -- bags changed
    Soon()
  end
end, "bar"))

----------------------------------------------------------------------------------------------
-- Commands
----------------------------------------------------------------------------------------------
local function ItemFrom(text)
  local id = tonumber(text) or tonumber((text or ""):match("item:(%d+)"))
  if not id and bar and nextBtn and nextBtn.item then id = nextBtn.item.id end
  return id
end

ns.commands.bar = function() ShowBar() end
ns.commands.barmail = function()
  local s = S()
  s.noMail = not s.noMail or nil
  say("Open the bar when you leave the mailbox with new items to disenchant: " .. (s.noMail and "off" or "on"))
end
ns.commands.barprofit = function()
  local s = S()
  s.noProfit = not s.noProfit or nil
  say("Session profit on the bar: " .. (s.noProfit and "off" or "on"))
  UpdateBar()
end

ns.commands.salvplace = function()
  local s = S()
  s.noSalvPlace = not s.noSalvPlace or nil
  say("Place a Salvager from the bar when its buff is gone: " .. (s.noSalvPlace and "off" or "on")
    .. (s.noSalvPlace and "" or ". Shift-click disenchants without it."))
  Soon()
end

ns.commands.bartip = function(rest)
  local s = S()
  if rest == "short" or rest == "off" or rest == "full" then s.tip = rest ~= "short" and rest or nil end
  local mode = TipMode()
  say("Hovering the disenchant button shows: " .. (mode == "short" and "a short hint, gone on your first click"
    or mode == "off" and "nothing" or "the item's full tooltip") .. ". Shift always shows the full tooltip.")
  if rest == "" then say("Change with /ddealer bartip short | off | full.") end
end

ns.commands.block = function(rest)
  local id = ItemFrom(rest)
  if not id then say("Shift-click an item into the command, or open /ddealer bar so I know which one.") return end
  Block(id, "you")
  say("Blocked " .. ns.ItemName(id) .. ".")
  Soon()
end

ns.commands.unblock = function(rest)
  local s = S()
  if rest == "all" then wipe(s.blocked); say("Unblocked everything.") Soon() return end
  local id = tonumber(rest) or tonumber((rest or ""):match("item:(%d+)"))
  if not id then
    local last; for k in pairs(s.blocked) do last = k end
    id = last
  end
  if id and s.blocked[id] then s.blocked[id] = nil; say("Unblocked " .. ns.ItemName(id) .. ".") Soon()
  else say("That item isn't blocked. /ddealer blocked lists them; /ddealer unblock all clears the list.") end
end

ns.commands.blocked = function()
  local s, n = S(), 0
  for id, why in pairs(s.blocked) do
    n = n + 1
    say(string.format("%s (%s)", ns.ItemName(id), why == "refused" and "refused by the game" or "blocked by you"))
  end
  if n == 0 then say("Nothing blocked.") end
end

ns.commands.protect = function(rest)
  local s = S()
  local word, arg = (rest or ""):match("^(%S*)%s*(.-)$")
  if word == "list" then
    Scan()
    if #held == 0 then say("Nothing is being kept back.") end
    for _, e in ipairs(held) do say(string.format("%s: %s", e.link or e.name or e.id, e.why)) end
    return
  elseif word == "price" then
    s.protect = not s.protect
    priceOverride = nil
  elseif word == "blues" then
    s.blues = not s.blues
  elseif word == "epics" then
    s.epics = not s.epics or nil
  elseif word == "ilvl" then
    s.maxIlvl = tonumber(arg)
  end
  say(string.format("Keeping back: items worth more sold than disenchanted %s, blues %s, epics %s, above item level %s.",
    s.protect and "|cff40c040yes|r" or "no", s.blues and "no" or "|cff40c040yes|r", s.epics and "no" or "|cff40c040yes|r",
    s.maxIlvl and tostring(s.maxIlvl) or "none"))
  say("Change with /ddealer protect price | blues | epics | ilvl <number> (blank to clear), or /ddealer protect list.")
  Soon()
end
ns.loaded = ns.loaded or {}
ns.loaded.Queue = true
