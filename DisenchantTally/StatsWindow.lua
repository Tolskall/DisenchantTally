-- Part of Disenchant Dealer, free software under the GNU GPL v3 (LICENSE.txt); credits in README.txt.
-- Disenchant Dealer: statistics window
-- Session, Today and All time: how many disenchants, what came out, what it's worth, what you paid for
-- the items and the profit, per disenchant and per hour. "By level" shows what one
-- disenchant gives on average, a row for each level. The bar's arrow opens a small live version under the bar.
-- Values use current prices after the 5% AH cut: estimates, not finished sales.
--
-- The layout (view buttons, a materials table with count, price and value, and a money section with
-- profit or loss) follows Disenchantry's statistics window, and FillRows, which fills the materials table, is
-- adapted from its Statistics.lua (x_Raven_x and Rakuga, MIT; LICENSE-Disenchantry.txt). Changed for this addon in
-- December 2026. The rest of the code and the numbers here are this addon's own. Profit here is against what
-- you actually paid (the price of the auction you won for that item; for older logs TSM's purchase records or
-- the buy panel), not against what the items would have sold for.

local _, ns = ...
local Money = ns.Money
local win
local view = "session"          -- "session", "today", "all" or "groups" (the By level tab)
local drawer                    -- the live statistics under the disenchant bar
local ROW_H = 22
local GAP = 300                 -- breaks longer than 5 minutes don't count as disenchanting time
local QUALITY_NAMES = { [2] = "Uncommon", [3] = "Rare", [4] = "Epic" }

local function SessionStart()
  local db = ns.DB()
  return (db and db.sessionStart) or ns.sessionStart or 0
end

-- Local midnight, for "Today".
local function TodayStart()
  local now = time()
  local d = date("*t", now)
  return now - ((d.hour * 60 + d.min) * 60 + d.sec)
end

local function Signed(c)
  return (c < 0 and "-" or "") .. Money(math.abs(c))
end

local function Duration(secs)
  local m = math.floor(secs / 60 + 0.5)
  if m < 60 then return m .. "m" end
  return string.format("%dh %02dm", math.floor(m / 60), m % 60)
end

local function QualityText(q, n)
  local hex
  pcall(function() hex = select(4, C_Item.GetItemQualityColor(q)) end)
  local name = _G["ITEM_QUALITY" .. q .. "_DESC"] or QUALITY_NAMES[q] or ("quality " .. q)
  return (hex and ("|c" .. hex) or "|cffffffff") .. name .. " " .. n .. "|r"
end

