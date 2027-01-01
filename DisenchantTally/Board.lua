-- Part of Disenchant Dealer, free software under the GNU GPL v3 (LICENSE.txt); credits in README.txt.
-- Disenchant Dealer: the button board
-- Every chat command on a button, a tick box or a small box to type a price in, so nothing needs typing
-- into chat. Each button runs the same /ddealer command you could type (and its chat line still confirms
-- it), so the board and the commands can never disagree.
-- Opens with /ddealer, a middle- or Ctrl-click on the minimap icon, the gear on the disenchant bar,
-- the statistics window or the buy panel, or a key (Key Bindings, AddOns, Disenchant Dealer).
--
-- The look (a dark window, gold headings, tabs along the top, each option with a line of explanation
-- under it and room around it) follows the idea of Disenchantry's windows (x_Raven_x, MIT); the code is
-- this addon's own.

local _, ns = ...
local board
local item              -- the item put on the item slot: { id, link }

BINDING_NAME_DISENCHANTTALLY_BOARD = "Open or close the button board"
function DisenchantTally_ToggleBoard() if ns.ToggleBoard then ns.ToggleBoard() end end

local function Cmd(text) SlashCmdList.DISENCHANTTALLY(text) end
local function DB() return ns.DB() end
local function Q() return ns.QueueSettings() end
local function B() return ns.BuySettings() end          -- shared by all brackets
local function BB() return (ns.BuyBracket()) end         -- the chosen bracket's own

local WIDTH, PAGE_W = 480, 430
local GREY = { 0.62, 0.62, 0.62 }
local Refresh
local shownStatus       -- the lines at the top, as last handed to the game (they're only set when they change)

local function Tip(widget, text)
  widget:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(text, 1, 1, 1, 1, true)
    GameTooltip:Show()
  end)
  widget:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- A button. With confirm, the first click asks "Click again" and only a second click within 4 seconds acts.
local function MakeButton(parent, text, w, onClick, confirm)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetSize(w, 22)
  b:SetText(text)
  b.label = text
  if board and board.buttons then board.buttons[text] = b end
  b:SetScript("OnClick", ns.Safe(function(self)
    if confirm and not self.armed then
      self.armed = true
      self:SetText("|cffff6060Click again to " .. confirm .. "|r")
      C_Timer.After(4, ns.Safe(function() if self.armed then self.armed = nil; self:SetText(self.label) end end))
      return
    end
    self.armed = nil
    self:SetText(self.label)
    onClick()
    if Refresh then Refresh() end
  end))
  return b
end

----------------------------------------------------------------------------------------------
-- A page: a scrolling column that options are laid down in, top to bottom, with room between them
----------------------------------------------------------------------------------------------
local Page = {}
Page.__index = Page

local function NewPage(index)
  local scroll = CreateFrame("ScrollFrame", "DisenchantTallyBoardPage" .. index, board, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 14, -112)
  scroll:SetPoint("BOTTOMRIGHT", -34, 14)
  local child = CreateFrame("Frame", nil, scroll)
  child:SetSize(PAGE_W, 10)
  scroll:SetScrollChild(child)
  scroll:Hide()
  return setmetatable({ scroll = scroll, f = child, y = -4, first = true }, Page)
end