----------------------------------------------------------------------------------------------
-- Counting
----------------------------------------------------------------------------------------------
local function Tally(fromTime)
  local t = { n = 0, missed = 0, mats = {}, q = {}, salv = 0, times = {}, chars = {},
              paid = 0, paidN = 0, paidMats = 0, iv = 0, ivN = 0, ivMats = 0, bestV = 0 }
  local entries = ns.DB().entries
  -- Entries are added in time order, so a session or a day starts near the end: look back from there
  -- rather than through the whole log. An hour's margin keeps it right if the clock was ever moved back.
  local first = #entries + 1
  while first > 1 and (entries[first - 1].t or 0) >= fromTime - 3600 do first = first - 1 end
  for i = first, #entries do
    local e = entries[i]
    if (e.t or 0) >= fromTime then
      local got = ns.Got(e)
      if next(got) == nil then
        t.missed = t.missed + 1
      else
        t.n = t.n + 1
        if e.t then t.times[#t.times + 1] = e.t end
        if e.q then t.q[e.q] = (t.q[e.q] or 0) + 1 end
        if e.salv then t.salv = t.salv + 1 end
        if e.char then t.chars[e.char] = (t.chars[e.char] or 0) + 1 end
        for id, n in pairs(got) do t.mats[id] = (t.mats[id] or 0) + n end
        local v = ns.ValueOf(got)
        if v > t.bestV then t.bestV, t.best = v, got end
        if e.paid then                                -- what you paid: the auction you won, else TSM's records
          t.paid, t.paidN, t.paidMats = t.paid + e.paid, t.paidN + 1, t.paidMats + v
        end
        if e.iv then                                  -- what the item itself was listed for
          t.iv, t.ivN, t.ivMats = t.iv + e.iv, t.ivN + 1, t.ivMats + v
        end
      end
    end
  end
  table.sort(t.times)
  t.secs = 0
  for i = 2, #t.times do
    local d = t.times[i] - t.times[i - 1]
    if d <= GAP then t.secs = t.secs + d end
  end
  t.value, t.missing = ns.ValueOf(t.mats)
  return t
end
ns.Tally = Tally

-- This session's disenchants, counted as Tally counts them (ones where nothing was seen left out): for the board's header.
function ns.SessionCount()
  local entries = ns.DB().entries
  local from = SessionStart()
  local first = #entries + 1
  while first > 1 and (entries[first - 1].t or 0) >= from - 3600 do first = first - 1 end
  local n = 0
  for i = first, #entries do
    local e = entries[i]
    if (e.t or 0) >= from and next(ns.Got(e)) ~= nil then n = n + 1 end
  end
  return n
end

local function PerHour(t, amount)
  if t.secs < 120 then return nil end                -- too little time to say
  return amount * 3600 / t.secs
end

----------------------------------------------------------------------------------------------
-- The "By level" view: a row for each level, with every material's icon and its average from one
-- disenchant, and what that is worth without and with the Salvager. The row is green armor, which is nearly all
-- of the log; weapons and blues give other amounts, so they are in the row's tip instead of mixed in.
----------------------------------------------------------------------------------------------
local LEVEL_H = 40
local MOST_ICONS = 4
local FEW = 10                  -- under this many disenchants the figure is grey: luck still decides it

local function Average(g)
  local m = {}
  for id, total in pairs(g.mats) do m[id] = total / g.n end
  return m
end

-- The levels logged, lowest first: { lo, plain, salv (green armor's totals), all = every group of the level }.
local function Levels()
  local by, list = {}, {}
  for key, g in pairs(ns.Agg()) do
    local lo, kind, q, salv = key:match("^(%d+):(%a):(%d+):(%d)$")
    lo = tonumber(lo)
    if lo then
      local l = by[lo]
      if not l then l = { lo = lo, all = {} }; by[lo] = l; list[#list + 1] = l end
      l.all[#l.all + 1] = { class = kind == "W" and 2 or 4, q = tonumber(q), salv = salv == "1", g = g }
      if kind == "A" and q == "2" then l[salv == "1" and "salv" or "plain"] = g end
    end
  end
  table.sort(list, function(a, b) return a.lo < b.lo end)
  for _, l in ipairs(list) do
    table.sort(l.all, function(a, b)
      if a.q ~= b.q then return a.q < b.q end
      if a.class ~= b.class then return a.class > b.class end
      return (a.salv and 1 or 0) < (b.salv and 1 or 0)
    end)
  end
  return list
end

local function WorthText(g)
  if not g then return "|cff808080none yet|r" end
  local v, missing = ns.ValueOf(Average(g))
  if v <= 0 then return "|cff808080no price|r" end
  local text = (missing and "~" or "") .. Money(v)
  return g.n < FEW and string.format("|cff909090%s (%d)|r", text, g.n) or text
end

local function LevelTip(row)
  GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
  GameTooltip:SetText("Levels " .. row.level.lo .. "-" .. (row.level.lo + 4))
  for _, a in ipairs(row.level.all) do
    local m = Average(a.g)
    local v = ns.ValueOf(m)
    GameTooltip:AddLine(string.format("%s, %s: %d done, %s each", ns.GroupLabel(row.level.lo, a.q, a.class),
      a.salv and "Salvager" or "no Salvager", a.g.n, v > 0 and Money(v) or "no price"), 1, 1, 1)
    GameTooltip:AddLine("   " .. ns.MatsText(m), 0.7, 0.7, 0.7, true)
  end
  GameTooltip:Show()
end

local function LevelRow(i)
  local row = win.levelRows[i]
  if row then return row end
  row = CreateFrame("Button", nil, win.groupChild)
  row:SetSize(460, LEVEL_H)
  row:SetPoint("TOPLEFT", 0, -20 - (i - 1) * LEVEL_H)
  row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
  row.name = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  row.name:SetPoint("TOPLEFT", 4, -6)
  row.done = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  row.done:SetPoint("TOPLEFT", 4, -22)
  row.icons = {}
  for k = 1, MOST_ICONS do
    local x = 78 + (k - 1) * 56
    local icon = row:CreateTexture(nil, "ARTWORK")
    icon:SetSize(20, 20)
    icon:SetPoint("LEFT", x, 0)
    local text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    text:SetPoint("LEFT", x + 23, 0)
    row.icons[k] = { icon = icon, text = text }
  end
  row.plain = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  row.plain:SetPoint("RIGHT", -84, 0)
  row.salv = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  row.salv:SetPoint("RIGHT", -4, 0)
  row:SetScript("OnEnter", ns.Safe(LevelTip))
  row:SetScript("OnLeave", function() GameTooltip:Hide() end)
  win.levelRows[i] = row
  return row
end

local function SetIcon(texture, id)
  texture:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(id) or 134400)
end

local function FillLevels()
  local list = Levels()
  for i, l in ipairs(list) do
    local row = LevelRow(i)
    row.level = l
    row.name:SetText(l.lo .. "-" .. (l.lo + 4))
    local n = 0
    for _, a in ipairs(l.all) do n = n + a.g.n end
    row.done:SetText(n .. " done")
    local mats = {}                                             -- with the Salvager; without, where it was never used
    local from = l.salv or l.plain
    if from then
      for id, avg in pairs(Average(from)) do mats[#mats + 1] = { id = id, avg = avg } end
      table.sort(mats, function(a, b) if a.avg ~= b.avg then return a.avg > b.avg end return a.id < b.id end)
    end
    for k, slot in ipairs(row.icons) do
      local m = mats[k]
      if m then
        SetIcon(slot.icon, m.id)
        local text = string.format(m.avg >= 1 and "%.1f" or "%.2f", m.avg)
        slot.text:SetText(from.n < FEW and "|cff909090" .. text .. "|r" or text)
      end
      slot.icon:SetShown(m ~= nil)
      slot.text:SetShown(m ~= nil)
    end
    row.plain:SetText(WorthText(l.plain))
    row.salv:SetText(WorthText(l.salv))
    row:Show()
  end
  for i = #list + 1, #win.levelRows do win.levelRows[i]:Hide() end
  win.levelNote:SetText(#list == 0 and "Nothing logged yet."
    or "Green armor, at today's prices after the 5% cut. Grey: under 10 disenchants, so mostly luck. Point at a row for weapons, blues and names.")
  -- What the last 7 days' disenchants made, a line for each level (1.1.11; before, a line on the buy panel).
  local lines = ns.WeekTexts and ns.WeekTexts() or {}
  win.levelWeek:SetText(table.concat(lines, "\n"))
  win.levelWeek:SetPoint("TOPLEFT", 4, -28 - #list * LEVEL_H)
  local room = #lines > 0 and win.levelWeek:GetStringHeight() + 10 or 0
  win.levelNote:SetPoint("TOPLEFT", 4, -28 - #list * LEVEL_H - room)
  win.groupChild:SetHeight(70 + #list * LEVEL_H + room)
end

----------------------------------------------------------------------------------------------
-- Filling the window
----------------------------------------------------------------------------------------------
local function SetMoneyLine(i, label, value, r, g, b)
  win.moneyLabels[i]:SetText(label or "")
  win.moneyValues[i]:SetText(value or "")
  win.moneyValues[i]:SetTextColor(r or 1, g or 1, b or 1)
end

-- Adapted from Disenchantry's Statistics.lua (MIT; see the top of the file).
local function FillRows(t)
  local rows = {}
  for id, n in pairs(t.mats) do
    local p = ns.UnitPrice(id)
    rows[#rows + 1] = { id = id, n = n, p = p, v = p and p * n * ns.AH_CUT or 0 }
  end
  table.sort(rows, function(a, b) if a.v ~= b.v then return a.v > b.v end return a.id < b.id end)
  for i, r in ipairs(rows) do
    local row = win.rows[i]
    if not row then
      row = CreateFrame("Button", nil, win.content)
      row:SetHeight(ROW_H)
      row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
      row:SetPoint("RIGHT", win.content, "RIGHT", 0, 0)
      row.icon = row:CreateTexture(nil, "ARTWORK")
      row.icon:SetSize(18, 18)
      row.icon:SetPoint("LEFT", 2, 0)
      row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      row.name:SetPoint("LEFT", 26, 0)
      row.name:SetWidth(200)
      row.name:SetJustifyH("LEFT")
      row.name:SetWordWrap(false)
      row.count = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      row.count:SetPoint("RIGHT", row, "RIGHT", -190, 0)
      row.unit = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      row.unit:SetPoint("RIGHT", row, "RIGHT", -95, 0)
      row.value = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      row.value:SetPoint("RIGHT", row, "RIGHT", -4, 0)
      row:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetHyperlink("item:" .. self.id)
        GameTooltip:Show()
      end)
      row:SetScript("OnLeave", function() GameTooltip:Hide() end)
      win.rows[i] = row
    end
    row.id = r.id
    SetIcon(row.icon, r.id)
    local _, _, q = C_Item.GetItemInfo(r.id)
    local hex
    if q then pcall(function() hex = select(4, C_Item.GetItemQualityColor(q)) end) end
    row.name:SetText((hex and ("|c" .. hex) or "") .. ns.ItemName(r.id) .. (hex and "|r" or ""))
    row.count:SetText(tostring(math.floor(r.n + 0.5)))
    row.unit:SetText(r.p and Money(r.p) or "no price")
    row.value:SetText(r.p and Money(r.v) or "")
    row:Show()
  end
  for i = #rows + 1, #win.rows do win.rows[i]:Hide() end
  win.content:SetHeight(math.max(1, #rows * ROW_H))
  win.empty:SetShown(#rows == 0)
end

local TITLES = { session = "This session", today = "Today", all = "All time" }
local ABOUT = {                                    -- what each tab covers, in one line under the tabs
  session = "Since you started disenchanting. An hour's break starts a new session.",
  today = "Everything since midnight, all of today's sessions together.",
  all = "Everything in your log.",
  groups = "What one disenchant gives you on average, for each level.",
}

local function Update()
  if not (win and win:IsShown()) then return end
  for key, b in pairs(win.viewButtons) do if key == view then b:Disable() else b:Enable() end end
  win.about:SetText(ABOUT[view])
  local groups = view == "groups"
  win.periodFrame:SetShown(not groups)
  win.groupScroll:SetShown(groups)
  if groups then
    FillLevels()
    return
  end

  local from = view == "session" and SessionStart() or view == "today" and TodayStart() or 0
  local t = Tally(from)
  local lines = {}
  local qual = {}
  for q = 2, 4 do if t.q[q] then qual[#qual + 1] = QualityText(q, t.q[q]) end end
  lines[1] = string.format("|cffffd100%s:|r %d disenchants   Salvager %d   %s", TITLES[view], t.n, t.salv, table.concat(qual, "  "))
    .. (t.missed > 0 and string.format("  |cff909090(+%d where nothing was seen)|r", t.missed) or "")
  local rate = PerHour(t, t.n)
  lines[2] = rate and string.format("Disenchanting time %s (breaks over 5 min left out): %d an hour", Duration(t.secs), math.floor(rate + 0.5)) or " "
  if view == "session" then
    lines[2] = lines[2] .. string.format("   |cff909090since %s|r", date("%H:%M", SessionStart()))
  end
  lines[3] = t.best and ("Best single disenchant: " .. ns.MatsText(t.best):gsub("(%d+)%.00 ", "%1 ") .. ", worth " .. Money(t.bestV)) or " "
  local led = view == "session" and ns.Ledger and ns.Ledger()
  if led and led.gold0 and led.gold then                -- the session's before-and-after
    local d = led.gold - led.gold0
    lines[3] = string.format("Gold: %s at the start, %s now: %s%s|r", Money(led.gold0), Money(led.gold),
      d >= 0 and "|cff40ff40+" or "|cffff6060-", Money(math.abs(d)))
  end
  win.summary:SetText(table.concat(lines, "\n"))
  FillRows(t)

  -- Money
  SetMoneyLine(1, "Materials worth (after the 5% AH cut)" .. (t.missing and " *" or ""), Money(t.value))
  if t.paidN > 0 then
    local profit = t.paidMats - t.paid
    local each = profit / t.paidN
    SetMoneyLine(2, string.format("Paid for the items (%d of %d known)", t.paidN, t.n), Money(t.paid))
    local good = profit >= 0
    SetMoneyLine(3, (good and "Profit" or "Loss") .. (t.paidN < t.n and string.format(" on those %d", t.paidN) or ""),
      Signed(profit), good and 0.25 or 1, good and 1 or 0.3, good and 0.25 or 0.3)
    local hourly = PerHour(t, each * t.n)
    SetMoneyLine(4, hourly and "Each, and per hour of disenchanting" or "Each", Signed(each) .. (hourly and ("   " .. Signed(hourly) .. "/h") or ""))
  else
    SetMoneyLine(2, "Paid for the items", "unknown")
    SetMoneyLine(3, "Profit: needs TSM purchase records or the buy panel", "")
    SetMoneyLine(4, "", "")
  end
  if t.ivN > 0 then
    local diff = t.ivMats - t.iv * ns.AH_CUT
    SetMoneyLine(5, string.format("Disenchanting vs selling the %d item%s instead", t.ivN, t.ivN == 1 and "" or "s"), (diff >= 0 and "+" or "") .. Signed(diff),
      diff >= 0 and 0.25 or 1, diff >= 0 and 1 or 0.3, diff >= 0 and 0.25 or 0.3)
  else
    SetMoneyLine(5, "", "")
  end
  win.note:SetText((t.missing and "* Some materials have no price yet; they count as nothing.\n" or "")
    .. "Current Auctionator/TSM prices: the materials aren't sold yet.")
end
-- This session's profit and gold per hour, for the disenchant bar. Worked out again after each
-- disenchant and once a minute (prices move); nil until some purchase price is known.
local profitCache, profitAt
function ns.SessionProfit()
  if profitCache and GetTime() - profitAt < 60 then return profitCache end
  local t = Tally(SessionStart())
  profitAt = GetTime()
  if t.paidN == 0 then profitCache = false return false end
  local profit = t.paidMats - t.paid
  profitCache = { n = t.n, profit = profit, hourly = PerHour(t, profit / t.paidN * t.n) }
  return profitCache
end

----------------------------------------------------------------------------------------------
-- The live statistics under the disenchant bar, opened with the bar's arrow. A plain frame of its own:
-- the bar holds the secure button, so nothing here touches the bar itself, and it opens and closes in combat too.
----------------------------------------------------------------------------------------------
local DRAWER_ROWS = 8

local function UpdateDrawer()
  if not (drawer and drawer:IsVisible()) then return end
  drawer.at = GetTime()
  local t = Tally(SessionStart())
  drawer.title:SetText(string.format("|cffffd100This session:|r %d disenchant%s, %d with the Salvager", t.n, t.n == 1 and "" or "s", t.salv))
  local mats = {}
  for id, n in pairs(t.mats) do mats[#mats + 1] = { id = id, n = n, v = ns.ValueOf({ [id] = n }) } end
  table.sort(mats, function(a, b) if a.v ~= b.v then return a.v > b.v end return a.id < b.id end)
  local shown = math.min(#mats, DRAWER_ROWS)
  for i, row in ipairs(drawer.rows) do
    local m = i <= shown and mats[i] or nil
    if m then
      SetIcon(row.icon, m.id)
      row.name:SetText(string.format("%d  %s", m.n, ns.ItemName(m.id)))
      row.value:SetText(m.v > 0 and Money(m.v) or "no price")
    end
    for _, part in ipairs({ row.icon, row.name, row.value }) do part:SetShown(m ~= nil) end
  end
  local lines = { "Materials worth " .. (t.missing and "~" or "") .. Money(t.value) .. " after the cut" }
  if t.n == 0 then
    lines = { "Disenchant something and it shows up here." }
  elseif t.missing then
    lines[2] = "|cff909090Not every material has a price yet, so no profit is shown.|r"
  elseif t.paidN > 0 then
    local profit = t.paidMats - t.paid
    local hourly = PerHour(t, profit / t.paidN * t.n)
    lines[1] = lines[1] .. string.format(", paid %s%s", Money(t.paid), t.paidN < t.n and string.format(" for %d", t.paidN) or "")
    lines[2] = string.format("%s|r, %s each%s", (profit >= 0 and "|cff40ff40Profit " or "|cffff6060Loss ") .. Money(math.abs(profit)),
      Signed(profit / t.paidN), hourly and (", " .. Signed(hourly) .. " an hour") or "")
  else
    lines[2] = "|cff909090What you paid isn't known.|r"
  end
  drawer.sum:SetText(table.concat(lines, "\n"))
  local h = 26 + shown * 18 + 6 + #lines * 14 + 10
  drawer:SetHeight(h)
  -- under the bar; above it when there is no room below
  local bottom = drawer.bar:GetBottom()
  local up = type(bottom) == "number" and bottom < h
  if drawer.up ~= up then
    drawer.up = up
    drawer:ClearAllPoints()
    if up then drawer:SetPoint("BOTTOMLEFT", drawer.bar, "TOPLEFT", 0, -2)
    else drawer:SetPoint("TOPLEFT", drawer.bar, "BOTTOMLEFT", 0, 2) end
  end
end

function ns.ShowBarStats(bar, show)
  if not drawer then
    if not show then return end
    drawer = CreateFrame("Frame", "DisenchantTallyBarStats", bar, "BackdropTemplate")
    drawer:Hide()
    drawer.bar = bar
    drawer:SetSize(bar:GetWidth(), 60)                -- as wide as the bar
    ns.StyleWindow(drawer)
    drawer.title = drawer:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    drawer.title:SetPoint("TOPLEFT", 10, -9)
    drawer.rows = {}
    for i = 1, DRAWER_ROWS do
      local y = -26 - (i - 1) * 18
      local row = { icon = drawer:CreateTexture(nil, "ARTWORK"),
        name = drawer:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall"),
        value = drawer:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall") }
      row.icon:SetSize(15, 15)
      row.icon:SetPoint("TOPLEFT", 10, y)
      row.name:SetPoint("TOPLEFT", 30, y - 2)
      row.name:SetWidth(180)
      row.name:SetJustifyH("LEFT")
      row.name:SetWordWrap(false)
      row.value:SetPoint("TOPRIGHT", -10, y - 2)
      drawer.rows[i] = row
    end
    drawer.sum = drawer:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    drawer.sum:SetPoint("BOTTOMLEFT", 10, 9)
    drawer.sum:SetWidth(bar:GetWidth() - 18)
    drawer.sum:SetJustifyH("LEFT")
    drawer:SetScript("OnShow", ns.Safe(UpdateDrawer, "bar stats"))
  end
  drawer:SetShown(show)
end
ns.UpdateBarStats = UpdateDrawer
-- From the bar's clock: prices move and arrive late after a login, so every 10 s, together with the bar's own profit.
function ns.TickBarStats()
  if drawer and drawer:IsVisible() and GetTime() - (drawer.at or 0) >= 10 then profitCache = nil; UpdateDrawer() end
end

ns.OnFinish = function()                            -- after each disenchant, and after an undo
  profitCache = nil
  Update()
  UpdateDrawer()
end

----------------------------------------------------------------------------------------------
-- The window
----------------------------------------------------------------------------------------------
local function NewSession()
  local db = ns.DB()
  profitCache = nil
  db.sessionStart = time()
  ns.sessionStart = db.sessionStart
  if ns.NoteLedger then ns.NoteLedger() end         -- the new session's "before", taken now
  view = "session"
  Update()
  UpdateDrawer()
end

local function Create()
  win = CreateFrame("Frame", "DisenchantTallyStats", UIParent, "BackdropTemplate")
  ns.StyleWindow(win)
  win:SetSize(520, 484)
  win:SetFrameStrata("HIGH")                       -- under the board (DIALOG): in one layer the two show through each other
  win:SetFrameLevel(300)                          -- and over the buy panel (HIGH, 150)
  win:SetMovable(true)
  win:SetClampedToScreen(true)
  win:EnableMouse(true)
  win:RegisterForDrag("LeftButton")
  win:SetScript("OnDragStart", win.StartMoving)
  win:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint()
    ns.DB().statsPos = { point, relPoint, x, y }
  end)
  local pos = ns.DB().statsPos
  if pos then win:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4]) else win:SetPoint("CENTER") end
  win.title = win:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  win.title:SetPoint("TOPLEFT", 16, -14)
  win.title:SetText("Statistics")
  local close = CreateFrame("Button", nil, win, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", -4, -4)
  close:SetScript("OnClick", function() win:Hide() end)
  if ns.BoardGear then ns.BoardGear(win, "TOPRIGHT", -42, -12) end  -- the button board

  win.viewButtons = {}
  local x = 12
  for _, v in ipairs({ { "session", "Session" }, { "today", "Today" }, { "all", "All time" }, { "groups", "By level" } }) do
    local b = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
    b:SetSize(88, 22)
    b:SetPoint("TOPLEFT", x, -44)
    b:SetText(v[2])
    b:SetScript("OnClick", ns.Safe(function() view = v[1]; Update() end))
    win.viewButtons[v[1]] = b
    x = x + 90
  end
  local reset = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
  reset:SetSize(130, 22)
  reset:SetPoint("TOPRIGHT", -12, -44)
  reset:SetText("New session")
  reset:SetScript("OnClick", ns.Safe(NewSession))
  win.newButton = reset
  ns.Line(win, 14, -71, 492)
  win.about = win:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  win.about:SetPoint("TOPLEFT", 16, -77)
  reset:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText("Start a new session")
    GameTooltip:Show()
  end)
  reset:SetScript("OnLeave", function() GameTooltip:Hide() end)

  -- Session / Today / All time
  local p = CreateFrame("Frame", nil, win)
  win.periodFrame = p
  p:SetPoint("TOPLEFT", 0, -90)
  p:SetPoint("BOTTOMRIGHT", 0, 0)
  win.summary = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  win.summary:SetPoint("TOPLEFT", 16, -4)
  win.summary:SetPoint("RIGHT", -16, 0)
  win.summary:SetJustifyH("LEFT")
  win.summary:SetSpacing(4)
  local function label(text, xPos, right)
    local f = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f:SetPoint(right and "TOPRIGHT" or "TOPLEFT", xPos, -62)
    f:SetText(text)
    return f
  end
  label("Materials", 16)
  label("Count", -222, true)
  label("Price", -127, true)
  label("Value", -36, true)
  local scroll = CreateFrame("ScrollFrame", "DisenchantTallyStatsScroll", p, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 14, -78)
  scroll:SetPoint("BOTTOMRIGHT", -34, 158)
  win.content = CreateFrame("Frame", nil, scroll)
  win.content:SetSize(460, 1)
  scroll:SetScrollChild(win.content)
  win.rows = {}
  win.empty = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  win.empty:SetPoint("TOPLEFT", 18, -84)
  win.empty:SetText("No disenchants in this period yet.")
  local line = p:CreateTexture(nil, "ARTWORK")
  line:SetColorTexture(ns.LINE_COLOR[1], ns.LINE_COLOR[2], ns.LINE_COLOR[3], ns.LINE_COLOR[4] + 0.15)
  line:SetPoint("BOTTOMLEFT", 16, 150)
  line:SetPoint("BOTTOMRIGHT", -16, 150)
  line:SetHeight(1)
  win.moneyLabels, win.moneyValues = {}, {}
  for i = 1, 5 do
    local y = 150 - i * 18
    local l = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    l:SetPoint("BOTTOMLEFT", 16, y)
    l:SetJustifyH("LEFT")
    local v = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    v:SetPoint("BOTTOMRIGHT", -20, y)
    v:SetJustifyH("RIGHT")
    win.moneyLabels[i], win.moneyValues[i] = l, v
  end
  win.note = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  win.note:SetPoint("BOTTOMLEFT", 16, 12)
  win.note:SetPoint("RIGHT", -16, 0)
  win.note:SetJustifyH("LEFT")

  -- By level
  local gs = CreateFrame("ScrollFrame", "DisenchantTallyStatsGroups", win, "UIPanelScrollFrameTemplate")
  win.groupScroll = gs
  gs:SetPoint("TOPLEFT", 14, -96)
  gs:SetPoint("BOTTOMRIGHT", -34, 12)
  win.groupChild = CreateFrame("Frame", nil, gs)
  win.groupChild:SetSize(460, 10)
  gs:SetScrollChild(win.groupChild)
  win.levelRows = {}
  local function Head(side, across, text)
    local head = win.groupChild:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    head:SetPoint(side, across, -4)
    head:SetText(text)
  end
  Head("TOPLEFT", 4, "Level")
  Head("TOPLEFT", 78, "Average from one disenchant")
  Head("TOPRIGHT", -84, "No Salvager")
  Head("TOPRIGHT", -4, "Salvager")
  win.levelWeek = win.groupChild:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  win.levelWeek:SetWidth(452)
  win.levelWeek:SetJustifyH("LEFT")
  win.levelWeek:SetSpacing(3)
  win.levelNote = win.groupChild:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  win.levelNote:SetWidth(452)
  win.levelNote:SetJustifyH("LEFT")
  gs:Hide()

  win:SetScript("OnShow", ns.Safe(Update))
  tinsert(UISpecialFrames, "DisenchantTallyStats") -- Escape closes it
end

function ns.ToggleStatsWindow()
  if not win then Create(); win:Hide() end
  if win:IsShown() then win:Hide() else win:Show() end
end

----------------------------------------------------------------------------------------------
-- Commands
----------------------------------------------------------------------------------------------
-- /ddealer session: the session in chat.
-- Gold and bag materials, start of the session against now.
local function LedgerChat()
  local led = ns.Ledger and ns.Ledger()
  if not (led and led.gold0 and led.gold) then return end
  local d = led.gold - led.gold0
  ns.say(string.format("Gold: %s at the start, %s now (%s%s).", Money(led.gold0), Money(led.gold),
    d >= 0 and "+" or "-", Money(math.abs(d))))
  local before, after, changed = led.mats0 or {}, led.mats or {}, {}
  local ids = {}
  for id in pairs(before) do ids[id] = true end
  for id in pairs(after) do ids[id] = true end
  for id in pairs(ids) do
    if (before[id] or 0) ~= (after[id] or 0) then changed[#changed + 1] = id end
  end
  table.sort(changed)
  local parts = {}
  for _, id in ipairs(changed) do
    parts[#parts + 1] = string.format("%s %d -> %d", ns.ItemName(id), before[id] or 0, after[id] or 0)
  end
  if #parts > 0 then ns.say("In your bags: " .. table.concat(parts, ", ") .. ".") end
end

local function SessionChat()
  local t = Tally(SessionStart())
  local say = ns.say
  if t.n == 0 then
    say("No disenchants this session yet (since " .. date("%H:%M", SessionStart()) .. ").")
    LedgerChat()
    return
  end
  local rate = PerHour(t, t.n)
  say(string.format("This session (since %s): %d disenchants%s. %s", date("%H:%M", SessionStart()), t.n,
    rate and string.format(" in %s, %d an hour", Duration(t.secs), math.floor(rate + 0.5)) or "", (ns.MatsText(t.mats):gsub("(%d+)%.00 ", "%1 "))))
  say(string.format("Materials worth %s%s after the AH cut.", t.missing and "about " or "", Money(t.value)))
  if t.paidN > 0 then
    local profit = t.paidMats - t.paid
    local hourly = PerHour(t, profit / t.paidN * t.n)
    say(string.format("Paid %s for %d of them: %s %s, %s each%s.", Money(t.paid), t.paidN, profit >= 0 and "profit" or "loss",
      Money(math.abs(profit)), Signed(profit / t.paidN), hourly and (", about " .. Signed(hourly) .. " an hour") or ""))
  end
  LedgerChat()
end

ns.commands.session = function(rest)
  if rest == "new" then NewSession(); ns.say("New session started.") return end
  SessionChat()
end

ns.commands.stats = function(rest)
  if rest == "chat" then ns.PrintStats() else ns.ToggleStatsWindow() end
end
ns.loaded = ns.loaded or {}
ns.loaded.StatsWindow = true