function Page:Text(text, x, width, color)
  local t = self.f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  t:SetPoint("TOPLEFT", x or 0, self.y)
  t:SetWidth(width or PAGE_W)
  t:SetJustifyH("LEFT")
  t:SetText(text)
  local c = color or GREY
  t:SetTextColor(c[1], c[2], c[3])
  -- How tall it came out: the game measures it; if it can't yet, a guess from its length.
  local guess = math.max(1, math.ceil(#text / ((width or PAGE_W) / 5.2))) * 12
  local measured = t:GetStringHeight()
  return t, (type(measured) == "number" and measured >= 8 and measured <= 72) and measured or guess
end

function Page:Section(title)
  if not self.first then
    self.y = self.y - 6
    ns.Line(self.f, 0, self.y, PAGE_W)
    self.y = self.y - 12
  end
  self.first = false
  local h = self.f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  h:SetPoint("TOPLEFT", 0, self.y)
  h:SetText(title)
  self.y = self.y - 26
  return h
end

-- A text that names the chosen bracket: %s in it becomes "41-45", again at every refresh.
local function Named(widget, text)
  board.named[#board.named + 1] = { widget = widget, text = text }
  widget:SetText((text:gsub("%%s", select(2, ns.BuyBracket()).label)))
end

-- A tick box: the setting's name in gold, what it does in grey underneath.
function Page:Check(text, desc, get, command)
  local c = CreateFrame("CheckButton", nil, self.f, "UICheckButtonTemplate")
  c:SetSize(24, 24)
  c:SetPoint("TOPLEFT", 4, self.y + 2)
  local label = self.f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  label:SetPoint("TOPLEFT", 32, self.y - 3)
  label:SetText(text)
  c.label, c.get = label, get
  c:SetScript("OnClick", ns.Safe(function()
    Cmd(command)
    if Refresh then Refresh() end
  end))
  board.checks[#board.checks + 1] = c
  self.y = self.y - 22
  if desc then
    local _, h = self:Text(desc, 32, PAGE_W - 32)
    self.y = self.y - h
  end
  self.y = self.y - 10
  return c
end

-- A button on the left with what it does beside it.
function Page:Button(text, desc, onClick, confirm)
  local b = MakeButton(self.f, text, 170, onClick, confirm)
  b:SetPoint("TOPLEFT", 4, self.y)
  local h = 22
  if desc then
    local t, th = self:Text(desc, 186, PAGE_W - 186)
    t:SetPoint("TOPLEFT", 186, self.y - (th <= 12 and 5 or 0))
    h = math.max(h, th)
  end
  self.y = self.y - h - 10
  return b
end

-- A name, a small typing box and a Set button (Enter works too), with what it does underneath.
function Page:Entry(text, desc, onSet)
  local label = self.f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  label:SetPoint("TOPLEFT", 4, self.y - 4)
  label:SetText(text)
  local e = CreateFrame("EditBox", nil, self.f, "InputBoxTemplate")
  e:SetSize(70, 20)
  e:SetPoint("TOPLEFT", 186, self.y - 1)
  e:SetAutoFocus(false)
  e:SetMaxLetters(10)
  local function apply()
    e:ClearFocus()
    onSet(e:GetText() or "")
    if Refresh then Refresh() end
  end
  e:SetScript("OnEnterPressed", ns.Safe(apply))
  e:SetScript("OnEscapePressed", function(box) box:ClearFocus(); if Refresh then Refresh() end end)
  local set = MakeButton(self.f, "Set", 50, apply)
  set:SetPoint("TOPLEFT", 264, self.y)
  self.y = self.y - 26
  if desc then
    local _, h = self:Text(desc, 4, PAGE_W - 4)
    self.y = self.y - h
  end
  self.y = self.y - 10
  return e
end

function Page:Paragraph(text)
  local t, h = self:Text(text, 4, PAGE_W - 4)
  self.y = self.y - h - 10
  return t
end

-- The gold line: your gold and the last 24 hours, kept current while the board is open.
-- To take the breakdown out again: set GOLD_BREAKDOWN to false (the line then only shows). To take the whole line
-- out: remove p:Gold() from MainPage.
local GOLD_BREAKDOWN = true
local function SignedMoney(c)
  return (c < 0 and "|cffff6060-" or "|cff40ff40+") .. ns.Money(math.abs(c)) .. "|r"
end

local function GoldLine()
  if not (board.gold and ns.GoldDay) then return end
  local now, total, reasons, away = ns.GoldDay()
  board.gold.text:SetText(string.format("|cffffd100Gold:|r %s     |cffffd100Last 24 hours:|r %s", now and ns.Money(now) or "?", SignedMoney(total)))
  local more = board.gold.more
  if not (more and more:IsShown()) then return end
  local names, sums = {}, {}
  for i, r in ipairs(reasons) do
    if i > 14 then break end                         -- there are about 20 reasons in all; the small ones go
    names[i] = string.format("%s |cff909090(%d)|r", r.why:sub(1, 1):upper() .. r.why:sub(2), r.n)
    sums[i] = SignedMoney(r.d)
  end
  if #names == 0 then names[1], sums[1] = "No gold changes seen.", "" end
  more.names:SetText(table.concat(names, "\n"))
  more.sums:SetText(table.concat(sums, "\n"))
  more.note:SetText(away ~= 0 and ("Not counted: " .. SignedMoney(away) .. " while you were logged out or on another character.") or "")
  more:SetHeight(44 + #names * 16 + (away ~= 0 and 30 or 0))
end

function Page:Gold()
  local g = CreateFrame("Button", nil, self.f)
  g:SetSize(PAGE_W - 8, 24)
  g:SetPoint("TOPLEFT", 4, self.y)
  g.text = g:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  g.text:SetPoint("LEFT", 4, 0)
  board.gold = g
  self.y = self.y - 34
  if not GOLD_BREAKDOWN then return end
  g:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
  Tip(g, "Gold in and out")
  g:SetScript("OnClick", ns.Safe(function()
    if not g.more then
      local m = CreateFrame("Frame", nil, board, "BackdropTemplate")
      g.more = m
      m:Hide()
      m:SetWidth(280)
      m:SetPoint("TOPLEFT", board, "TOPRIGHT", 2, -100)
      m:SetClampedToScreen(true)
      m:SetFrameLevel(board:GetFrameLevel() + 50)  -- over the board's own buttons: at the screen's edge it slides over them
      m:EnableMouse(true)
      ns.StyleWindow(m)
      local title = m:CreateFontString(nil, "OVERLAY", "GameFontNormal")
      title:SetPoint("TOPLEFT", 12, -12)
      title:SetText("Gold, last 24 hours")
      m.names = m:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      m.names:SetPoint("TOPLEFT", 12, -32)
      m.names:SetJustifyH("LEFT")
      m.names:SetSpacing(4)
      m.sums = m:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      m.sums:SetPoint("TOPRIGHT", -12, -32)
      m.sums:SetJustifyH("RIGHT")
      m.sums:SetSpacing(4)
      m.note = m:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
      m.note:SetPoint("BOTTOMLEFT", 12, 10)
      m.note:SetWidth(256)
      m.note:SetJustifyH("LEFT")
    end
    g.more:SetShown(not g.more:IsShown())
    GoldLine()
  end, "gold line"))
end

function Page:Finish()
  self.f:SetHeight(-self.y + 10)
end

----------------------------------------------------------------------------------------------
-- The item slot: put an item on it to block or buy-list that item
----------------------------------------------------------------------------------------------
local function TakeCursorItem()
  local kind, id, link = GetCursorInfo()
  if kind ~= "item" or not id then return false end
  item = { id = id, link = link }
  ClearCursor()
  if Refresh then Refresh() end
  return true
end

local function NeedItem()
  if item then return true end
  ns.say("Put an item on the slot first (pick it up from your bags and click the slot).")
  return false
end

----------------------------------------------------------------------------------------------
-- The pages
----------------------------------------------------------------------------------------------
local TIP_MODES = { { "short", "Short hint" }, { "off", "Nothing" }, { "full", "Full tooltip" } }

local function MainPage(p)
  p:Section("Disenchanting")
  p:Button("Disenchant bar", "Open or close the bar. Each click disenchants the next item.",
    function() if ns.commands.bar then ns.commands.bar() end end)
  p:Button("Statistics", "This session, today, all time and by level, with what you paid and the profit.",
    function() if ns.ToggleStatsWindow then ns.ToggleStatsWindow() end end)
  p:Button("I placed the Salvager", "Counts the next 15 minutes as Salvager, for when the game shows no buff.",
    function() Cmd("placed") end)
  p:Section("Gold")
  p:Gold()
  p:Section("Sessions")
  p:Button("This session in chat", "Disenchants, materials and profit, and your gold and bags at the start against now.",
    function() Cmd("session") end)
  p:Button("Start a new session", "Sessions also start by themselves after an hour without disenchanting.",
    function() Cmd("session new") end)
  p:Button("Undo the last log", "Takes the last disenchant out of the log. Asks for a second click.",
    function() Cmd("undo") end, "undo")
  p:Section("If something goes wrong")
  p:Button("Self-check", "Checks that everything the addon uses is there and prices are coming in.",
    function() Cmd("selftest") end)
  p:Button("Errors", "Errors the addon has hit, in chat. Worth adding to a bug report.", function() Cmd("errors") end)
  p:Button("Clear errors", "Empties the error list. Asks for a second click.", function() Cmd("errors clear") end, "clear")
  p:Section("Help")
  p:Button("What's new", "What changed in each version.", function() Cmd("new") end)
  p:Button("Your buffs", "Lists your buffs, to find the Salvager's if it isn't being seen.", function() Cmd("buffs") end)
  p:Button("All commands in chat", "Every /ddealer command, if you ever want to type one.", function() Cmd("help") end)
  p:Finish()
end

local function SettingsPage(p)
  p:Section("Chat and tooltips")
  p:Check("Chat line after each disenchant", "What came out and what it's worth, right after the materials.",
    function() return not DB().quiet end, "quiet")
  p:Check("Disenchant value on tooltips", "On every piece of gear: what it disenchants for, with and without the Salvager.",
    function() return not DB().noTooltip end, "tooltip")
  p:Check("Warn when the Salvager buff goes", "A sound and a red tag on the bar if the buff runs out while you're disenchanting.",
    function() return not DB().noSalvWarn end, "salvwarn")
  p:Section("Disenchant bar")
  p:Check("Session profit on the bar", "The second line of the bar ends with this session's profit and gold an hour.",
    function() return not Q().noProfit end, "barprofit")
  p:Check("Open the bar after the mailbox", "When you leave the mailbox with new gear to disenchant.",
    function() return not Q().noMail end, "barmail")
  local label = p.f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  label:SetPoint("TOPLEFT", 4, p.y)
  label:SetText("Hovering the bar's button shows:")
  p.y = p.y - 22
  board.tipModes = {}
  for i, m in ipairs(TIP_MODES) do
    local b = MakeButton(p.f, m[2], 110, function() Cmd("bartip " .. m[1]) end)
    b:SetPoint("TOPLEFT", 4 + (i - 1) * 116, p.y)
    board.tipModes[m[1]] = b
  end
  p.y = p.y - 26
  p:Paragraph("Holding Shift always shows the item's full tooltip.")
  p:Section("Keep back from the bar")
  p:Check("Gear worth more sold", "Items that sell for more than they disenchant for, unless you bought them to disenchant.",
    function() return Q().protect end, "protect price")
  p:Check("Blues", nil, function() return not Q().blues end, "protect blues")
  p:Check("Epics", nil, function() return not Q().epics end, "protect epics")
  board.ilvl = p:Entry("Above item level", "Leave it empty for no limit.",
    function(text) Cmd("protect ilvl " .. (text:gsub("%D", ""))) end)
  p:Section("Salvager")
  p:Check("Place a Salvager from the bar", "When the buff runs out and you have one in your bags, the bar's next click places it. Shift-click disenchants without it.",
    function() return not Q().noSalvPlace end, "salvplace")
  p:Check("Count every disenchant as Salvager", "Only for when the Salvager is down and the game shows no buff. Turn it off afterwards.",
    function() return DB().manualSalvager end, "salvager")
  p:Section("Minimap")
  p:Check("Minimap icon", "Left-click: bar. Right-click: statistics. Middle- or Ctrl-click: this board.",
    function() return not (DB().minimap and DB().minimap.hide) end, "minimap")
  p:Finish()
end

local function BuyPage(p)
  -- The level buttons: the same choice as on the buy panel at the auction house, changeable anywhere.
  p:Section("Level")
  board.levels = {}
  for i, d in ipairs(ns.BUY_BRACKETS) do
    local b = MakeButton(p.f, d.label, 80, function() ns.ChooseBracket(d.lo) end)
    b:SetPoint("TOPLEFT", 4 + (i - 1) * 85, p.y)
    b.lo = d.lo
    ns.LevelBar(b)
    board.levels[i] = b
  end
  p.y = p.y - 32
  Named(p:Paragraph("Everything below is for levels 41-45. The buy panel at the auction house opens on the level you pick here."),
    "Everything below is for levels |cffffffff%s|r. The buy panel at the auction house opens on the level you pick here.")
  p:Section("Searching")
  p:Check("Open and search at the auction house", "The buy panel opens beside the auction house and looks up your list.",
    function() return B().auto end, "buy auto")
  p:Check("Pause search while I shop", "The search stops when you search or open something in the auction house yourself. One click on the panel's big button carries on, and so does turning this off.",
    function() return B().pauseShop end, "buy pause")
  Named(p:Check("Also any green 41-45", "Also searches for other green armor and weapons of those levels, not only your list. "
    .. "It makes the search about 30 seconds longer.",
    function() return BB().wide end, "buy wide").label, "Also any green %s")
  Named(p:Section("Price limits"), "Price limits, %s")
  p:Paragraph("It pays up to 90% of what an item disenchants for with an Arcane Salvager down. Every material counts at the lower of its price "
    .. "now and its average over the last three days, so a one-day spike doesn't raise what you pay.")
  board.limitsNow = p.f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  board.limitsNow:SetPoint("TOPLEFT", 4, p.y)
  board.limitsNow:SetWidth(PAGE_W - 4)
  board.limitsNow:SetJustifyH("LEFT")
  p.y = p.y - 40
  board.armor = p:Entry("Most for armor", "The most it will ever pay for armor, whatever prices do. Default 70s.",
    function(text) Cmd("buy limit " .. text) end)
  board.weapon = p:Entry("Most for weapons", "The same for weapons. Default 2g.", function(text) Cmd("buy limit weapons " .. text) end)
  Named(p:Section("What you sell a day"), "What you sell a day, %s")
  board.market = p.f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  board.market:SetPoint("TOPLEFT", 4, p.y)
  board.market:SetWidth(PAGE_W - 4)
  board.market:SetJustifyH("LEFT")
  p.y = p.y - 160                                    -- the page's height is fixed when built: room for the longest text
  p:Paragraph("From your own sold mails over the last 7 days. "
    .. "Worked out again when you open the board or press a button, at most once a minute.")
  Named(p:Section("Your buy list"), "Your buy list, %s")
  p:Button("Open the buy panel", "At the auction house: the panel. Anywhere else: your list in chat.", function() Cmd("buy") end)
  p:Button("Buy list in chat", "Every item on the list with its limit right now.", function() Cmd("buy list") end)
  p:Button("Reset the buy list", "This bracket's list and limits back to the defaults. Asks for a second click.",
    function() Cmd("buy reset") end, "reset")
  p:Paragraph("Add or remove single items on the Items tab.")
  p:Section("Keys")
  p:Paragraph("Key Bindings, AddOns, Disenchant Dealer: \"Buy the best listing\" and \"Skip the best listing\". "
    .. "A key press counts as a click, so with the auction house open you can tap a key for each purchase.")
  p:Finish()
end

local function ItemsPage(p)
  p:Section("An item")
  local slot = CreateFrame("Button", nil, p.f)
  slot:SetSize(40, 40)
  slot:SetPoint("TOPLEFT", 4, p.y)
  slot.icon = slot:CreateTexture(nil, "ARTWORK")
  slot.icon:SetAllPoints()
  slot:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
  slot:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  slot:SetScript("OnReceiveDrag", ns.Safe(TakeCursorItem))
  slot:SetScript("OnClick", ns.Safe(function(_, mouse)
    if mouse == "RightButton" then item = nil; Refresh() return end
    TakeCursorItem()
  end))
  slot:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    if item then GameTooltip:SetHyperlink("item:" .. item.id) else
      GameTooltip:SetText("Put an item here", 1, 1, 1)
      GameTooltip:AddLine("Pick it up from your bags, then click here. Right-click empties the slot.", 0.8, 0.8, 0.8, true)
    end
    GameTooltip:Show()
  end)
  slot:SetScript("OnLeave", function() GameTooltip:Hide() end)
  board.slot = slot
  board.itemName = p.f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  board.itemName:SetPoint("LEFT", slot, "RIGHT", 10, 0)
  board.itemName:SetWidth(PAGE_W - 60)
  board.itemName:SetJustifyH("LEFT")
  p.y = p.y - 50
  p:Paragraph("Pick an item up from your bags and click the slot. Right-click the slot to empty it.")
  Named(p:Paragraph("Buy list buttons change the 41-45 list (the bracket chosen on the buy panel)."),
    "Buy list buttons change the |cffffffff%s|r list (the bracket chosen on the buy panel).")
  local function withItem(fn) return function() if NeedItem() then fn(item.id) end end end
  p:Button("Add to buy list", "With its own price limit if you type one in the box below.", withItem(function(id)
    local price = (board.itemPrice:GetText() or ""):match("^%s*(.-)%s*$")
    Cmd("buy add " .. id .. (price ~= "" and (" " .. price) or ""))
  end))
  local label = p.f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  label:SetPoint("TOPLEFT", 4, p.y - 4)
  label:SetText("Its own limit (optional)")
  board.itemPrice = CreateFrame("EditBox", nil, p.f, "InputBoxTemplate")
  board.itemPrice:SetSize(70, 20)
  board.itemPrice:SetPoint("TOPLEFT", 186, p.y - 1)
  board.itemPrice:SetAutoFocus(false)
  board.itemPrice:SetMaxLetters(10)
  board.itemPrice:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  board.itemPrice:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  Tip(board.itemPrice, "Like 48s. Leave it empty to use the armor or weapon limit.")
  p.y = p.y - 34
  p:Button("Remove from buy list", "Takes it off your buy list.", withItem(function(id) Cmd("buy remove " .. id) end))
  p:Button("Block", "The bar won't offer it, and the wider scan won't buy it.", withItem(function(id) Cmd("block " .. id) end))
  p:Button("Unblock", "The bar offers it again.", withItem(function(id) Cmd("unblock " .. id) end))
  p:Section("Lists")
  p:Button("Blocked items", "Everything blocked, by you or refused by the game.", function() Cmd("blocked") end)
  p:Button("Unblock all", "Asks for a second click.", function() Cmd("unblock all") end, "unblock all")
  p:Button("What's kept back", "Every item the bar is holding back, and why.", function() Cmd("protect list") end)
  p:Finish()
end

local TABS = { { "main", "Main", MainPage }, { "settings", "Settings", SettingsPage }, { "buy", "Buy panel", BuyPage },
  { "items", "Items", ItemsPage } }

local function ShowTab(key)
  DB().boardTab = key
  if board.gold and board.gold.more then board.gold.more:Hide() end   -- the Main tab's breakdown
  for k, t in pairs(board.tabs) do
    t.page.scroll:SetShown(k == key)
    if k == key then t.button:Disable() else t.button:Enable() end
  end
end

----------------------------------------------------------------------------------------------
-- The window
----------------------------------------------------------------------------------------------
local function Create()
  board = CreateFrame("Frame", "DisenchantTallyBoard", UIParent, "BackdropTemplate")
  board.buttons, board.checks, board.tabs, board.named = {}, {}, {}, {}
  board:SetSize(WIDTH, 620)
  board:SetFrameStrata("DIALOG")
  ns.StyleWindow(board)
  board:SetMovable(true)
  board:SetClampedToScreen(true)
  board:EnableMouse(true)
  board:RegisterForDrag("LeftButton")
  board:SetScript("OnDragStart", board.StartMoving)
  board:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint()
    DB().boardPos = { point, relPoint, x, y }
  end)
  local pos = DB().boardPos
  if pos then board:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4]) else board:SetPoint("CENTER") end

  local title = board:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", 16, -14)
  title:SetText("Disenchant Dealer")
  local close = CreateFrame("Button", nil, board, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", -4, -4)
  close:SetScript("OnClick", function() board:Hide() end)

  board.status = board:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  board.status:SetPoint("TOPLEFT", 16, -38)
  board.status:SetWidth(WIDTH - 32)
  board.status:SetJustifyH("LEFT")

  for i, t in ipairs(TABS) do
    local b = MakeButton(board, t[2], 104, function() ShowTab(t[1]) end)
    b:SetPoint("TOPLEFT", 16 + (i - 1) * 110, -74)
    board.tabs[t[1]] = { button = b }
  end
  ns.Line(board, 14, -104, WIDTH - 28)
  for i, t in ipairs(TABS) do
    local p = NewPage(i)
    board.tabs[t[1]].page = p
    t[3](p)
  end

  -- The lines at the top (the Salvager clock among them) are kept current once a second while the board is
  -- open; a timer that stops when it closes, so nothing runs while it's hidden.
  local ticking
  local SafeTick
  local function Tick()
    if not board:IsShown() then ticking = nil return end
    local text = table.concat(ns.StatusLines and ns.StatusLines() or {}, "\n")
    if shownStatus ~= text then shownStatus = text; board.status:SetText(text) end
    GoldLine()
    C_Timer.After(1, SafeTick)
  end
  SafeTick = ns.Safe(Tick, "board tick")
  board:SetScript("OnShow", ns.Safe(function()
    Refresh()
    if not ticking then ticking = true; C_Timer.After(1, SafeTick) end
  end))
  tinsert(UISpecialFrames, "DisenchantTallyBoard")   -- Escape closes it
  ShowTab(board.tabs[DB().boardTab or ""] and DB().boardTab or "main")
  board:Hide()
end

Refresh = function()
  if not (board and board:IsShown()) then return end
  local status = table.concat(ns.StatusLines and ns.StatusLines() or {}, "\n")
  shownStatus = status
  board.status:SetText(status)
  for _, c in ipairs(board.checks) do c:SetChecked(c.get() and true or false) end
  GoldLine()
  local set, def = ns.BuyBracket()
  if board.levelShown ~= def.lo then               -- another level: a price half typed for the old one goes
    board.levelShown = def.lo
    board.armor:ClearFocus(); board.weapon:ClearFocus()
    local reset = board.buttons["Reset the buy list"]    -- a first click meant for the other level doesn't count
    if reset.armed then reset.armed = nil; reset:SetText(reset.label) end
  end
  for _, b in ipairs(board.levels) do ns.LightLevel(b, ns.ChosenButton()) end             -- (none on "No search")
  for _, n in ipairs(board.named) do n.widget:SetText((n.text:gsub("%%s", def.label))) end
  local mode = Q().tip or "short"
  for m, b in pairs(board.tipModes) do if m == mode then b:Disable() else b:Enable() end end
  local function show(box, text) if not box:HasFocus() then box:SetText(text) end end
  show(board.ilvl, Q().maxIlvl and tostring(Q().maxIlvl) or "")
  show(board.armor, ns.ShortMoney(set.limit or ns.BUY_DEFAULTS.armor))
  show(board.weapon, ns.ShortMoney(set.weaponLimit or ns.BUY_DEFAULTS.weapon))
  if board.limitsNow then
    local armor, weapon = ns.TypicalLimit and ns.TypicalLimit(4), ns.TypicalLimit and ns.TypicalLimit(2)
    local safe, now
    if ns.SafePrice then safe, now = ns.SafePrice(def.essence) end
    board.limitsNow:SetText(armor and safe and string.format("Right now: about |cffffffff%s|r for armor, |cffffffff%s|r for weapons, "
      .. "with %s counted at |cffffffff%s|r (%s now).", ns.ShortMoney(armor), ns.ShortMoney(weapon), def.essName,
      ns.ShortMoney(safe), ns.ShortMoney(now)) or ns.OwedName and ns.OwedName() and "No price for " .. ns.OwedName() .. ": what needs it isn't offered."
      or "No material prices yet.")
  end
  if board.market and ns.MarketText then board.market:SetText(ns.MarketText()) end
  if item then
    board.slot.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(item.id) or 134400)
    board.itemName:SetText(item.link or ns.ItemName(item.id))
  else
    board.slot.icon:SetTexture("Interface\\PaperDoll\\UI-Backpack-EmptySlot")
    board.itemName:SetText("|cff909090No item yet|r")
  end
end

function ns.RefreshBoard() Refresh() end            -- the buy panel's bracket changed

function ns.ToggleBoard(tab)
  if not ns.DB() then return end
  if not board then Create() end
  if tab and board.tabs[tab] then ShowTab(tab); board:Show(); return end
  if board:IsShown() then board:Hide() else board:Show() end
end

-- A small gear button that opens the board, for the bar, the statistics window and the buy panel.
function ns.BoardGear(parent, ...)
  local g = CreateFrame("Button", nil, parent)
  g:SetSize(16, 16)
  g:SetPoint(...)
  g:SetNormalTexture("Interface\\Icons\\INV_Misc_Gear_01")
  g:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
  g:SetScript("OnClick", ns.Safe(function() ns.ToggleBoard() end))
  Tip(g, "All buttons and settings")
  return g
end

ns.commands.board = function() ns.ToggleBoard() end
ns.loaded = ns.loaded or {}
ns.loaded.Board = true
