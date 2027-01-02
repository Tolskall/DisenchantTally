-- Part of Disenchant Dealer, free software under the GNU GPL v3 (LICENSE.txt); credits in README.txt.
-- Disenchant Dealer: the buy panel
-- Opens beside the auction house. It looks up every item on your buy list, shows which are listed under
-- your price limit, and one button buys them, cheapest first. One click, one purchase: the game requires
-- a click for every buyout, so nothing is ever bought on its own.
--
-- The search starts with the level's reagents (1.1.3): their cheapest price now is what the limits count on. One that gets no
-- answer has Auctionator's price, then TSM's. A click on one under the button opens it in the auction house's window.
--
-- Limits (1.1.11): the lower of two sums for what the item disenchants into (with the Salvager), both after the 5% cut: 90% of
-- its worth at today's prices, and all of its worth at the reagents' 3-day average prices. So a one-day spike doesn't raise
-- what you pay past what is usual, and a dip lowers it at once. Never more than 70s for armor or 2g for weapons (/ddealer buy limit).
--
-- The list is searched once (about 15 seconds), then the search stops: nothing more goes to the auction
-- house until you press the panel's button, so it never gets in the way of your selling. The
-- button buys the cheapest listing on the first click. Up to 0.17.0 it was looked up once more first, in
-- case the game only buys what it has just looked up; a test of it bought 10 of 10 without
-- that, 9 of them after other searches had replaced what the game held, so the lookup is gone. Every click
-- is kept in DisenchantTallyDB.buyTries with what the auction house answered, for bug reports.
--
-- Clicking a row of the list opens that item in the auction house's own
-- window, where every auction of it is listed and can be bought the usual way, and puts that item's
-- cheapest listing under its limit on the big button. The button stays on that item until none of it is
-- left under its limit, or you click the row again. When the auction house window shows a buy-list item
-- (after a row click or your own search), the panel takes those auctions as they are, and a purchase made
-- there of an auction the panel had listed is recorded like one of its own.
--
-- One purchase at a time: the button is ready for the next one when the auction house has answered the last (or your
-- gold has dropped by its price) and is free again. While the list is searched, nothing is offered yet.
-- Brackets: five buttons under the title pick the item levels to buy, 26-30 to 46-50. Each has its own
-- list, limits and "any green"; only the chosen one is searched. 41-45 keeps its settings where they always were
-- (DisenchantTallyDB.buy), the others are in DisenchantTallyDB.buy.brackets, so going back to 0.28.0 loses nothing.
-- "No search" stands beside them: the panel stays open and searches nothing until a level is clicked. The button left on
-- last is kept (DisenchantTallyDB.buy.noSearch), so the auction house opens on it.
-- Every search carries its bracket: an answer for another bracket is dropped, never offered.
--
-- Written from Forever's own auction house API (C_AuctionHouse); the idea of a buy-one-per-click
-- button was seen in Blackthornes Tradeskills (All Rights Reserved), whose code was not used.

local ADDON, ns = ...
local say = ns.say
local GetItemInfo, GetItemInfoInstant = C_Item.GetItemInfo, C_Item.GetItemInfoInstant

local ARMOR_CEILING = 7000                      -- 70s: the most for armor, whatever prices do
local WEAPON_CEILING = 20000                    -- 2g: the most for a weapon
local ARMOR_LIMIT, WEAPON_LIMIT = 4500, 12000   -- 45s and 1g 20s, only at 41-45 while there are no prices
local VALUE_SHARE = 0.9                         -- never pay more than 90% of the disenchant value at today's prices
local PRICE_DAYS = 3                            -- days in the average: never pay more than the value at those prices
local MAX_ROWS = 14
local QUERY_TIMEOUT = 5                         -- seconds to wait for the auction house to answer
local ITEM_TIMEOUT = 2                          -- the same for an item's auctions the first time: then it is asked once more
local EMPTY_WAIT = 1                            -- an empty answer to the panel's own search is believed after this long
local IGNORED_SECS = 0.3                        -- a click the game hasn't sent or queued by now was ignored: it does so at once
local LONG_WAIT = 4                             -- a wait this long gets its reason on the button
local TRY_KEEP = 100                            -- buy clicks kept in DisenchantTallyDB.buyTries
local TRY_WATCH = 10                            -- seconds of auction house events noted with each click
local LATE_SECS = 60                            -- a purchase answered this late still counts
local OLD_SECS = 60                             -- a listing found longer ago is looked at again before a click buys
                                                -- (seen: 5 clicks on 4-minute-old listings got no answer at all)
local GOLD_WAIT = 4                            -- a gold drop is written down as a purchase only if no answer
                                                -- comes this soon (answers came 0.2-2.1 s after the gold)
local MAX_BUYS = 1000                           -- purchases kept in DisenchantTallyDB.buys
local REDRAW_SECS = 0.15                        -- the list redraws at most this often (the button at once)
local LIMIT_LOGS = 100                          -- logs in a group before they replace the standard odds in a limit
                                                -- (10 are off by a third by luck alone, 100 by a tenth)
local WEEK = 7 * 86400                          -- the days in the statistics window's lines for each level
-- The wider scan: any green armor or weapon of the bracket's item levels, not only the buy list.
local WIDE_PAGES = 8                            -- result pages to read at most
local WIDE_SEARCHES = 30                        -- items to look at auction by auction, best margins first
local WAND = 19                                 -- weapon subclass (Enum.ItemWeaponSubclass.Wand): never bought

-- The 41-45 starting list: crafted items that disenchant into Lesser Nether Essence and are often cheap, plus two
-- weapons worth sniping. Change it in game: the board's Items tab. { item ID, name, weapon }
local DEFAULTS = {
  { 7919, "Heavy Mithril Gauntlet" }, { 8176, "Nightscape Headband" }, { 10003, "Black Mageweave Gloves" },
  { 7922, "Steel Plate Helm" }, { 10008, "White Bandit Mask" }, { 7918, "Heavy Mithril Shoulder" },
  { 9999, "Black Mageweave Leggings" }, { 7924, "Mithril Plate Bracers" }, { 9998, "Black Mageweave Vest" },
  { 8175, "Nightscape Tunic" }, { 250609, "Mithril Claws", true }, { 250608, "Mithril Warhammer", true },
}

-- The brackets. req = the required levels asked of the auction house for "any green" (from the item data of listed
-- greens). The starting lists are what stayed under 90% of its value in full scans of one realm; no weapons:
-- Forever's 21-30 ones give Greater Magic Essence, worth far less.
-- since = the version of the lists (BRACKETS.v) an item came in with; 2 = six more crafted greens.
local HOME = 41                                 -- the bracket whose settings are DisenchantTallyDB.buy itself
local BRACKETS = {
  { lo = 26, hi = 30, reqMin = 21, reqMax = 25, list = {
    { 7048, "Azure Silk Hood" }, { 4251, "Hillman's Shoulders" }, { 4247, "Hillman's Leather Gloves" },
    { 4318, "Gloves of Meditation" }, { 7046, "Azure Silk Pants" }, { 3482, "Silvered Bronze Boots" },
    { 6393, "Silver-thread Gloves" }, { 6611, "Sage's Sash" },
    { 5766, "Lesser Wizard's Robe", since = 2 }, { 3483, "Silvered Bronze Gauntlets", since = 2 },
    { 4324, "Azure Silk Vest", since = 2 }, { 3485, "Green Iron Gauntlets", since = 2 } } },
  { lo = 31, hi = 35, reqMin = 26, reqMax = 30, list = {
    { 3835, "Green Iron Bracers" }, { 9823, "Durable Gloves" }, { 9832, "Scaled Leather Gloves" },
    { 7050, "Silk Headband", since = 2 } } },
  { lo = 36, hi = 40, reqMin = 31, reqMax = 40, list = {
    { 6040, "Golden Scale Bracers" }, { 6418, "Aurora Sash" }, { 9848, "Conjurer's Gloves" },
    { 7433, "Twilight Gloves" }, { 7438, "Twilight Belt" },
    { 5966, "Guardian Gloves", since = 2 } } },
  { lo = 41, hi = 45, reqMin = 30, reqMax = 45, list = DEFAULTS },
  { lo = 46, hi = 50, reqMin = 41, reqMax = 45, list = {
    { 8197, "Nightscape Boots" }, { 8193, "Nightscape Pants" }, { 10503, "Rose Colored Goggles" } } },
  v = 2,
}
local BY_LO = {}
for _, d in ipairs(BRACKETS) do BY_LO[d.lo] = d; d.label = d.lo .. "-" .. d.hi end

ns.BUY_BRACKETS = BRACKETS                      -- the board's level buttons
function ns.LevelName(lo) return lo == 0 and "No search" or BY_LO[lo].label end

local AHF = Enum.AuctionHouseFilter or {}
local AHS = Enum.AuctionHouseSortOrder or {}
local QUALITIES = { AHF.UncommonQuality or 8, AHF.RareQuality or 9, AHF.EpicQuality or 10 }
local BROWSE_SORTS = { { sortOrder = AHS.Price or 0, reverseSort = false }, { sortOrder = AHS.Name or 1, reverseSort = false } }
local ITEM_SORTS = { { sortOrder = AHS.Buyout or 4, reverseSort = false }, { sortOrder = AHS.Bid or 3, reverseSort = false } }
local ERR = Enum.AuctionHouseError or {}

local ahOpen = false
local panel, buyBtn
local S                -- the settings all brackets share (defined below)
local found = {}       -- [itemID] = { checked, listed, cheapest, failed }
local listings = {}    -- buyable auctions, cheapest first: { auctionID, price, qty, id, key, name, limit, margin }
local jobs = {}        -- queries still to send
local current          -- the query waiting for its answer
-- Browse searches of anyone else (0.29.2; one table: Lua allows a file 200 locals, and this one is close).
local other = {
  at = nil,            -- when the last one went out (another addon, the window); nil once they are answered
  open = 0,            -- how many of them wait for an answer
  WAIT = 2,            -- it gets this long to be answered before the panel's next browse search goes out,
  MOST = 5,            -- but no panel search is held up longer than this
  SETTLE = 1,          -- after an answer that may be someone else's: this long for whatever else is on its way
  TRIES = 3,           -- a search whose answers stay mixed is asked again at most this often
  NOTE = "Another search is running at the same time, so this one takes longer.",
}
local scanTotal = 0
local sweeping         -- the search through the list (nothing is offered until it's done)
local shown            -- the listing the buy button names: a click buys only that one
local flight = {}      -- the purchase sent and not answered yet (one at most)
local lastMoney        -- your gold as last seen, so a drop can be matched to a purchase's price
local retryPending
local note             -- one short line about the last thing that happened
local wideFound        -- the last wider scan: { checked = items looked at, cands = under their value }
local visit = { n = 0, spent = 0, clicks = 0, lost = 0, hits = 0, gaps = 0, gapSecs = 0 }
-- The game keeps ONE auction house message waiting. A new one (a search of the window's or of another addon) throws the
-- waiting one away: DROPPED is about that older one. So the panel remembers what waits.
local queue = {
  msg = nil,           -- what waits: a purchase (an entry of flight), "other" (someone else's message) or nil
  press = nil,         -- the click whose own QUEUED or SENT hasn't been seen yet
  ask = nil,           -- the panel's own search just sent (at askAt), until the game says sent or queued
  search = nil,        -- ... and that search while it is the one waiting: thrown out, it is asked again (1.0.5)
  calling = nil,       -- GetTime() inside PlaceBid: the game fires a click's events before the call returns
  LATE = 0.2,          -- a search's own events count as that search's this long (a click's: IGNORED_SECS)
}
local fresh            -- { key, at }: the item whose auctions the game got last, and when (for the report only)
local recent = {}      -- [auctionID] = purchase sent in the last minute, so a late answer still counts
local goldDue = {}     -- purchases counted from the answer or the notice whose gold drop hasn't shown yet:
                       -- { price, at }. That drop is theirs, not another purchase's of the same price
-- The auction house's answer names the auction, so it decides; a gold drop only guesses which
-- purchase it was (two can share a price while an answer is late, and a click the game said it dropped can still
-- go through).
local goldSeen = {}    -- gold drops no answer has taken yet: { price, at, b = the purchase it looks like, or nil }
local guessed = {}     -- purchases written down from a gold drop alone: { price, at, rec, b }. If the answer
                       -- then names another auction of that price, the line is corrected, not added to.
local counted = {}     -- [auctionID] = { at, rec }: written down already (an auction sent twice is bought once)
local lastTry          -- the last purchase sent, for noting what the auction house did next
local skipped = {}     -- [auctionID] = true: right-clicked away this visit
local pick             -- item ID, or "wide", whose cheapest listing the button offers (a row was clicked)
local lately = {}      -- [auctionID] = listing a newer search replaced, in case its purchase answer comes after
local unanswered = {}  -- [item key as text] = the search (id, key, name, wide, price ...) that got no answer, twice:
                       -- its row says so. One entry a version of an item; gone once anything answers for it
local nextBr           -- the bracket (0: "No search") clicked while a purchase was on its way: chosen once it lands
local held             -- a clicked row's item key: the window shows it once the purchase on its way lands
local Kick, Bought     -- defined further down
local ShowInAuctionHouse
-- A short record of each scan for bug reports (DisenchantTallyDB.buyScans, the last 50):
-- how many queries were sent and answered, timeouts and failures, what was found, how long it took,
-- and what the buy button did. It shows whether the panel works on the live auction house.
local MAX_SCANS = 50
local scan
local function Count(field, n, into)            -- into: the scan a purchase was clicked in (it may land after a switch)
  local s = into or scan
  if s then s[field] = (s[field] or 0) + (n or 1) end
end

-- Blizzard's auction lists throw a Lua error when a line loses its data while the mouse is on it: their
-- tooltip code reads the line's data without checking (Blizzard_AuctionHouseUtil.lua:53). The
-- panel's searches and its "show this item" refill those lists, so while the mouse is over one they wait,
-- and go once it leaves.
-- That wait is what made searches slow (30 s with the mouse on the list, 17 s without). So
-- while the panel searches, an invisible sheet lies over the list: the game tells the line that the mouse left, and
-- the search needn't wait. Only once the sheet has the mouse (sheet.on, set by the game itself) does the list count
-- as free; if that never comes, the panel waits as before. A click on the sheet takes it away for that search.
local AH_LISTS = { "ItemBuyFrame", "BrowseResultsFrame" }
-- The window's list of a reagent's auctions starts over at any reagent's answer, also with the mouse on it: so those searches wait too.
function other.MouseOnMats()
  local ah = _G["AuctionHouseFrame"]
  local list = ah and ah.IsShown and ah:IsShown() and ah.CommoditiesBuyFrame and ah.CommoditiesBuyFrame.ItemList
  return list and list.IsVisible and list:IsVisible() and list.IsMouseOver and list:IsMouseOver() or false
end
local function MouseOnAHList()
  local ah = _G["AuctionHouseFrame"]
  if not (ah and ah.IsShown and ah:IsShown()) then return false end
  for _, k in ipairs(AH_LISTS) do
    local list = ah[k] and ah[k].ItemList
    local sheet = list and other.sheets[list]
    if list and list.IsVisible and list:IsVisible() and list.IsMouseOver and list:IsMouseOver()
        and not (sheet and sheet.on and sheet:IsShown() and other.aside ~= scan) then return true end
  end
  return false
end
other.sheets = {}                                 -- [auction list] = its sheet
-- One for each list, and part of it: the sheet comes and goes with the list's page, and after a page switch the game
-- sees the mouse enter a new sheet (one sheet moved about might never be told).
function other.NewSheet(list)
  local f = CreateFrame("Frame", nil, list)
  other.sheets[list] = f
  f:Hide()
  f:SetAllPoints(list)
  f:SetFrameStrata("HIGH")                        -- over the rows' favourite stars, which are in this strata,
  f:SetFrameLevel(100)                            -- and under the buy panel (level 150)
  f:EnableMouse(true)                             -- the wheel still scrolls the list below
  local function off(self)
    self.on = nil
    if GameTooltip:IsOwned(self) then GameTooltip:Hide() end
  end
  f:SetScript("OnEnter", ns.Safe(function(self)
    self.on = true
    GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
    GameTooltip:SetText("Click to use this list")
    GameTooltip:Show()
  end, "buy sheet"))
  f:SetScript("OnLeave", off)
  f:SetScript("OnHide", off)
  f:SetScript("OnMouseDown", ns.Safe(function()
    other.aside = scan
    other.Uncover()
    if S().pauseShop then other.Pause() end       -- you want the list: that is shopping too
  end, "buy sheet"))
  return f
end
-- Clicked: no new search goes out under the mouse, and the sheets go once the one on its way has been answered.
function other.Uncover()
  if current and not (other.paused and current.hold) then C_Timer.After(0.1, ns.Safe(other.Uncover, "buy sheet")) else other.CoverSoon() end
end
-- Lays the sheets over the auction lists while the panel searches, or takes them off. Not over the window's own
-- buy question.
function other.Cover()
  local ah = _G["AuctionHouseFrame"]
  local early = other.Early() ~= nil
  if not early then
    other.earlyAt = nil
  elseif not other.earlyAt then
    other.earlyAt = GetTime()
    other.CoverSoon()
  end
  local on = sweeping and not other.paused and other.aside ~= scan and not (early and GetTime() - other.earlyAt > 0.25) and ah and ah.IsShown and ah:IsShown()
    and not (ah.BuyDialog and ah.BuyDialog.IsShown and ah.BuyDialog:IsShown())
  if on then
    for _, k in ipairs(AH_LISTS) do
      local list = ah[k] and ah[k].ItemList
      if list and list.GetFrameLevel then
        local f = other.sheets[list] or other.NewSheet(list)
        if not f:IsShown() then f:Show() end
      end
    end
  else
    for _, f in pairs(other.sheets) do if f:IsShown() then f:Hide() end end
  end
end
-- The search is through: the last answer reaches the window's list a moment after the panel, so the sheet goes then.
function other.CoverSoon() C_Timer.After(0.3, ns.Safe(other.Cover, "buy sheet")) end

-- Key bindings (Key Bindings > AddOns > Disenchant Dealer): a key press counts as a click, so a key can buy.
_G["BINDING_NAME_CLICK DisenchantTallyBuyButton:LeftButton"] = "Buy the best listing (buy panel)"
_G["BINDING_NAME_CLICK DisenchantTallyBuyButton:RightButton"] = "Skip the best listing (buy panel)"

-- Which auction house you're at: the zone and the spot in it ("Tanaris", "Gadgetzan"). The neutral
-- houses (Booty Bay, Gadgetzan, Everlook) are a separate market from your faction's.
local function Where()
  local zone = GetRealZoneText and GetRealZoneText() or ""
  local sub = GetSubZoneText and GetSubZoneText() or ""
  return zone ~= "" and zone or nil, sub ~= "" and sub or nil
end

local function Fill(set, list)                  -- a bracket's starting list
  set.items = {}
  for _, d in ipairs(list) do set.items[d[1]] = { name = d[2], weapon = d[3] or nil } end
end
-- The settings all brackets share (auto, the panel's place), and 41-45's own.
S = function()
  local db = ns.DB()
  db.buy = db.buy or {}
  local s = db.buy
  if not s.items then Fill(s, DEFAULTS) end
  if s.auto == nil then s.auto = true end
  if not s.wideOff then                           -- the other greens are off unless you tick them
    s.wideOff, s.wide = true, false               -- on the board (once; your choice after that stands)
  end
  s.testNoLookup, s.testLeft = nil, nil           -- the lookup test is over
  return s
end
-- The chosen bracket, and its settings: { items, limit, weaponLimit, wide }.
local function Def() return BY_LO[S().bracket] or BY_LO[HOME] end
local function Br()
  local s, def = S(), Def()
  if def.lo == HOME then return s, def end
  s.brackets = s.brackets or {}
  local set = s.brackets[def.lo] or {}
  s.brackets[def.lo] = set
  if not set.items then Fill(set, def.list) end
  if (set.v or 1) < BRACKETS.v then               -- a list saved before: what is new comes in once, so an item you
    for _, d in ipairs(def.list) do               -- remove stays off; one you added yourself keeps your limit
      if (d.since or 1) > (set.v or 1) and not set.items[d[1]] then set.items[d[1]] = { name = d[2], weapon = d[3] or nil } end
    end
    set.v = BRACKETS.v
  end
  return set, def
end

-- Short money text for the panel: "1g 20s", "45s", "38s 20c".
local function Short(c)
  c = math.floor((c or 0) + 0.5)
  local g, s, cp = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
  if g > 0 then return s > 0 and string.format("%dg %ds", g, s) or (g .. "g") end
  if cp == 0 then return s .. "s" end
  return s > 0 and string.format("%ds %dc", s, cp) or (cp .. "c")
end

local function NameOf(id)
  local item = Br().items[id]
  local name = C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
  if name and item then item.name = name end
  return name or (item and item.name) or ("item " .. id)
end

----------------------------------------------------------------------------------------------
-- Price limits
----------------------------------------------------------------------------------------------
-- A reagent's two prices: now, and the average over the last three days. nil without a price.
-- The lowest price seen each day is kept (DisenchantTallyDB.priceDays); until there are three days, a
-- missing day counts at TSM's market value (its 14-day average) if TSM has one, else at today's price.
local function Today() return math.floor(time() / 86400) end
local marketCache = {}  -- [id] = { v, at }: TSM is asked at most once a minute per item
local function TSMMarket(id)
  local hit = marketCache[id]
  if hit and GetTime() - hit.at < 60 then return hit.v end
  local v
  if TSM_API and TSM_API.GetCustomPriceValue then
    local ok, r = pcall(TSM_API.GetCustomPriceValue, "DBMarket", "i:" .. id)
    v = ok and type(r) == "number" and r > 0 and r or nil
  end
  marketCache[id] = { v = v, at = GetTime() }
  return v
end
local function TwoPrices(id)
  local now = ns.UnitPrice(id)
  if not now then return nil end
  local db = ns.DB()
  db.priceDays = db.priceDays or {}
  local rec = db.priceDays[id] or {}
  db.priceDays[id] = rec
  local today = Today()
  -- The day's low is the price addons' (one odd listing seen by a search would hold the limits down for days).
  local low = ns.AddonPrice(id) or now
  if not rec[today] or low < rec[today] then rec[today] = low end
  for d in pairs(rec) do if d < today - 30 then rec[d] = nil end end
  local fill, sum = TSMMarket(id) or now, 0
  for d = today - PRICE_DAYS + 1, today do sum = sum + (rec[d] or fill) end
  return now, math.floor(sum / PRICE_DAYS)
end

-- The most to pay for average materials, after the AH cut: { now = 90% of their worth at today's prices, avg = their worth at the
-- 3-day averages, most = the lower of the two, and for other.Steps what they come from }; nil if any has no price. The one rule: every limit comes from here.
local function MostFor(mats)
  local now, avg, prices = 0, 0, {}
  for id, amount in pairs(mats or {}) do
    local p, mean = TwoPrices(id)
    if not p then return nil end
    now, avg, prices[id] = now + p * amount, avg + mean * amount, p
  end
  if now <= 0 then return nil end
  local v = { now = math.floor(now * ns.AH_CUT * VALUE_SHARE), avg = math.floor(avg * ns.AH_CUT), worth = now, mats = mats, prices = prices }
  v.most = math.min(v.now, v.avg)
  return v
end

-- The most to pay for one disenchant of this item, with the Salvager (MostFor's table); nil if unknown. Every item of the same
-- group (item level range, quality, armor or weapon) shares one set of odds, so this is the group's value:
-- an item's own results are luck on top of that. Up to 0.16.0 an item's own results moved its limit, and
-- 52 unlucky headbands had them looking 22% worse; tested on 882 disenchants, they weren't.
-- A redraw works out the same group's value for many items of the buy list at once, so each value is
-- kept for the rest of that frame (GetTime() doesn't move within one) and while the averages stand.
-- false = "worked out: unknown".
local groupMemo, memoAt, memoGen = {}, nil, nil
other.owed = {}                                   -- [reagent] = true: asked, and the auction house never answered (1.1.8)
function other.Owes(mats)
  if next(other.owed) then for id in pairs(mats) do if other.owed[id] then return true end end end
  return false
end
local function GroupValue(ilvl, q, class, plainToo)
  local now, gen = GetTime(), ns.AggGen and ns.AggGen()
  if memoAt ~= now or memoGen ~= gen then wipe(groupMemo); memoAt, memoGen = now, gen end
  local key = ilvl * 64 + q * 8 + class + (plainToo and 0.5 or 0)
  local v = groupMemo[key]
  if v == nil then
    local group, n, src = ns.Expected(ilvl, q, class, true, LIMIT_LOGS)
    if not group and plainToo then group, n, src = ns.Expected(ilvl, q, class, false, LIMIT_LOGS) end
    v = group and (other.Owes(group) and "owed" or MostFor(group)) or false
    if type(v) == "table" then v.n, v.src = n, src end
    groupMemo[key] = v
  end
  if v == "owed" then return nil, true end
  return v or nil
end

local function DEValue(id, ilvl, q, class)
  if not (ilvl and q and class) then
    local _, _, q2, ilvl2, _, _, _, _, _, _, _, class2 = GetItemInfo(id)
    ilvl, q, class = ilvl or ilvl2, q or q2, class or class2
  end
  if not (q and ilvl and class) then return nil end
  return GroupValue(ilvl, q, class, true)
end

local function Ceiling(weapon)
  local s = Br()
  if weapon then return s.weaponLimit or WEAPON_CEILING end
  return s.limit or ARMOR_CEILING
end

-- The most you'll pay for one, and why: "value" (what it disenchants for: MostFor), "most" (the armor or
-- weapon ceiling), "yours" (your own limit for this item) or "no prices". Third: MostFor's table, if there is one.
local function Limit(id)
  local item = Br().items[id]
  if not item then return nil end
  local weapon = item.weapon
  local _, _, _, _, _, classID = GetItemInfoInstant(id)
  if classID then weapon = classID == 2 end
  local v, owed = DEValue(id)
  if not v and not owed and not GetItemInfo(id) then  -- not loaded yet (just after a bracket click): the list
    local group, none = GroupValue(Def().lo + 2, 2, classID or (weapon and 2 or 4), true)  -- holds this bracket's items only
    owed = none
    if Def().lo ~= HOME then v = group end
  end
  if owed then return 0, "no prices" end          -- a reagent's price is missing: buy nothing that needs it
  local lim, why
  if v then lim, why = v.most, "value"
  elseif Def().lo ~= HOME then return 0, "no prices"  -- 45s is far over what a 26-30 green is worth: buy nothing
  else lim, why = weapon and WEAPON_LIMIT or ARMOR_LIMIT, "no prices" end
  local top = item.limit or Ceiling(weapon)
  if lim > top then lim, why = top, item.limit and "yours" or "most" end
  return lim, why, v
end

-- The limit for an item found by the wider scan: by what it disenchants for, never above the armor
-- or weapon ceiling. nil when its value can't be worked out (then it isn't bought).
local function WideLimit(id, ilvl, class)
  local v = DEValue(id, ilvl, 2, class)
  if not v then return nil end
  return math.min(Ceiling(class == 2), v.most)
end

-- Today's limit for a typical green of the level, for the sum over the list: the limit, why and MostFor's table, as in Limit.
-- nil, true while a reagent's price is owed.
local function TypicalLimit(class)
  local v, owed = GroupValue(Def().lo + 2, 2, class, false)
  if not v then return nil, owed end
  local top = Ceiling(class == 2)
  return math.min(top, v.most), v.most > top and "most" or "value", v
end

local function LimitOf(l)
  if l.wide then return WideLimit(l.id, l.ilvl, l.class) end
  return Limit(l.id)
end

-- Average of what you paid with the buy button for this item (last 20 purchases), or nil.
local function BuyAverage(id)
  local db = ns.DB()
  local buys = db and db.buys
  if not (id and buys) then return nil end
  local n, sum = 0, 0
  for i = #buys, 1, -1 do
    local b = buys[i]
    if b.id == id then n = n + 1; sum = sum + b.p; if n >= 20 then break end end
  end
  if n > 0 then return sum / n end
end
ns.BuyAverage = BuyAverage

----------------------------------------------------------------------------------------------
-- Searching: one query at a time, each waiting for its answer (the server throttles searches)
----------------------------------------------------------------------------------------------
local Update, UpdateButton  -- defined with the panel

local function SameKey(a, b)
  return a ~= nil and b ~= nil and a.itemID == b.itemID and (a.itemLevel or 0) == (b.itemLevel or 0)
    and (a.itemSuffix or 0) == (b.itemSuffix or 0)
end

local function KeyId(k) return string.format("%d:%d:%d", k.itemID, k.itemLevel or 0, k.itemSuffix or 0) end
-- The cheapest unanswered search of an item (id), or of the other greens ("wide"): the search, and how many.
local function Unanswered(what)
  local low, n = nil, 0
  for _, u in pairs(unanswered) do
    if (what == "wide" and u.wide) or (not u.wide and u.id == what) then
      n = n + 1
      if not low or (u.price or 0) < (low.price or 0) then low = u end
    end
  end
  return low, n
end

local function Ready()
  local api = C_AuctionHouse
  return not api.IsThrottledMessageSystemReady or api.IsThrottledMessageSystemReady()
end

-- After each purchase the game sends a refresh of its own, and is "ready" only when that is through too: about 1.6 s after the
-- purchase went out. But that refresh first waits its turn, and the game keeps only one message waiting: a click made then takes its
-- place and goes out about 0.9 s after the purchase before it (577 of 585 such purchases in recorded sessions bought). So (1.1.5) the
-- button is back when
--   1. the purchase is confirmed and the game's refresh is what waits. Confirmed: its answer is in, AND "purchased" is or (1.1.6) your
--      gold went down by exactly its price. The gold is often first: in 100 recorded purchases it had left before the next message
--      could go 99 times, "purchased" had come 71 times; and all 749 such drops in recorded sessions were purchases. Or
--   2. that moment was missed: the refresh's own answer is in (1.1.4), if within SOON of the purchase. Some addons ask for your own
--      auctions 1 s after each one, and that would throw the waiting click out.
-- While anything is on its way, or someone else's message waits, it stays grey: most clicks made then were thrown out.
-- other.after: { b = the purchase, answered, done, paid = when; waits = the refresh waits since; out = it is on its way; back = its answer }
other.SOON, other.KEEP = 0.45, 0.6                -- KEEP: "ready" comes by then (0.5 s at most); if not, the button waits for it after all
other.SAME, other.ROOM = 0.05, 0.9                -- the refresh is queued in the same moment as the answer or "purchased"; it waits 0.6 s at most
function other.After(what, b)                     -- "queued", "sent", "paid" (b: a click of yours), "answer", "done" (b: the auction bought)
  local a, now = other.after, GetTime()
  if what == "sent" and b then other.after, other.boughtAt = { b = b }, now return end
  if not a then return end
  if what == "queued" then
    if not b and ((a.answered and now - a.answered <= other.SAME) or (a.done and now - a.done <= other.SAME)) then
      a.waits, a.back = now, nil
      C_Timer.After(other.ROOM + 0.02, ns.Safe(function() if other.after == a and a.waits then Update() end end))
    else
      other.after = nil                           -- your next click, or someone else's message
    end
  elseif what == "sent" then
    if a.waits then a.waits, a.back, a.out = nil, nil, true else other.after = nil end
  elseif what == "answer" then
    if not a.answered then
      a.answered = now
    elseif a.out then
      a.out, a.back = nil, now
      C_Timer.After(other.KEEP + 0.02, ns.Safe(function() if other.after == a then Update() end end))
    end
  elseif what == "paid" then
    if b == a.b then a.paid = now end
  elseif b == a.b.auctionID then
    a.done = now
  elseif not (b and recent[b] and recent[b].paid) then                 -- (the one before, paid already: "purchased" can come this late)
    other.after = nil                             -- bought in the auction house's own window: the button waits for "ready"
  end
end
function other.Keeps()                            -- the game would keep a click now and send it next
  local a, now = other.after, GetTime()
  if not (a and a.answered and (a.done or a.paid)) or a.out or #flight > 0 then return false end
  if a.waits then return queue.msg == "other" and now - a.waits < other.ROOM end
  return a.back and (other.holding and other.Holds() or not a.done or a.back - a.done < other.SOON) and now - a.back < other.KEEP and not queue.msg or false
end
-- Your gold without what purchases already written down still cost: it can leave up to 2.1 s after them. Not counted longer than
-- OWED, so a drop that was missed can't hold the button for long.
other.OWED = 3
function other.Gold()
  local owed = 0
  for _, g in ipairs(goldDue) do if GetTime() - g.at < other.OWED then owed = owed + g.price end end
  return GetMoney() - owed, owed
end

-- Some addons ask for your own auctions right after each purchase, or 1 s later. The game keeps one message waiting, so that throws
-- out a click that waits, or costs a turn of its own (0.5 to 0.9 s). Since 1.1.6 that one question waits while you buy from the panel:
-- the last one asked goes out once, HOLD seconds after your last purchase or when the auction house closes. Never held: with the
-- window's own Auctions page open, or when you aren't buying: a mouse click anywhere but on the panel ends it (TradeSkillMaster can't
-- post or cancel while its question waits). It doesn't throw out a message that waits. Nothing is replaced until an addon really asks in between purchases.
other.HOLD = 2
function other.Holds()
  local page = _G["AuctionHouseFrame"]
  page = page and page.AuctionsFrame
  return ahOpen and other.boughtAt and (#flight > 0 or GetTime() - other.boughtAt < other.HOLD)
    and not (page and page.IsVisible and page:IsVisible()) or false
end
function other.LetGo(now)
  local h = other.heldAsk
  if not h then return end
  if not other.Holds() then h.due = h.due or GetTime() + 5 end      -- (5 s: it goes out even if "waiting" was never cleared)
  if not now and (other.Holds() or queue.msg and GetTime() < h.due) then
    C_Timer.After(0.25, ns.Safe(function() other.LetGo() end))
    return
  end
  other.heldAsk = nil
  pcall(h.ask, unpack(h, 1, h.n))
end
function other.Elsewhere()                        -- a mouse click: not on the panel, so you may be done buying
  if not other.boughtAt or panel and panel:IsShown() and panel:IsMouseOver() then return end
  other.boughtAt = nil
  if other.heldAsk and #flight == 0 and not queue.msg then other.LetGo() end      -- (else its timer lets it go)
end
function other.HoldAsks()                         -- once, the first time it is needed
  local ask = C_AuctionHouse.QueryOwnedAuctions
  other.holding = true
  ---@diagnostic disable-next-line: duplicate-set-field
  C_AuctionHouse.QueryOwnedAuctions = function(...)  -- luacheck: ignore 122 (replaced on purpose)
    if not other.Holds() then
      other.heldAsk = nil                         -- this one does for the one that waited
      return ask(...)
    end
    local waiting = other.heldAsk
    other.heldAsk = { ask = ask, n = select("#", ...), ... }
    if lastTry then lastTry.try.held = (lastTry.try.held or 0) + 1 end
    if not waiting then C_Timer.After(0.25, ns.Safe(function() other.LetGo() end)) end
  end
end
if hooksecurefunc and C_AuctionHouse and C_AuctionHouse.QueryOwnedAuctions then
  hooksecurefunc(C_AuctionHouse, "QueryOwnedAuctions", ns.Safe(function()
    if not other.holding and other.Holds() then other.HoldAsks() end
  end, "buy hold"))
end

-- How long ago the game last got this listing's auctions (nil if something else was searched since).
-- Kept with each click so the report can tell if a failure ever follows an old search.
local function SearchAge(l)
  if not (fresh and SameKey(fresh.key, l.key)) then return nil end
  return math.floor((GetTime() - fresh.at) * 10 + 0.5) / 10
end
local function SetFresh(key)
  fresh = { key = key, at = GetTime() }
end

local Pump, FinishWide, ArmTimeout, TakeWide, MoreOrFinishWide
-- A search sent for another bracket: its answer frees the way for the next search, and nothing of it is kept.
local function Stale(job) return job.dead or job.br ~= Def().lo end   -- dead: also after switching there and back
-- Where a search's time goes, kept with its record (1.1.7). scan.q: every question as "letter, seconds since the start + seconds to its
-- answer" (m a reagent, k the list in one question, n one item by name, w any green, p its next page, i one item's auctions).
-- scan.waits: seconds the next question waited, by reason: game (not ready yet), mouse (on the auction list), others (another
-- search), buy (a purchase or its question), rest (the button could buy, so the search kept out of the way), load (details not loaded, 1.1.8).
-- A capital letter: asked although the game hadn't loaded its details. "!": never sent.
other.LETTER = { mat = "m", keys = "k", browse = "n", wide = "w", more = "p", item = "i" }
function other.Asked(job, kind)
  if not (scan and job.scan == scan) then return end
  job.askedAt = GetTime()
  local letter = other.LETTER[kind]
  if (kind == "mat" or kind == "item") and not other.Loaded(job.key) then letter = letter:upper() end
  if #(scan.q or "") < 900 then scan.q = (scan.q and scan.q .. " " or "") .. letter .. string.format("%.2f", GetTime() - scan.at) end
end
function other.Heard(job)
  if not (job.askedAt and scan and job.scan == scan) then return end
  if #scan.q < 900 then scan.q = scan.q .. string.format("+%.2f", GetTime() - job.askedAt) end
  job.askedAt = nil
end
function other.Waits(why)                         -- the search waits for this from now on; nil: it goes on
  local b, now = other.wait, GetTime()
  if b and scan and b.scan == scan then
    scan.waits = scan.waits or {}
    scan.waits[b.why] = math.floor(((scan.waits[b.why] or 0) + now - b.at) * 100 + 0.5) / 100
  end
  other.wait = why and { why = why, at = now, scan = scan } or nil
end
local function Done(job)
  if current ~= job then return end
  other.Heard(job)
  current = nil
  Pump()
end

-- The game holds one set of browse results for everybody, and its answer doesn't say whose search it was.
-- Another addon's answer (or, after a purchase, the last results sent once more) could pass for the panel's own: an
-- empty one showed a listed item as "none listed", any other ended "any green" early. So the panel notes when anyone
-- else searches. An answer that may not be its own is mixed: nothing of it is offered, and the panel asks again.
function other.Browsing() return current and (current.kind == "browse" or current.kind == "wide" or current.kind == "keys") and current or nil end
function other.Sent()                             -- hooked to the game's searches: the panel's own come by here too, and
  if not other.at or GetTime() - other.at >= other.WAIT then other.open = 0 end  -- SendOurs puts it all back
  other.at, other.open = GetTime(), other.open + 1
  wipe(other.ask.held)                            -- a list search: the game lets go of the auctions it held
  if other.sending ~= GetTime() then other.theirsAt = GetTime() end
  local job = other.Browsing()
  if job then job.mixed, job.theirs = true, true end
end
-- "Pause search while I shop" (1.1.3, off at the start): a search in the auction house that you made yourself stops the panel's.
-- Yours = it goes out within HAND seconds of your click or Enter in the auction house window, in any addon's tab there (one that has to
-- wait its turn goes out a moment later), or of a row or reagent clicked on the panel. The panel's own searches, and what the window or
-- another addon searches by itself, don't count.
other.HAND = 1
function other.OnList()                           -- the mouse is on the auction house window (its tabs too), and not on the panel over it
  local ah = _G["AuctionHouseFrame"]
  return ah and ah.IsShown and ah:IsShown() and ah.IsMouseOver and ah:IsMouseOver(0, -34, 0, 0)
    and not (panel and panel:IsShown() and panel:IsMouseOver()) or false
end
function other.Enter()                            -- Enter, but not the one that opens or sends a chat line
  local down = IsKeyDown and (IsKeyDown("ENTER") or IsKeyDown("NUMPADENTER")) or false
  local box = GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus()
  local name = box and box.GetName and box:GetName()
  if type(name) == "string" and name:find("^ChatFrame%d+EditBox$") then other.chat = GetTime() end
  if not (other.chat and GetTime() - other.chat < 0.3) then return down end
  if down then other.chat = GetTime() end         -- (still held down after the line went out)
  return false
end
function other.Shopped()                          -- hooked to every way to search
  if not (ahOpen and sweeping) or other.paused or other.sending == GetTime() or not S().pauseShop then return end
  if other.Enter() or (other.hand and GetTime() - other.hand < other.HAND) then
    if other.Early() then other.restTill = GetTime() + other.SHOP else other.Pause() end   -- the button can buy: it stays so
  end
end
other.keys = CreateFrame("Frame")                 -- looks for Enter while a search that may be paused runs, and only then
other.keys:Hide()
other.keys:SetScript("OnUpdate", ns.Safe(function(self)
  if not sweeping or other.paused or not S().pauseShop then self:Hide() return end
  if other.Enter() then other.hand = GetTime() end
end, "buy pause"))
function other.Pause()
  if not sweeping or other.paused then return end
  other.paused = GetTime()
  Count("pauses")
  if current and current.mixed then current.tries = (current.tries or 0) - 1 end   -- your search uses up none of its tries
  if note == other.NOTE then note = nil end
  other.Uncover()
  Update()
end
function other.Unpause()
  if not other.paused then return end
  if scan then scan.at = scan.at + GetTime() - other.paused end                    -- (how long the search took: without your shopping)
  other.paused, other.hand, other.aside = nil, nil, nil
  other.keys:SetShown(S().pauseShop == true)
end
function other.GoOn()                             -- the big button while paused
  other.Unpause()
  Pump()
  Update()
end
for _, name in ipairs({ "SendBrowseQuery", "SearchForFavorites", "SearchForItemKeys", "SendSearchQuery" }) do
  if hooksecurefunc and C_AuctionHouse and C_AuctionHouse[name] then
    if name ~= "SendSearchQuery" then hooksecurefunc(C_AuctionHouse, name, ns.Safe(other.Sent, "buy")) end
    hooksecurefunc(C_AuctionHouse, name, ns.Safe(other.Shopped, "buy pause"))
  end
end
function other.Answered()                         -- a set of browse results came, or the game said a search failed
  local job = other.Browsing()
  if job and not job.settling then return end     -- perhaps the panel's own: theirs may still be coming
  other.open = math.max(other.open - 1, 0)
  if other.open == 0 then other.at = nil end
end
function other.SendOurs(job, query)
  local before, open = other.at, other.open
  queue.ask, queue.askAt, other.sending = job, GetTime(), GetTime()
  if job.kind == "keys" then C_AuctionHouse.SearchForItemKeys(job.keys, BROWSE_SORTS) else C_AuctionHouse.SendBrowseQuery(query) end
  other.sending = nil
  other.at, other.open = before, open
  -- Someone's answer may still be on its way. Not after WAIT: the game loses a message now and then, and a search that
  -- is never answered must not spoil the panel's next ones (answers came within 0.9 s in recorded sessions).
  job.mixed = before ~= nil and GetTime() - before < other.WAIT or nil
  job.theirs = job.mixed
end
-- True while someone else's search waits for its answer: the panel's browse search goes after it.
function other.First(job)
  if job.kind == "item" or job.kind == "mat" then return false end
  -- a list item was just asked for twice: its second answer comes first, or "any green" would take it for its own
  if job.kind == "wide" and other.twiceAt and GetTime() - other.twiceAt < 2 * other.SETTLE then return true end
  if not other.at or GetTime() - other.at >= other.WAIT then return false end
  job.waitAt = job.waitAt or GetTime()
  return GetTime() - job.waitAt < other.Patience(other.MOST)
end
-- Once items had to be given up on, the other search isn't stopping: one more go for the next, none after that.
function other.Patience(most)
  local n = scan and scan.gaveUp or 0
  return n == 0 and most or n == 1 and 1 or 0
end
-- Asks a mixed search again; after other.TRIES it makes do with what it has, and says that isn't everything.
function other.AskAgain(job)
  if current ~= job then return end
  if Stale(job) or job.scan ~= scan then Done(job) return end   -- another bracket, or "Look again" since: not needed
  if (job.tries or 0) < other.Patience(other.TRIES) then
    if job.theirs and not note and not other.paused then note = other.NOTE end       -- why it takes longer; gone when the search is through
    job.tries = (job.tries or 0) + 1
    job.mixed, job.settling, job.started, job.waitAt, job.hold = nil, nil, nil, nil, nil
    if job.kind == "wide" then job.pages, job.last, job.past, job.unsorted = 0, nil, nil, nil end         -- what it found so far stays
    table.insert(jobs, 1, job)
    Count("askedAgain")
    Done(job)
    return
  end
  Count("gaveUp")
  if job.kind == "wide" then
    job.partial, job.crowded = true, true
    FinishWide(job)
  elseif job.maybe then
    other.Take(job, job.maybe)                    -- the item was among the answers: better than nothing
  else
    found[job.id] = { failed = true }             -- "no answer", never "none listed"
    note = "Another search kept getting in the way. Press Look again once it's done."
    Done(job)
  end
  if Update then Update() end
end
-- A mixed answer came: wait a moment for the others, then ask again (once, however many answers come).
function other.Settle(job)
  if job.settling then return end
  job.settling = true
  job.tok = job.tok + 1                           -- its time limit is off
  local tok = job.tok
  C_Timer.After(other.SETTLE, ns.Safe(function()
    if current == job and job.tok == tok then other.AskAgain(job) end
  end))
end

-- An addon that kept its own copy of the game's search function isn't seen by the hook. So an answer that looks wrong is
-- asked for once more, whoever searched: an empty one (all 320 in recorded sessions held the item), or for "any green" one with
-- something that is neither armor nor a weapon. The second time it is believed.
function other.Odd(job, results)
  if job.doubted then return false end
  local odd = #results == 0 and not job.started
  if job.kind == "wide" then
    for _, r in ipairs(results) do
      local classID = r.itemKey and r.itemKey.itemID and select(6, GetItemInfoInstant(r.itemKey.itemID))
      if classID and classID ~= 2 and classID ~= 4 then odd = true break end
    end
  end
  if not odd then return false end
  job.doubted = true
  Count("doubted")
  if job.kind == "wide" then other.Settle(job) return true end
  other.twiceAt = GetTime()
  table.insert(jobs, 1, job)
  Done(job)
  return true
end

-- Give up on a query the auction house doesn't answer (each new page of results restarts the wait).
ArmTimeout = function(job)
  job.tok = (job.tok or 0) + 1
  local tok = job.tok
  -- 14 of the 17 item searches without an answer in recorded sessions were never sent by the game at all, and
  -- the 173 answers all came within a second. So the first try waits 2 s, then the item is asked for once more.
  C_Timer.After((job.kind == "mat" or job.kind == "keys" or (job.kind == "item" and not job.again)) and ITEM_TIMEOUT or QUERY_TIMEOUT, ns.Safe(function()
    if current ~= job or job.tok ~= tok then return end
    Count("timeouts")
    if Stale(job) or ((job.kind == "keys" or job.kind == "mat") and job.scan ~= scan) then Done(job) return end
    if job.kind == "keys" then                    -- asked once more, then each item by its name
      if job.again then other.ByName(job, {}, job.mixed and 0 or other.MISSES) return end
      job.again, other.twiceAt = true, GetTime() + ITEM_TIMEOUT
      table.insert(jobs, 1, job)
      Count("retries")
      Done(job)
      return
    end
    if job.mixed then other.AskAgain(job) return end    -- someone else's search took its place
    if job.kind == "item" then
      if not job.again then
        job.again = true
        table.insert(jobs, 1, job)
        Count("retries")
      elseif not job.refetch or job.look then     -- (one fetched again only in case: what was found stays)
        unanswered[KeyId(job.key)] = job          -- its row says so (not "none left")
        if job.look then                          -- a click on an old find asked: nobody can say if it's still there,
          local kept, left = {}, nil              -- so it doesn't hold the button; the next one is offered
          for _, l in ipairs(listings) do
            if SameKey(l.key, job.key) and not l.inflight then
              lately[l.auctionID] = l
            else
              kept[#kept + 1] = l
              if (pick == "wide" and l.wide) or (not l.wide and l.id == pick) then left = true end
            end
          end
          wipe(listings)
          for i, l in ipairs(kept) do listings[i] = l end
          note = "No answer for " .. tostring(job.name) .. ". Look again, or find it in the auction window."
          if not left then pick = nil end         -- a clicked row stays picked while it has others under its limit
        end
      end
    end
    if job.kind == "mat" then
      if not job.again then
        job.again = true
        table.insert(jobs, 1, job)
        Count("retries")
      else
        other.NoAnswer(job)
      end
    elseif job.kind == "browse" then
      local f = found[job.id] or {}
      found[job.id] = f
      f.failed = true
    elseif job.kind == "wide" then
      if job.scan ~= scan then Done(job) return end   -- "Look again" since: the new search reads them all
      if not job.again then                       -- a page that got lost (the first one too) is asked for once more
        job.again = true
        Count("pageRetries")
        if job.started then
          job.pages, job.hold = job.pages - 1, true
        else
          current = nil
          table.insert(jobs, 1, job)
        end
        other.Retry()
        return
      end
      job.partial = true
      FinishWide(job)
      return
    end
    Done(job)
    if Update then Update() end
  end))
end

function other.Retry()                            -- the search tries again shortly
  if retryPending then return end
  retryPending = true
  C_Timer.After(0.2, ns.Safe(function() retryPending = nil; Pump() end))
end
-- The auction house window's own purchase question ("Buyout auction for ...?"). After Accept it waits for the answer without
-- a time limit, and the game gives none for an auction it no longer holds: it lets go of an item's auctions when a list
-- search goes out (the panel's or anyone's), so buying in that window during a search could leave its arrows turning for
-- good. So while it asks, the panel sends nothing of its own; an item the game let go of is loaded again before Accept can be
-- pressed; and a question that never gets its answer is closed.
other.ask = {
  NAMES = { "BUYOUT_AUCTION", "BID_AUCTION" },    -- the game's names for the two questions
  TICK = 0.2,          -- looked at this often while one is open
  RELOAD = 2.5,        -- an item asked for again gets this long to come,
  TRIES = 2,           -- and is asked for at most this often in a row
  ANSWER = 9,          -- after Accept: closed this long without an answer (answers came within 2.1 s of the click)
  held = {},           -- [item key as text] = true: items whose auctions the game holds
  mine = {},           -- [auctionID] = true: bought this visit
  q = nil,             -- the question open now: { which, data, id, key, accepted, tries, sentAt }
}
do
  local ask = other.ask
  -- The question on the screen, if there is one, and which.
  function ask.Dialog()
    if not StaticPopup_FindVisible then return nil end
    for _, which in ipairs(ask.NAMES) do
      local ok, d = pcall(StaticPopup_FindVisible, which)
      if ok and d then return d, which end
    end
  end
  function ask.Reset() wipe(ask.held); wipe(ask.mine); ask.q = nil end
  function ask.Close(q, text)
    pcall(StaticPopup_Hide, q.which)
    note = text
    say(text)
    ask.Over()
  end
  function ask.Over()                             -- answered, cancelled or closed: the search goes on
    ask.q = nil
    other.Retry()
    if Update then Update() end
  end
  local function Name(q)
    local n = q.key and C_Item.GetItemNameByID and C_Item.GetItemNameByID(q.key.itemID)
    return ns.Usable(n) and type(n) == "string" and n or "that auction"
  end
  -- The whole list of the item is there, and this auction isn't in it.
  local function Gone(q)
    if not (C_AuctionHouse.HasFullItemSearchResults and C_AuctionHouse.HasFullItemSearchResults(q.key)) then return false end
    for i = 1, C_AuctionHouse.GetNumItemSearchResults(q.key) or 0 do
      local r = C_AuctionHouse.GetItemSearchResultInfo(q.key, i)
      if not r or r.auctionID == q.id then return false end
    end
    return true
  end
  local function Load(q, d)
    d:GetButton1():Disable()                      -- a purchase sent now would get no answer
    q.off = true
    if q.sentAt and GetTime() - q.sentAt < ask.RELOAD then return end
    if (q.tries or 0) >= ask.TRIES then
      ask.Close(q, "Can't find " .. Name(q) .. " any more, so its question was closed.")
      return
    end
    -- not under the mouse (see MouseOnAHList); on its way to Accept it leaves the list. Nor while the panel's own purchase
    -- is on its way: a search then can make the server fail it.
    if #flight > 0 or not Ready() or (MouseOnAHList() and not d:IsMouseOver()) then return end
    q.sentAt, q.tries = GetTime(), (q.tries or 0) + 1
    Count("askLoads")
    other.sending = GetTime()
    C_AuctionHouse.SendSearchQuery(q.key, ITEM_SORTS, true)
    other.sending = nil
  end
  function ask.Look()
    local q = ask.q
    if not q then return end
    local d, which = ask.Dialog()
    if not ahOpen or not d or which ~= q.which or d.data ~= q.data then ask.Over() return end
    if q.accepted then
      if GetTime() - q.accepted >= ask.ANSWER then
        Count("askClosed")
        ask.Close(q, "No answer for " .. Name(q) .. ", question closed. Check your gold before buying again.")
      end
    elseif ask.mine[q.id] then
      ask.Close(q, "You just bought that " .. (q.key and Name(q) or "auction") .. ", so its question was closed.")
    elseif q.key then
      if not ask.held[KeyId(q.key)] or (C_AuctionHouse.GetNumItemSearchResults(q.key) or 0) == 0 then Load(q, d) return end
      q.tries, q.sentAt = nil, nil
      if q.fresh then
        q.fresh = nil
        if Gone(q) then
          ask.Close(q, Name(q) .. " is gone at that price, so its question was closed.")
          return
        end
      end
      if q.off then q.off = nil; d:GetButton1():Enable() end
    end
  end
  local function Tick(q)
    if ask.q ~= q then return end
    ask.Look()
    if ask.q == q then C_Timer.After(ask.TICK, ns.Safe(function() Tick(q) end, "buy question")) end
  end
  function ask.Opened(name)
    if not ahOpen or (name ~= ask.NAMES[1] and name ~= ask.NAMES[2]) then return end
    local d, which = ask.Dialog()
    local data = d and d.data
    if type(data) ~= "table" or not ns.Usable(data.auctionID) or type(data.auctionID) ~= "number" then return end
    local ah = _G["AuctionHouseFrame"]
    local page = ah and ah.ItemBuyFrame
    local key = page and page.IsShown and page:IsShown() and page.itemKey or nil    -- asked from an item's page: that item
    if not (ns.Usable(key) and type(key) == "table" and key.itemID) then key = nil end
    local q = { which = which, data = data, id = data.auctionID, key = key, fresh = true }
    ask.q = q
    Tick(q)
    if Update then Update() end
  end
  function ask.Placed(auctionID)                  -- a purchase went out: Accept, unless it was the panel's own button
    local q = ask.q
    if q and not queue.calling and ns.Usable(auctionID) and auctionID == q.id then q.accepted = q.accepted or GetTime() end
  end
  function ask.Results(key)                       -- an item's auctions came, or (an empty answer) the game let go of them
    local id, has = KeyId(key), (C_AuctionHouse.GetNumItemSearchResults(key) or 0) > 0
    ask.held[id] = has or nil
    local q = ask.q
    if has and q and q.key and KeyId(q.key) == id then q.fresh = true; ask.Look() end
  end
  if hooksecurefunc and StaticPopup_Show then hooksecurefunc("StaticPopup_Show", ns.Safe(ask.Opened, "buy question")) end
  if hooksecurefunc and C_AuctionHouse and C_AuctionHouse.PlaceBid then
    hooksecurefunc(C_AuctionHouse, "PlaceBid", ns.Safe(ask.Placed, "buy question"))
  end
end
-- A purchase the search came right behind is only half answered: its gold went but the answer is still to come, or the answer
-- came just now and the last browse results come once more behind it (they would pass for the next search's).
function other.Landing()
  if not sweeping then return false end
  if other.echo and GetTime() - other.echo < 0.25 then return true end
  for _, g in ipairs(goldSeen) do
    if g.b and not g.b.done and GetTime() - g.at < GOLD_WAIT then return true end
  end
  return false
end
-- "Any green" stopped between two pages for a purchase: on with the next page.
function other.Resume(job)
  if Stale(job) then Done(job) return end
  if job.settling then return end                 -- its own timer asks it again
  if job.mixed then other.Settle(job) return end
  if other.Landing() or not Ready() or other.ask.Dialog() then other.Retry() return end
  job.hold = nil
  MoreOrFinishWide(job)
end

-- A list search makes the game let go of the auctions it held, and it ignores a purchase of one it has let go of: no answer of any
-- kind (17 of 18 such clicks in recorded sessions; of over 3,300 on held ones, none). So before the search ends, the items on
-- offer that it let go of, or that were found long ago (the search was paused), are fetched once more.
function other.Refetch()
  if not sweeping or other.refetched == scan then return false end
  other.refetched = scan
  local seen = {}
  for _, l in ipairs(listings) do
    local k = KeyId(l.key)
    if not seen[k] and not (other.ask.held[k] and GetTime() - (l.got or 0) < OLD_SECS) then
      seen[k] = true
      jobs[#jobs + 1] = { kind = "item", id = l.id, key = l.key, name = l.name, wide = l.wide, ilvl = l.ilvl, class = l.class,
                          limit = l.limit, br = l.br, price = l.price / l.qty, refetch = true }
      scanTotal = scanTotal + 1
      Count("refetched")
    end
  end
  return #jobs > 0
end

-- The level's reagents, looked up like anyone would in the window: the cheapest one there now is the price. They go first in the
-- search, so the limits stand before the items are compared with them.
other.matAt = {}                                 -- [reagent] = when a price of it was last seen
other.matIn = {}                                 -- [reagent] = the zone it was seen in (each neutral auction house has its own prices)
other.MAT_SECS = 300                             -- seen this short ago, it isn't asked for again (1.1.7: three questions less)
function other.MatFresh(id)
  local at = other.matAt[id]
  return at and GetTime() - at < other.MAT_SECS and other.matIn[id] == Where() and select(2, ns.UnitPrice(id)) == "auction house"
end
function other.MatPrice(id, price)                -- nil: no answer, or none for sale: Auctionator's price, then TSM's
  if other.owed[id] and price then
    if scan and other.heldIn == scan and other.listOut == scan and not S().noSearch then     -- this search already left something out for it
      if sweeping then other.rescan = scan end
      other.owedNote = "The price of " .. tostring(ns.ItemName(id)) .. " came late. Look again to search what needs it."
      note = other.owedNote
    elseif note and note == other.owedNote then
      note = nil
    end
  end
  other.owed[id] = nil
  ns.SetLivePrice(id, price)
  if price then other.matAt[id], other.matIn[id] = GetTime(), Where() end
  memoAt = nil                                    -- the group values kept for this frame used the old price
  Count(price and "matsLive" or "matsFailed")
end
-- No answer at all: a price of this visit that still stands is used, never an old saved one. What needs the reagent waits for "Look again".
function other.NoAnswer(job)
  other.MatPrice(job.id, nil)
  if (other.matAt[job.id] or -1) >= (other.visitAt or 0) and other.matIn[job.id] == Where() and select(2, ns.UnitPrice(job.id)) == "auction house" then return end
  other.owed[job.id], other.heldIn = true, scan
  memoAt = nil
  other.owedNote = "No price for " .. tostring(job.name) .. ", so what needs it isn't offered. Look again to ask once more."
  note = other.owedNote
end
-- The search is through and a reagent is still owed: it is asked for once more. Did its price come, the level is searched again, for what was
-- held back. Only as the last part of a search: never once it has ended, while you shop, or with something to buy (then the note says it).
function other.AskOwed()
  if not (scan and ahOpen and sweeping) or other.paused or #listings > 0 or scan.br ~= Def().lo or S().noSearch then return end
  if other.rescan == scan then
    other.rescan = nil
    other.StartScan(true)
    return true
  end
  if scan.askedOwed or not next(other.owed) then return end
  local mats = other.Materials()
  for i = 1, math.min(#mats, other.MATS) do
    if other.owed[mats[i]] then
      jobs[#jobs + 1] = { kind = "mat", id = mats[i], key = C_AuctionHouse.MakeItemKey(mats[i]), name = ns.ItemName(mats[i]), br = scan.br }
      scan.askedOwed = true
    end
  end
end
function other.OwedName()                         -- the chosen level's first reagent without an answer, for the line over the list
  for _, id in ipairs(next(other.owed) and other.Materials() or {}) do if other.owed[id] then return ns.ItemName(id) end end
end
function other.OnMat(id)                          -- a reagent's auctions came: the panel's own search, or the window shows them
  local job = current and current.kind == "mat" and current.id == id and current or nil
  if not (job or (panel and panel.mat and panel.mat[id])) then return end
  local low
  for i = 1, math.min(C_AuctionHouse.GetNumCommoditySearchResults(id) or 0, 50) do
    local r = C_AuctionHouse.GetCommoditySearchResultInfo(id, i)
    if r and r.unitPrice and r.unitPrice > 0 and (not low or r.unitPrice < low) then low = r.unitPrice end
  end
  if low then
    other.MatPrice(id, low)
  elseif job and other.owed[id] then              -- none for sale after all: settled now, if the list is still to be asked
    if other.listOut ~= scan then other.MatPrice(id, nil) end
  elseif job then                                 -- empty: the game often answers twice, so it is believed after a moment
    local at = GetTime()
    C_Timer.After(EMPTY_WAIT, ns.Safe(function()
      if (other.matAt[id] or -1) >= at then return end
      other.MatPrice(id, nil)
      Update()
    end, "buy reagent"))
  end
  if job then Done(job) end
  Update()
end

-- Now and then the game doesn't send a question about an item or reagent, and doesn't say so (1.1.8). Likely, not proven: it hasn't loaded the
-- auction house details (GetItemKeyInfo) yet. Saved searches: 9 of 17 first ones of a level after a login lost questions, 1 of 18 later ones.
-- Recordings: all 262 answered item questions were "sent" in the same moment; 8 never were, 7 of them for a version not yet answered in that
-- login, 1 for a known one. So every level's reagents are loaded when the auction house opens (GetItemKeyInfo loads what it lacks; no auction
-- message), a question waits for its details (LOAD seconds at most, while another reagent goes first), and whatever the cause, one that isn't
-- "sent" is asked again at once. A reagent without any answer gives no limit: nothing that needs its price is offered (see other.NoAnswer).
other.LOAD, other.UNSENT, other.UNSENTS = 1.5, 0.3, 3
function other.Loaded(key) return C_AuctionHouse.GetItemKeyInfo(key) ~= nil end
function other.LoadMats()
  if not other.matIds then
    local ids = {}
    for _, def in ipairs(BRACKETS) do
      for ilvl = def.lo, def.hi do
        for _, class in ipairs({ 2, 4 }) do
          for id in pairs(ns.Expected(ilvl, 2, class, false, math.huge) or {}) do ids[id] = true end
        end
      end
    end
    other.matIds = ids
  end
  for id in pairs(other.matIds) do other.Loaded(C_AuctionHouse.MakeItemKey(id)) end
end
-- True while the next question waits for its details. A reagent that has them goes before one that doesn't.
function other.Loading(job)
  if job.kind ~= "mat" and job.kind ~= "item" then return false end
  local now = GetTime()
  for i, j in ipairs(jobs) do
    if j.kind ~= job.kind or (i > 1 and j.kind == "item") then break end
    if other.Loaded(j.key) or (j.loadAt and now - j.loadAt >= other.LOAD) then
      if i > 1 then table.insert(jobs, 1, table.remove(jobs, i)) end
      return false
    end
    if not j.loadAt then
      j.loadAt = now
      Count("notLoaded")
    end
  end
  return true
end
-- Asked, and not "sent" or "queued" within UNSENT seconds: the game dropped it. Again, after the other reagents; UNSENTS times at most.
-- (Only once "sent" was ever seen: a client without that event goes by the time limits alone.)
function other.Watch(job)
  local tok = job.tok
  C_Timer.After(other.UNSENT, ns.Safe(function()
    if current ~= job or job.tok ~= tok or job.went or not other.sawSent then return end
    job.unsent = (job.unsent or 0) + 1
    Count("unsent")
    if scan and job.scan == scan and job.askedAt and #scan.q < 900 then scan.q = scan.q .. "!" end
    job.askedAt = nil
    if job.scan ~= scan then Done(job) return end  -- "Look again" since: the new search has its own
    if job.unsent < other.UNSENTS and not Stale(job) then
      local at = 1
      if job.kind == "mat" then while jobs[at] and jobs[at].kind == "mat" do at = at + 1 end end
      table.insert(jobs, at, job)
    elseif job.kind == "mat" then
      if not Stale(job) then other.NoAnswer(job) end
    elseif not Stale(job) then
      return                                      -- an item: its time limit decides, as before
    end
    Done(job)
    if Update then Update() end
  end, "buy unsent"))
end

-- Sends the next query of the search. Nothing goes out while a purchase waits for its answer, and once
-- the list has been searched nothing goes out at all until "Look again": while you sell, the panel is quiet.
Pump = function()
  if not ahOpen or #flight > 0 then return end
  if current then
    if current.hold and not other.paused then other.Resume(current) end
    return
  end
  local job = jobs[1]
  if not job and other.Refetch() then job = jobs[1] end
  if not job then
    if other.AskOwed() then return end            -- (a new search began, and pumps by itself)
    job = jobs[1]
  end
  if job and other.paused then return end         -- you are shopping: one click on the button carries on
  other.Unpause()                                 -- (nothing was left to search)
  if not job then
    if scanTotal > 0 or sweeping then             -- the search is through (an empty list too)
      scanTotal, sweeping = 0, nil
      other.CoverSoon()
      other.Waits(nil)
      if note == other.NOTE then note = nil end
      if scan and not scan.secs then scan.secs = math.floor((GetTime() - scan.at) * 10 + 0.5) / 10 end
    end
    if Update then Update() end
    return
  end
  if sweeping and other.aside ~= scan then other.Cover() end
  if other.Rest(job) then
    other.Waits("rest")
    other.Retry()
    return
  end
  local onList = MouseOnAHList() or (job.kind == "mat" and other.MouseOnMats())
  if onList or not Ready() or other.Landing() or other.ask.Dialog() or other.First(job) then  -- (or when the server says it's ready)
    if onList and not retryPending then Count("mouseWaits") end
    other.Waits(onList and "mouse" or not Ready() and "game" or (other.Landing() or other.ask.Dialog()) and "buy" or "others")
    other.Retry()
    return
  end
  other.loading = other.Loading(job) or nil
  if other.loading then
    other.Waits("load")
    other.Retry()
    return
  end
  job = jobs[1]
  other.Waits(nil)
  other.restAt = nil
  table.remove(jobs, 1)
  Count("sent")
  current = job
  job.scan = job.scan or scan
  if job.kind ~= "mat" then other.listOut = job.scan end
  other.Asked(job, job.kind)
  ns.Tape("Q", job.kind, job.id)                  -- for the test bench's recorder; nothing in play
  ArmTimeout(job)                                 -- first, so a query that errors can't leave the scan hanging
  if job.kind == "keys" then
    other.SendOurs(job)
  elseif job.kind == "browse" then
    other.SendOurs(job, { searchString = job.name, sorts = BROWSE_SORTS, filters = QUALITIES, itemClassFilters = {} })
  elseif job.kind == "wide" then
    other.SendOurs(job, { searchString = "", sorts = BROWSE_SORTS, minLevel = Def().reqMin, maxLevel = Def().reqMax,
      filters = { QUALITIES[1] }, itemClassFilters = { { classID = 4 }, { classID = 2 } } })
  else                                            -- an item's auctions, or a reagent's
    queue.ask, queue.askAt, other.sending, job.went = job, GetTime(), GetTime(), nil
    C_AuctionHouse.SendSearchQuery(job.key, ITEM_SORTS, true)
    other.sending = nil
    other.Watch(job)
  end
  if Update then Update() end
end

-- The list in one question (1.1.7). The game takes up to 100 exact versions of items at once (SearchForItemKeys), but only exact ones: the
-- item, its level and its suffix. An item without random suffixes has one version: these levels are what every recorded answer
-- showed (thousands; no list item without a suffix ever had a second one). Others are learned from their search by name (S().levels:
-- the level, or false: more than one version, so always by name). What the one question doesn't bring is asked for by name, as before 1.1.7.
other.LEVELS = {
  [3482] = 26, [3483] = 27, [3485] = 30, [4247] = 29, [4251] = 26, [4318] = 26, [4324] = 30, [5766] = 27, [6393] = 28, [7046] = 28, [7048] = 29,
  [3835] = 33, [7050] = 32, [5966] = 38, [6040] = 37, [6418] = 37,
  [7918] = 41, [7919] = 41, [7922] = 43, [7924] = 43, [8175] = 41, [8176] = 41, [9998] = 41, [9999] = 41, [10003] = 43, [10008] = 43,
  [250608] = 43, [250609] = 45, [8193] = 46, [8197] = 47, [10503] = 46,
}
other.MAX_KEYS = 100
function other.Level(id)
  local known = S().levels and S().levels[id]
  if known ~= nil then return known or nil end
  return other.LEVELS[id]
end
function other.Learn(id, mine)                    -- mine: the versions its search by name showed
  if #mine == 0 or (S().levels and S().levels[id] == false) then return end      -- (two versions seen once: by name for good)
  local k = mine[1].itemKey
  if (k.itemLevel or 0) == 0 then return end
  S().levels = S().levels or {}
  S().levels[id] = #mine == 1 and (k.itemSuffix or 0) == 0 and k.itemLevel or false
end
-- A version nobody lists can come back as a row all the same, with price 0 and none listed (recorded four times): never a listing.
function other.Listed(r) return (r.minPrice or 0) > 0 and (r.totalQuantity or 0) > 0 end
-- The one question's answer. Someone else's is waited out (it holds other items); one that names only list items is right whoever asked.
function other.OnKeys(job)
  if other.echo == GetTime() then return end      -- a purchase's repeat of older results
  local got = {}
  for _, r in ipairs(C_AuctionHouse.GetBrowseResults() or {}) do
    local id = r.itemKey and r.itemKey.itemID
    if id then
      if not job.want[id] then return end
      if other.Listed(r) then
        got[id] = got[id] or {}
        table.insert(got[id], r)
      else
        job.none = job.none or {}
        job.none[id] = true
      end
    end
  end
  if job.mixed and not next(got) then return end      -- someone else's, perhaps: its time limit decides
  other.ByName(job, got)
end
-- got = what it brought: [item] = its versions. The rest by name. Never a thing brought (this client may not answer it), MISSES times, or no answer at
-- all: not asked again until the next login or /reload.
other.MISSES, other.missed = 2, 0
function other.ByName(job, got, misses)
  if Stale(job) or job.scan ~= scan then Done(job) return end
  if next(got) then
    other.keysWork = true
  elseif not other.keysWork then
    other.missed = other.missed + (misses or 1)
    other.noKeys = other.missed >= other.MISSES or nil
  end
  local at = 1
  while jobs[at] and jobs[at].look do at = at + 1 end
  for _, id in ipairs(job.ids) do
    if got[id] then
      other.Found(id, NameOf(id), got[id], job.br)
    else
      table.insert(jobs, at, { kind = "browse", id = id, name = NameOf(id), br = job.br,
                               doubted = job.none and job.none[id] })      -- (an empty answer twice is believed: this was the first)
      at, scanTotal = at + 1, scanTotal + 1
      Count("byName")
    end
  end
  Done(job)
end
-- One item's auctions to look up: after every list search (those make the game let go of auctions it held), the cheapest first. So the
-- first answer has the cheapest auction of all, and the button can offer it while the rest is still to come (other.Early).
function other.Coming(id)                         -- is one of this item's lookups still to come?
  if current and current.kind == "item" and current.id == id then return true end
  for _, j in ipairs(jobs) do if j.kind == "item" and j.id == id then return true end end
  return false
end
function other.AddItem(job)
  other.Loaded(job.key)                           -- (its details are loaded by the time it is asked for)
  local at = #jobs + 1
  while at > 1 and jobs[at - 1].kind == "item" and not jobs[at - 1].look and (jobs[at - 1].price or 0) > job.price do at = at - 1 end
  table.insert(jobs, at, job)
  scanTotal = scanTotal + 1
end

local function StartScan(more)                    -- more: the same search goes on for what was held back (other.AskOwed)
  if not ahOpen then return end
  if S().noSearch then
    for i = #listings, 1, -1 do                   -- a new limit or list: offers it no longer allows go
      local l = listings[i]
      local lim = LimitOf(l)
      if not l.inflight and (not lim or l.price / l.qty > lim or not (l.wide or Br().items[l.id])) then table.remove(listings, i) end
    end
    note = "No search is on. Click a level to search it."
    if Update then Update() end
    return
  end
  wipe(jobs); wipe(listings); wipe(found); wipe(unanswered)
  if not more then wipe(skipped) end
  other.paused, other.hand, other.restAt, other.restTill = nil, nil, nil, nil
  other.Waits(nil)
  if not more or note == other.owedNote then note = nil end      -- a query still in flight finishes first, then these follow
  local set, def = Br()
  local ids = {}
  for id in pairs(set.items) do ids[#ids + 1] = id end
  table.sort(ids)
  local mats, kept = other.Materials(), 0
  for i = 1, math.min(#mats, other.MATS) do
    if other.MatFresh(mats[i]) then
      kept = kept + 1
    else
      jobs[#jobs + 1] = { kind = "mat", id = mats[i], key = C_AuctionHouse.MakeItemKey(mats[i]), name = ns.ItemName(mats[i]), br = def.lo }
    end
  end
  local one = { kind = "keys", keys = {}, ids = {}, want = {}, br = def.lo }
  if C_AuctionHouse.SearchForItemKeys and not other.noKeys then
    for _, id in ipairs(ids) do
      local level = other.Level(id)
      if level and #one.ids < other.MAX_KEYS then
        one.ids[#one.ids + 1], one.keys[#one.keys + 1], one.want[id] = id, C_AuctionHouse.MakeItemKey(id, level), true
      end
    end
  end
  if #one.ids > 1 then jobs[#jobs + 1] = one else one.want = {} end
  for _, id in ipairs(ids) do
    if not one.want[id] then jobs[#jobs + 1] = { kind = "browse", id = id, name = NameOf(id), br = def.lo } end
  end
  wideFound = nil
  if set.wide then jobs[#jobs + 1] = { kind = "wide", pages = 0, checked = 0, cands = {}, seen = {}, br = def.lo } end
  local db = ns.DB()
  db.buyScans = db.buyScans or {}
  scan = { t = time(), at = GetTime(), br = def.lo, list = #ids, wide = set.wide or nil, matsKept = kept > 0 and kept or nil, v = db.addonVersion }
  if other.showAt then scan.open, other.showAt = math.floor((GetTime() - other.showAt) * 100 + 0.5) / 100, nil end  -- opened this long before
  scan.zone, scan.sub = Where()
  db.buyScans[#db.buyScans + 1] = scan
  while #db.buyScans > MAX_SCANS do table.remove(db.buyScans, 1) end
  scanTotal, sweeping, shown = #jobs, true, nil
  other.keys:SetShown(S().pauseShop == true)
  if panel then panel.from = 0 end                -- the list from its top
  Pump()
  if Update then Update() end
end

other.StartScan = StartScan

-- The first search of a visit: as soon as the game has the list items' details (their limits need them), a second at most.
function other.Begin(visitNo, tries)
  C_Timer.After(0.2, ns.Safe(function()
    if not ahOpen or other.opened ~= visitNo or S().noSearch then return end
    if tries < 4 then
      for id in pairs(Br().items) do
        if not GetItemInfo(id) then other.Begin(visitNo, tries + 1) return end
      end
    end
    StartScan()
  end))
end

-- The browse answer: which versions of the item are listed, and their lowest price.
local function OnBrowseResults()
  local job = current
  if job and job.kind == "keys" then
    if Stale(job) or job.scan ~= scan then Done(job) else other.OnKeys(job) end
    return
  end
  if job and job.kind == "wide" then
    if Stale(job) then Done(job) return end
    local results = C_AuctionHouse.GetBrowseResults() or {}
    if job.mixed then other.Settle(job) return end
    if job.settling or other.Odd(job, results) then return end
    if job.started and (#results == 0 or other.echo == GetTime()) then return end  -- a purchase's repeat: the next page is still to come
    job.started, job.again = true, nil            -- each page that comes gives the next one its own second try
    TakeWide(job, results)
    MoreOrFinishWide(job)
    return
  end
  if not (job and job.kind == "browse") then return end
  local results = C_AuctionHouse.GetBrowseResults() or {}
  local mine = {}
  for _, r in ipairs(results) do
    if r.itemKey and r.itemKey.itemID == job.id and other.Listed(r) then mine[#mine + 1] = r end
  end
  if job.mixed and not Stale(job) then
    if #mine > 0 then job.maybe = mine end
    other.Settle(job)
    return
  end
  if not Stale(job) and other.Odd(job, results) then return end
  if #results > 0 and #mine == 0 then             -- another addon's search (ours is still coming), or ours
    local want = tostring(job.name or ""):lower() -- with only other items whose names
    local ours = want ~= ""
    for _, r in ipairs(results) do                -- hold this one's: then it's ours, and none is listed
      local n = r.itemKey and C_Item.GetItemNameByID and C_Item.GetItemNameByID(r.itemKey.itemID)
      if not (type(n) == "string" and n:lower():find(want, 1, true)) then ours = false break end
    end
    if not ours then return end
  end
  if Stale(job) then Done(job) return end
  other.Take(job, mine)
end

-- The versions of the item that are listed (none: an empty list): its row, and a search for each one under the limit.
function other.Take(job, mine)
  if mine ~= job.maybe then other.Learn(job.id, mine) end      -- (someone else's answer may leave versions out)
  other.Found(job.id, job.name, mine, job.br)
  Done(job)
end
function other.Found(id, name, mine, br)
  local f = { checked = true, listed = 0 }
  found[id] = f
  Count("answered")
  local lim = Limit(id)
  for _, r in ipairs(mine) do
    f.listed = f.listed + (r.totalQuantity or 0)
    if r.minPrice and (not f.cheapest or r.minPrice < f.cheapest) then f.cheapest, f.key = r.minPrice, r.itemKey end
    if lim and r.minPrice and r.minPrice <= lim then  -- something under the limit: fetch the auctions
      other.AddItem({ kind = "item", id = id, key = r.itemKey, name = name, br = br, price = r.minPrice })
    end
  end
end

-- The wider scan's answer, a page at a time: green armor and weapons of the bracket's item levels that are
-- not on the buy list, can be disenchanted, aren't blocked, and are listed under their limit.
-- Wands are left out: wands made by enchanters can't be disenchanted, the auction house doesn't say
-- which wand was made and which dropped, and a cheap wand priced as a weapon looked like the best deal
-- of all.
--
-- The answer comes cheapest first (all 33 recorded searches, 282 pages, none out of order). So once a page ends above the highest limit any green of the level
-- can have, no later page can hold a bargain, and none is asked for (1.1.7). Not if the prices ever came out of order.
function other.TopLimit()
  local def, top = Def(), 0
  for ilvl = def.lo, def.hi do
    for _, class in ipairs({ 2, 4 }) do
      local lim = WideLimit(0, ilvl, class)
      if not lim then return nil end              -- a price is missing: every page, as before
      top = math.max(top, lim)
    end
  end
  return top
end
function other.PastLimits(job, results)
  local last = job.last or 0
  for _, r in ipairs(results or {}) do
    local p = r.minPrice
    if p then
      if p < last then job.unsorted = true end
      last = p
    end
  end
  job.last = last
  local top = not job.unsorted and other.TopLimit()
  job.past = top and last > top or nil
end
TakeWide = function(job, results)
  other.PastLimits(job, results)
  local s, def = Br()
  local blocked = (ns.DB().queue or {}).blocked or {}
  for _, r in ipairs(results or {}) do
    local key = r.itemKey
    local id = key and key.itemID
    local seenKey = id and (id .. ":" .. (key.itemLevel or 0) .. ":" .. (key.itemSuffix or 0))
    if id and r.minPrice and not job.seen[seenKey] and not s.items[id] and not (ns.NoDE and ns.NoDE[id]) and not blocked[id] then
      job.seen[seenKey] = true
      local _, _, _, _, _, classID, subclassID = GetItemInfoInstant(id)
      local _, _, quality, infoLevel = GetItemInfo(id)
      local ilvl = (key.itemLevel and key.itemLevel > 0) and key.itemLevel or infoLevel
      local green = quality == nil or quality == 2  -- the search asks for greens only; nil = not loaded yet
      if ilvl and ilvl >= def.lo and ilvl <= def.hi and green and (classID == 4 or (classID == 2 and subclassID ~= WAND)) then
        job.checked = job.checked + 1
        local lim = WideLimit(id, ilvl, classID)
        if lim and r.minPrice <= lim then
          job.cands[#job.cands + 1] = { id = id, key = key, ilvl = ilvl, class = classID, limit = lim, price = r.minPrice }
        end
      end
    end
  end
end

-- More pages to read, or queue the auction searches for the best candidates.
MoreOrFinishWide = function(job)
  local api = C_AuctionHouse
  other.Heard(job)
  if not job.past and job.pages < WIDE_PAGES and api.HasFullBrowseResults and api.RequestMoreBrowseResults and not api.HasFullBrowseResults() then
    if #flight > 0 or other.paused or other.Landing() or other.ask.Dialog() then      -- the purchase first: this message would throw it out
      job.hold, job.tok = true, job.tok + 1       -- (its time limit is off)
      other.Retry()
      return
    end
    job.pages, job.hold = job.pages + 1, nil
    Count("pages")
    ns.Tape("Q", "more")
    queue.ask, queue.askAt = job, GetTime()
    other.Asked(job, "more")
    api.RequestMoreBrowseResults()
    ArmTimeout(job)
  else
    job.partial = not job.past and api.HasFullBrowseResults and not api.HasFullBrowseResults() or nil
    FinishWide(job)
  end
end

FinishWide = function(job)
  if current ~= job then return end
  table.sort(job.cands, function(a, b) return (a.limit - a.price) > (b.limit - b.price) end)
  for i = 1, math.min(#job.cands, WIDE_SEARCHES) do                -- (the best margins, then asked cheapest first)
    local c = job.cands[i]
    local name = (C_Item.GetItemNameByID and C_Item.GetItemNameByID(c.id)) or ("item " .. c.id)
    other.AddItem({ kind = "item", id = c.id, key = c.key, name = name, wide = true, ilvl = c.ilvl,
                    class = c.class, limit = c.limit, br = job.br, price = c.price })
  end
  wideFound = { checked = job.checked, cands = #job.cands, partial = job.partial }
  if scan then scan.wideChecked, scan.wideCands, scan.widePartial = job.checked, #job.cands, job.partial end
  if job.partial then
    note = string.format(job.crowded and "Any green %s: another search got in the way (%d looked at). Press Look again once it's done."
      or "Any green %s: stopped before the last page (%d looked at); there may be more.", Def().label, job.checked)
  end
  Done(job)
end

-- The auctions of one item under its limit. Your own auctions, and ones you skipped, are left out. All
-- the listings are kept cheapest first.
local function Cheaper(a, b)
  local ua, ub = a.price / a.qty, b.price / b.qty
  if ua ~= ub then return ua < ub end
  return a.auctionID < b.auctionID
end
-- Replaces the listings of one version of an item (key) with the auctions the game now holds for it.
-- what = { id, name, wide, ilvl, class, limit }: the search job, or what the panel knows of the item.
local function TakeItemResults(key, what, count)
  unanswered[KeyId(key)] = nil
  local lim = what.wide and what.limit or Limit(what.id)
  if what.wide then                               -- loaded by now, if it wasn't when it was found: greens only
    local _, _, quality = GetItemInfo(what.id)
    if quality and quality ~= 2 then lim = nil end
  end
  local n = C_AuctionHouse.GetNumItemSearchResults(key) or 0
  local results, ids = {}, {}
  for i = 1, n do
    local r = C_AuctionHouse.GetItemSearchResultInfo(key, i)
    if r and not ids[r.auctionID] then results[#results + 1] = r; ids[r.auctionID] = true end   -- (each auction once, even if named twice)
  end
  local kept = 0                                  -- this item's old listings go (in one pass: there can be hundreds),
  for i = 1, #listings do                         -- and any auction now listed again under another form of the key
    local l = listings[i]
    if SameKey(l.key, key) or ids[l.auctionID] then lately[l.auctionID] = l else kept = kept + 1; listings[kept] = l end
  end
  for i = #listings, kept + 1, -1 do listings[i] = nil end
  local onWay = {}                                -- purchases on their way stay marked so (0.24.1: a refreshed
  for _, b in ipairs(flight) do onWay[b.auctionID] = b end   -- search offered them again, and they could be bid twice)
  for _, r in ipairs(results) do
    if r and r.buyoutAmount and r.buyoutAmount > 0 and not r.containsOwnerItem and not skipped[r.auctionID]
        and not other.ask.mine[r.auctionID] then  -- (bought this visit: a search right behind the purchase can still list it)
      local qty = math.max(r.quantity or 1, 1)
      if lim and r.buyoutAmount / qty <= lim then
        local name = what.name
        if what.wide and type(r.itemLink) == "string" then name = r.itemLink:match("%[(.-)%]") or name end
        listings[#listings + 1] = { auctionID = r.auctionID, price = r.buyoutAmount, qty = qty, id = what.id,
                                    key = key, name = name, wide = what.wide, ilvl = what.ilvl, class = what.class,
                                    limit = lim, margin = lim - r.buyoutAmount / qty, got = GetTime(), br = Def().lo, scan = scan }
        local b = onWay[r.auctionID]
        if b then listings[#listings].inflight = true; b.listing = listings[#listings] end
        if count then Count(what.wide and "underWide" or "under") end
      end
    end
  end
  table.sort(listings, Cheaper)
end

-- What the panel knows of a version of an item someone else searched: a buy-list item, or one of the
-- other greens it has listed. nil for anything else.
local function Known(key)
  local id = key and key.itemID
  if not id then return nil end
  if Br().items[id] then return { id = id, name = NameOf(id) } end
  for _, l in ipairs(listings) do if l.wide and SameKey(l.key, key) then return l end end
  return unanswered[KeyId(key)]                   -- a green whose own search got no answer
end

local function TakeOurs(job)
  if Stale(job) then Done(job) return end
  TakeItemResults(job.key, job, not job.refetch)
  if job.look then                                -- your click asked for it
    other.lookedFor, other.lookedAt = KeyId(job.key), GetTime()
    local there
    for _, l in ipairs(listings) do if l.auctionID == other.wanted then there = true end end
    if other.wanted then note = not there and tostring(job.name) .. " is gone; the button has the next one." or nil end
    other.wanted = nil
  end
  Count("itemSearches")
  Done(job)
  if Update then Update() end
end

local function OnItemResults(key)
  other.ask.Results(key)
  local job = current
  local ours = job and job.kind == "item" and SameKey(job.key, key)
  if key then SetFresh(key) end
  if not ours then                                -- the auction house window (yours) or another addon
    -- When a browse search goes out, or the auction house window refreshes an item, the game lets go of the
    -- auctions it held and says so with an empty answer. That is not "all gone": up to 0.29.0 it threw away the
    -- listings just found. Only the panel's own search can say an item has none; one bought by someone else since is
    -- dropped when its click comes back "already gone".
    if (C_AuctionHouse.GetNumItemSearchResults(key) or 0) == 0 then
      fresh = nil
      return
    end
    local what = ahOpen and Known(key)
    if what then
      TakeItemResults(key, what)                  -- the list follows what that window shows
      Count("windowResults")
      if Update then Update() end
    end
    return
  end
  -- An empty answer to the panel's own search can be such a refresh too (a row clicked at that moment), with the full
  -- list right behind it (0.2 s): it is believed only if nothing more comes.
  if not Stale(job) and (C_AuctionHouse.GetNumItemSearchResults(job.key) or 0) == 0 then
    if job.emptied then return end
    job.emptied = true
    job.tok = job.tok + 1                         -- answered: its time limit is off
    local tok = job.tok
    C_Timer.After(EMPTY_WAIT, ns.Safe(function()
      if current == job and job.tok == tok then TakeOurs(job) end
    end))
    return
  end
  TakeOurs(job)
end

-- Someone else's browse or commodity search: the game no longer holds the item search (noted for the report).
local function OnOtherResults()
  fresh = nil
end

----------------------------------------------------------------------------------------------
-- Buying
----------------------------------------------------------------------------------------------
-- The purchase on its way: one at most, and the button waits for it.
local function InFlight(b) for i, x in ipairs(flight) do if x == b then return i end end end
local function Land(b)                            -- answered (or given up on): no longer on its way
  local i = InFlight(b)
  if i then table.remove(flight, i) end
  if b.listing then b.listing.inflight = nil end
  if #flight == 0 and held and not nextBr then                   -- a row clicked meanwhile: its search can go now
    local key = held
    held = nil
    pcall(ShowInAuctionHouse, key)
    other.after = nil                             -- that search waits now, not the game's refresh: the button waits for "ready"
  end
end
local function Locked() return #flight > 0 end

local function DropListing(auctionID)
  if other.wanted == auctionID then other.wanted = nil end                -- its lookup has nothing left to say about it
  for i = #listings, 1, -1 do if listings[i].auctionID == auctionID then table.remove(listings, i) end end
end

local function ErrName(err)
  for k, v in pairs(ERR) do if v == err then return k end end
  return tostring(err)
end
local GONE = { [ERR.ItemNotFound or 4] = true, [ERR.HigherBid or 1] = true, [ERR.DoubleBid or 23] = true,
               [ERR.ItemNotAvailable or 25] = true }
local BUSY = { [ERR.IsBusy or 7] = true, [ERR.Unavailable or 8] = true, [ERR.DatabaseError or 10] = true }

-- What the auction house did after a click, kept with the click: "PURCHASED+0.4", "DROPPED+0.1", ...
local EV_SHORT = {
  AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED = "queued", AUCTION_HOUSE_THROTTLED_MESSAGE_SENT = "sent",
  AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED = "DROPPED", AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED = "answer",
  AUCTION_HOUSE_THROTTLED_SYSTEM_READY = "ready", AUCTION_HOUSE_PURCHASE_COMPLETED = "PURCHASED",
  AUCTION_HOUSE_SHOW_ERROR = "ERROR", AUCTION_HOUSE_SHOW_NOTIFICATION = "notice",
  AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION = "notice", PLAYER_MONEY = "gold",
  ITEM_SEARCH_RESULTS_UPDATED = "itemResults", AUCTION_HOUSE_BROWSE_RESULTS_UPDATED = "browseResults",
  AUCTION_HOUSE_BROWSE_RESULTS_ADDED = "browseMore", COMMODITY_SEARCH_RESULTS_UPDATED = "commodityResults",
  ADDON_ACTION_BLOCKED = "BLOCKED", ADDON_ACTION_FORBIDDEN = "FORBIDDEN",
}
local function NoteEvent(event, a1)
  local b = lastTry
  if not (b and GetTime() - b.at < TRY_WATCH and #b.try.ev < 24) then return end
  local name = EV_SHORT[event]
  if not name then return end
  local plain = ns.Usable(a1)                     -- a hidden value is never compared or printed
  if event == "AUCTION_HOUSE_SHOW_ERROR" then name = name .. ":" .. (plain and ErrName(a1) or "?")
  elseif event == "AUCTION_HOUSE_SHOW_NOTIFICATION" or event == "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION" then
    name = name .. ":" .. (plain and tostring(a1) or "?")
  elseif event == "PLAYER_MONEY" then name = name .. ":" .. (GetMoney() - b.money)
  elseif event == "AUCTION_HOUSE_PURCHASE_COMPLETED" then name = name .. ((plain and a1 == b.auctionID) and "" or ":other")
  elseif (event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN") and not (plain and a1 == ADDON) then return
  end
  b.try.ev[#b.try.ev + 1] = string.format("%s+%.1f", name, GetTime() - b.at)
end

-- The listing the button offers: the cheapest of all, or, after a row was clicked, that item's cheapest.
-- When none of the clicked item is left under its limit, it goes back to the cheapest of all.
local function Picked(l)
  if pick == "wide" then return l.wide end
  return not l.wide and l.id == pick
end
local function Offer()
  if pick then
    local coming                                  -- some of it is on its way: it may still fail
    for _, l in ipairs(listings) do
      if Picked(l) then
        if not l.inflight then return l end
        coming = true
      end
    end
    if not sweeping and not coming then           -- (while searching, more of it may still come)
      note = (pick == "wide" and "No other greens left under their value" or ("No " .. NameOf(pick) .. " left under its limit"))
        .. "; back to the cheapest of all."
      pick = nil
    end
  end
  for _, l in ipairs(listings) do if not l.inflight then return l end end
end
-- What the button can offer before the search is through (1.1.7): the same listing it would offer at the end. The list searches are done, so
-- the lowest price of every item still to look up is known, and none is below this one. And the game holds its auctions: no list search goes
-- out any more, or one of someone else's would have let go of them (then the search goes on and fetches them again).
function other.Early()
  if not sweeping or other.paused or nextBr then return nil end
  if current and Stale(current) then return nil end
  local l = Offer()
  if not l or not other.ask.held[KeyId(l.key)] then return nil end
  local unit, mine = l.price / l.qty, pick and Picked(l)
  local function later(j)                         -- j can only bring something that comes after l
    if j.kind ~= "item" or j.look then return false end
    if pick and Picked(j) then return mine and unit <= (j.price or 0) end   -- (a clicked row's own come first)
    return mine or unit <= (j.price or 0)
  end
  if current and not later(current) then return nil end
  for _, j in ipairs(jobs) do if not later(j) then return nil end end
  return l
end
-- While the button can buy, the search keeps out of the way: a question of its own would grey the button for about half a second. The next
-- one goes REST seconds after the button came up, HOLD seconds after a purchase, and not while the mouse is on the button (HOVER at most).
other.REST, other.HOVER, other.SHOP = 1.5, 10, 5
function other.Rest(job)
  if job.look or not (panel and panel:IsShown()) or not other.Early() then other.restAt = nil return false end
  if not Ready() then return false end            -- (it waits for the game first)
  local now = GetTime()
  if not other.restAt then
    other.restAt = now
    Update()
  end
  if other.boughtAt and other.boughtAt > other.restAt then other.restAt = other.boughtAt end      -- (from the last purchase)
  return now - other.restAt < other.REST or (other.boughtAt and now - other.boughtAt < other.HOLD) or (other.restTill and now < other.restTill)
    or (now - other.restAt < other.HOVER and buyBtn:IsMouseOver()) or false
end
-- Ready to buy: nothing is waiting for an answer, and the search is through or can't find anything that comes before.
local function Armed()
  return Offer() ~= nil and not nextBr and not Locked() and not current and (not sweeping or other.Early() ~= nil)
end

-- The listing's item searched again (one query, first in line), when what the panel holds of it is old.
local function LookAgainAt(l)
  if current and current.kind == "item" and SameKey(current.key, l.key) then return end
  for i = #jobs, 1, -1 do if jobs[i].kind == "item" and SameKey(jobs[i].key, l.key) then table.remove(jobs, i) end end      -- (it goes now)
  table.insert(jobs, 1, { kind = "item", id = l.id, key = l.key, name = l.name, wide = l.wide, ilvl = l.ilvl,
                          class = l.class, limit = l.limit, br = l.br, price = l.price / l.qty, look = true })
  Count("oldLooks")
  other.after = nil                               -- a lookup, not a purchase: the button waits for "ready"
  Pump()
end

local function Buy()
  if nextBr or Locked() or not ahOpen then return end
  if other.paused then other.GoOn() return end
  local l = Offer()
  if not l then
    if scanTotal == 0 and not S().noSearch then StartScan() end        -- "nothing under your limits: click to look again"
    return
  end
  if not Armed() then Update() return end         -- the button says what it's waiting for
  if l ~= shown then Update() return end          -- never buy anything but what the button names
  local since = GetTime() - (l.got or 0)
  if since > OLD_SECS then                        -- Found too long ago, it may be gone; this click looks
    other.wanted = l.auctionID
    note = string.format("%s was found %d min ago: looking again. Click when it's ready.",
      l.name, math.max(1, math.floor(since / 60 + 0.5)))
    LookAgainAt(l)
    Update()
    return
  end
  -- Let go of by a later search: the game would ignore the purchase, so this click fetches it again. If someone else's search
  -- came right after that too, the next click sends the purchase all the same.
  if not other.ask.held[KeyId(l.key)] and not (other.lookedFor == KeyId(l.key) and GetTime() - other.lookedAt < 10
      and (other.theirsAt or 0) >= other.lookedAt) then
    other.wanted = l.auctionID
    note = "Loading " .. l.name .. " again after another search. Click when it's ready."
    Count("heldLooks")
    LookAgainAt(l)
    Update()
    return
  end
  local lim = LimitOf(l)                          -- prices may have moved since the search
  if not lim or l.price / l.qty > lim then
    DropListing(l.auctionID)
    Count("overLimit")
    note = l.name .. " is now over its limit; skipped."
    Kick()
    return
  end
  if other.Gold() < l.price then
    note = "Not enough gold for " .. l.name .. " (" .. Short(l.price) .. ")."
    Update()
    return
  end
  local ready = Ready()
  if not (ready or other.Keeps()) then            -- a click sent now could be dropped: ask for another
    Count("busy")
    note = "The auction house is busy for a moment; click again."
    Update()
    return
  end
  local db = ns.DB()
  local age = SearchAge(l)                        -- nil: something else was searched since (it buys all the same)
  local try = { t = time(), g = math.floor(GetTime() * 100 + 0.5) / 100, id = l.id, p = l.price, a = l.auctionID, w = l.wide or nil, br = l.br, ev = {},
                early = sweeping or nil,          -- early: bought before the search was through
                age = age, stale = not age or nil, kept = not ready or nil,    -- kept: clicked before the game was ready
                place = not ready and other.after.waits and true or nil,      -- place: it takes the place of the game's own refresh
                gold = not ready and not other.after.done and true or nil }   -- gold: the one before was paid, "purchased" not in yet
  db.buyTries = db.buyTries or {}
  db.buyTries[#db.buyTries + 1] = try
  while #db.buyTries > TRY_KEEP do table.remove(db.buyTries, 1) end
  for id, b in pairs(recent) do if GetTime() - b.at > LATE_SECS then recent[id] = nil end end
  lastMoney = GetMoney()
  local b = { auctionID = l.auctionID, price = l.price, id = l.id, name = l.name, money = GetMoney(), at = GetTime(),
              try = try, listing = l, br = l.br, scan = scan, visit = visit.id }                -- money: for the click's record of what the gold did after
  l.inflight = true
  flight[#flight + 1] = b
  recent[l.auctionID], lastTry = b, b
  ns.Tape("P", l.auctionID, l.price, l.id)
  Count("clicks")
  visit.clicks = visit.clicks + 1
  C_Timer.After(QUERY_TIMEOUT, ns.Safe(function()
    if b.done or not InFlight(b) then return end
    Land(b)                                       -- no answer: free it, so another click can try it
    b.try.r = "no answer"
    note = "No answer for " .. b.name .. "; click again to try once more."
    Count("buyTimeouts")
    Kick()
  end))                                           -- (set first: an error in the call can't leave the click stuck)
  -- The game fires "sent" or "queued" at once for a click it takes. Neither: it ignored the click and there will be no answer, so
  -- the button is freed and the item looked up again now. Should an answer come after all, it is still written down, once.
  C_Timer.After(IGNORED_SECS, ns.Safe(function()
    if b.done or b.seen or b.sent or not InFlight(b) then return end
    if queue.press == b then queue.press = nil end
    Land(b)
    b.try.r = "ignored"
    Count("ignored", 1, b.scan)
    note = "Click ignored for " .. b.name .. ": looking again. Click when ready."
    if nextBr or not ahOpen then Kick() return end
    other.wanted = b.auctionID
    LookAgainAt(l)
    Update()
  end))
  queue.press, queue.calling, other.boughtAt = b, GetTime(), GetTime()
  C_AuctionHouse.PlaceBid(l.auctionID, l.price)   -- must run inside the click itself
  queue.calling = nil
  Update()
end

-- The bookkeeping between answers and gold drops. The lists are short.
local function Expire(list)
  for i = #list, 1, -1 do if GetTime() - list[i].at > LATE_SECS then table.remove(list, i) end end
end
-- An answer's gold: a drop already seen (its own first, else any of that price), taken so no guess uses it.
local function TakeGold(price, b)
  Expire(goldSeen)
  local at
  for i, g in ipairs(goldSeen) do
    if g.price == price and (g.b == b or not at) then at = i; if g.b == b then break end end
  end
  if at then table.remove(goldSeen, at) return true end
end
-- A purchase written down from gold alone, of this price: the answer just named a different auction.
local function TakeGuess(price)
  Expire(guessed)
  for i, g in ipairs(guessed) do if g.price == price then table.remove(guessed, i) return g end end
end
local function Write(what, w)
  local db = ns.DB()
  db.buys = db.buys or {}
  local zone, sub = Where()
  local rec = { t = time(), id = what.id, p = what.price, n = what.name, w = w, br = what.br,
                z = zone and sub and (zone .. " / " .. sub) or zone or sub }
  db.buys[#db.buys + 1] = rec
  while #db.buys > MAX_BUYS do table.remove(db.buys, 1) end
  for a, c in pairs(counted) do if GetTime() - c.at > LATE_SECS then counted[a] = nil end end
  counted[what.auctionID] = { at = GetTime(), rec = rec }
  return rec
end
-- An answer (or the window, or the notice) for a purchase not written down yet. Its gold: one seen already,
-- or still to come. With neither, a purchase guessed from gold of that price was this one: that line is
-- corrected. Returns true when it was.
local function Settle(what, w)
  if TakeGold(what.price, what) then return end
  local g = TakeGuess(what.price)
  if g then
    g.rec.id, g.rec.n, g.rec.w, g.rec.br = what.id, what.name, w, what.br
    counted[what.auctionID] = { at = GetTime(), rec = g.rec }
    if g.b and g.b.auctionID then counted[g.b.auctionID] = nil end
    Count("guessFixed")
    return true
  end
  goldDue[#goldDue + 1] = { price = what.price, at = GetTime() }
end

-- A purchase went through: the auction house said so, or the win notice came, or your gold dropped by
-- exactly the price and no answer came. Written down once, however many of those arrive, even after the
-- button gave up, and once for an auction that was sent twice (a click again after the game dropped one).
Bought = function(b, how)
  if b.done then return end
  b.done = true
  local late = not InFlight(b) and not b.paid      -- (paid: the button let it go on its gold drop)
  Land(b)
  local c = counted[b.auctionID]
  if c and GetTime() - c.at <= LATE_SECS then
    b.try.r = "bought (written down already)"
    Count("twice", 1, b.scan)
    Kick()
    return
  end
  DropListing(b.auctionID)
  b.try.r = (late and "late, " or "") .. "bought (" .. how .. ")"
  other.paidAt = nil                              -- answered
  if how ~= "gold" and Settle(b) then
    b.try.r = b.try.r .. ", by a gold drop first"
    Kick()
    return
  end
  local rec = Write(b)
  if how == "gold" then guessed[#guessed + 1] = { price = b.price, at = GetTime(), rec = rec, b = b } end
  visit.n, visit.spent = visit.n + 1, visit.spent + b.price
  local now = GetTime()                           -- for the line at the end of the visit
  if b.visit == visit.id then visit.hits = visit.hits + 1 end             -- (not one clicked before you left and came back)
  if visit.last and now - visit.last < 5 then visit.gaps, visit.gapSecs = visit.gaps + 1, visit.gapSecs + now - visit.last end
  visit.last = now
  Count("bought", 1, b.scan); Count("spent", b.price, b.scan)
  if late then Count("lateBuys", 1, b.scan) end
  note = "Bought " .. b.name .. " for " .. Short(b.price) .. "."
  Kick()
end

-- A purchase in the auction house's own window of an auction the panel had listed: recorded like one of
-- the panel's (DisenchantTallyDB.buys, marked w = "window"). Auctions over your limit aren't in the panel's
-- list, so buying one of those there isn't recorded here (TSM still records it).
local function BoughtInWindow(l)
  DropListing(l.auctionID)
  lately[l.auctionID] = nil
  local c = counted[l.auctionID]
  if c and GetTime() - c.at <= LATE_SECS then return end
  if Settle(l, "window") then return end
  Write(l, "window")
  visit.n, visit.spent = visit.n + 1, visit.spent + l.price
  local at = scan and scan.br ~= l.br and l.scan or nil  -- found before a switch: counts there
  Count("boughtWindow", 1, at); Count("spent", l.price, at)
  note = "Bought " .. l.name .. " for " .. Short(l.price) .. " in the auction house window."
  Kick()
end

local function OnPurchased(auctionID)
  if auctionID then other.ask.mine[auctionID] = true end
  local b = auctionID and recent[auctionID]
  if b and b.done then                            -- already written down (from its gold): that was right
    for i = #guessed, 1, -1 do if guessed[i].b == b then table.remove(guessed, i) end end
    return
  end
  if b then Bought(b, "answer") return end
  if not auctionID then return end
  for _, l in ipairs(listings) do
    if l.auctionID == auctionID then BoughtInWindow(l) return end
  end
  local l = lately[auctionID]                     -- the window's own refresh may have come first
  if l then lately[auctionID] = nil; BoughtInWindow(l) end
end

-- "You won an auction for X": the same news by another road.
local WON = Enum.AuctionHouseNotification and Enum.AuctionHouseNotification.AuctionWon or 2
local function OnNotice(kind, text, auctionID)
  if not (ns.Usable(kind) and kind == WON) then return end
  -- The notice names its auction (all 586 in recorded sessions did), so then only that one counts. Up to 1.0.3 a notice
  -- for an auction bought in the auction house's own window went by its name instead, to a click of yours on the same item
  -- that was still waiting: that one was written down too, and never happened.
  local named = ns.Usable(auctionID) and type(auctionID) == "number" and auctionID > 0
  local b = named and recent[auctionID] or nil
  if not named and ns.Usable(text) and type(text) == "string" then
    local n = 0                                   -- by name only when one purchase on its way has that name
    for _, x in ipairs(flight) do if x.name == text then b, n = x, n + 1 end end
    if n ~= 1 then b = nil end                    -- (0.24.1: else the gold drop or the answer settles it)
  end
  if b then Bought(b, "notice") end
end

-- Your gold dropped by exactly the price of the purchase on its way.
-- That frees the button at once; it is written down when the answer comes (which names the auction), or
-- after GOLD_WAIT if none does (0.24.2: before, the drop was written down at once against the first
-- purchase of that price, and the answer could then write down another).
other.ANSWER = 0.25                               -- gold gone, answer not here yet: the button gives it this long, so the next
local function Paid(b)                            -- purchase doesn't go out in front of it
  Land(b)
  b.paid, other.paidAt = true, GetTime()
  other.ask.mine[b.auctionID] = true              -- yours: a list that comes before "purchased" can't offer it again
  other.After("paid", b)
  C_Timer.After(other.ANSWER + 0.02, ns.Safe(function() Update() end))
  if b.listing then b.listing.inflight, b.listing.paid = true, true end  -- not offered or counted again while its answer is still to come
  local g = { price = b.price, at = GetTime(), b = b }
  goldSeen[#goldSeen + 1] = g
  note = "Paid " .. Short(b.price) .. " for " .. b.name .. "."
  C_Timer.After(GOLD_WAIT, ns.Safe(function()
    for i, x in ipairs(goldSeen) do               -- its drop, or the one it was given after another took it
      if x.b == b then table.remove(goldSeen, i); Bought(b, "gold") return end
    end
  end))
end
local function HasGold(b) for _, x in ipairs(goldSeen) do if x.b == b then return true end end end
local function OnMoney()
  local now = GetMoney()
  local drop = lastMoney and lastMoney - now or 0
  lastMoney = now
  if drop <= 0 then return end
  Expire(goldDue)
  for i, g in ipairs(goldDue) do                  -- the gold of a purchase already written down
    if g.price == drop then table.remove(goldDue, i) return end
  end
  local owed, hit = 0, nil                        -- several in one drop: all still owed, with or without the one on its way
  for _, g in ipairs(goldDue) do owed = owed + g.price end
  if owed > 0 and drop >= owed then
    local b = flight[1]
    if drop == owed then wipe(goldDue) return end
    if b and b ~= queue.msg and not b.done and b.price == drop - owed then wipe(goldDue); drop = b.price end
  end
  for _, b in ipairs(flight) do
    if b.price == drop and not b.done and b ~= queue.msg then hit = b break end      -- (not a click still waiting to be sent)
  end
  if hit then Paid(hit) Kick() return end
  -- nothing on its way costs that. A purchase let go on a drop of that price that an answer then said was
  -- another's: this drop is its own. Else a click the game said it dropped that went through after all,
  -- or the window's purchase whose answer is still coming (or not the auction house at all): an answer
  -- takes it.
  Expire(goldSeen)
  local owner
  for _, b in pairs(recent) do
    if b.paid and not b.done and b.price == drop and not HasGold(b) and GetTime() - b.at <= LATE_SECS
      and (not owner or b.at < owner.at) then owner = b end
  end
  goldSeen[#goldSeen + 1] = { price = drop, at = GetTime(), b = owner }
end

local function OnError(err)
  -- Never a click still waiting to be sent: an error that comes then is about something else.
  local b = flight[1]
  if not b or (b == queue.msg and not b.sent) then return end
  Land(b)
  b.try.r = "error: " .. ErrName(err)
  if scan then
    scan.errors = scan.errors or {}
    scan.errors[tostring(err)] = (scan.errors[tostring(err)] or 0) + 1
  end
  if ERR.NotEnoughMoney and err == ERR.NotEnoughMoney then
    note = "Not enough gold for " .. b.name .. "."
  elseif ERR.BidOwn and err == ERR.BidOwn then
    DropListing(b.auctionID)
    note = b.name .. " is your own auction; skipped."
  elseif GONE[err] then
    DropListing(b.auctionID)                      -- sold to someone else, or otherwise gone
    note = b.name .. " for " .. Short(b.price) .. " was already gone; next one is up."
  elseif BUSY[err] then
    Count("busy")
    note = "The auction house was busy; click again."
  else
    note = "Refused: " .. b.name .. " (" .. ErrName(err) .. "). Skip it, or press Look again."
  end
  Kick()
end

-- The click an event is about, when it is the one just made.
function queue.Own()
  local b = queue.press
  if b and (queue.calling == GetTime() or GetTime() - b.at < IGNORED_SECS) then return b end
end
function queue.OnQueued()
  local b = queue.Own()
  if b then b.seen = true end
  local mine = not b and queue.ask and GetTime() - queue.askAt < queue.LATE and queue.ask or nil
  queue.msg, queue.press, queue.search, queue.ask = b or "other", nil, mine, nil
end
function queue.OnSent()
  local b = (queue.calling == GetTime() or not queue.msg) and queue.Own() or nil
  if b then queue.press = nil                     -- sent at once
  else b, queue.msg, queue.search = queue.msg, nil, nil end          -- the waiting one goes
  queue.ask = nil
  if type(b) == "table" then b.seen, b.sent = true, true return b end
end
function queue.Reset()
  queue.msg, queue.press, queue.calling, queue.ask, queue.search, other.after = nil, nil, nil, nil, nil, nil
  visit.id = (visit.id or 0) + 1
  visit.clicks, visit.lost, visit.hits, visit.gaps, visit.gapSecs, visit.last = 0, 0, 0, 0, 0, nil
end
-- Leaving the auction house: one line that says how the clicks went, so versions can be compared.
function queue.Report()
  if visit.clicks == 0 then return end
  say(string.format("Buy clicks this visit: %d, bought: %d. Dropped by the auction house: %d. Already sold or no answer: %d.%s",
    visit.clicks, visit.hits, visit.lost, math.max(visit.clicks - visit.hits - visit.lost, 0),
    visit.gaps > 0 and string.format(" While buying (pauses over 5 s left out): one every %.1f s.", visit.gapSecs / visit.gaps) or ""))
end

-- The panel's own search was the waiting message, and something threw it out: asked again, or that
-- item would be missing from the finds.
function queue.LostSearch()
  local job = queue.search
  queue.search = nil
  if not job or job ~= current then return end
  if Stale(job) or job.scan ~= scan then Done(job) return end
  Count("searchLost")
  if job.settling then return end                 -- all of it is asked again in a moment anyway (other.Settle)
  job.tok = job.tok + 1                           -- its time limit is off
  if job.kind == "wide" and job.started then      -- one page of it
    job.pages, job.hold = job.pages - 1, true
  else
    current = nil
    table.insert(jobs, 1, job)
  end
  other.Retry()
end

-- The game's queue threw the waiting message away. If that was a click of yours, say so now rather than after the wait.
local function OnDropped()
  local b = queue.msg
  queue.msg = nil
  queue.LostSearch()
  if not b and queue.calling ~= GetTime() then    -- nothing known to be waiting: the newest click, if the game has
    b = flight[1]                                 -- shown no sign of it yet
    if not b or b.seen or b.answered or GetTime() - b.at >= 3 then return end
    queue.press = nil
  end
  if type(b) ~= "table" then return end           -- someone else's message
  visit.lost = visit.lost + 1
  Count("dropped", 1, b.scan)
  if not InFlight(b) then return end              -- answered or given up on already
  Land(b)
  b.try.r = "dropped"
  note = "The auction house dropped your click for " .. b.name .. "; click again."
  Kick()
end

local function OnBlocked(who, fn)
  local b = flight[#flight]
  if not (b and ns.Usable(who) and who == ADDON) then return end
  Land(b)
  b.try.r = "blocked: " .. tostring(fn)
  Count("blocked")
  note = "The game blocked the buy. Please report it: " .. tostring(fn)
  Kick()
end

----------------------------------------------------------------------------------------------
-- The panel
----------------------------------------------------------------------------------------------
-- The colour code of an item's quality ("|cff1eff00" for green), as bags show it. A quality never changes,
-- so each item is asked once; nil until the game has the item's info (the row keeps its old colour till then).
local qualityHex = {}
local function QualityHex(q)
  local hex
  pcall(function() hex = select(4, C_Item.GetItemQualityColor(q)) end)
  return hex and ("|c" .. hex) or nil
end
local function ItemHex(id)
  local hex = qualityHex[id]
  if hex then return hex end
  local _, _, q = C_Item.GetItemInfo(id)
  hex = q and QualityHex(q)
  qualityHex[id] = hex
  return hex
end

-- How far a price is from its limit, for the last column; and whether it is over it.
function other.Gap(price, lim)
  local d = math.floor(math.abs(lim - price) + 0.5)
  if d == 0 then return "at the limit", price > lim end
  return Short(d) .. (price > lim and " over" or " under"), price > lim
end
-- What a row shows (1.1.10): its name on the left, and right-aligned the cheapest price and how far that is from the limit, or a short
-- word instead (say). full: all of it in one line, for the mouse. grey: over its limit, nothing to buy at that price.
function other.Columns(r, name, hex, price, gap, color)
  color = r.grey and "|cff909090" or color
  r.label = (r.grey and "|cff909090" or hex) .. name .. "|r" .. (r.n and r.n > 1 and " " .. color .. "x" .. r.n .. "|r" or "")
  r.price = price and color .. Short(price) .. "|r" or nil
  r.say = gap and color .. gap .. "|r" or nil
  return r
end
-- One row of the list. p = { n, low } from the listings (nil when none is under the limit).
-- Returns the full text, its group (0 under the limit, 1 over it, 2 not answered yet, 3 nothing to buy) and
-- where it sorts within the group (cheapest first). The name is in its quality colour; the rest of the
-- line keeps the colour of its group (green under the limit, grey nothing to buy).
local function RowText(id, p)
  local f, lim, why = found[id], Limit(id)
  local hex, name = ItemHex(id), NameOf(id)
  local function Named(fallback) return (hex or fallback) .. name .. "|r" end
  if p and p.low > lim then                       -- its limit fell since the search: a click on it skips it
    return string.format(lim == 0 and why == "no prices" and "%s  cheapest %s, a material has no price yet" or "%s  cheapest %s, limit %s",
      Named("|cffc0c0c0"), Short(p.low), Short(lim)), 0, p.low
  end
  if p then
    return string.format("%s  |cff40ff40%d under %s, from %s|r", Named("|cff40ff40"), p.n, Short(lim), Short(p.low)), 0, p.low
  end
  if not f and S().noSearch then                  -- nothing is asked: its limit, for buying in the window yourself
    return Named("|cff909090") .. (lim and lim > 0 and "  |cff909090limit " .. Short(lim) .. "|r" or ""), 2, 0
  end
  if not f then return Named("|cff909090") .. "  |cff909090...|r", 2, 0 end
  if f.failed then return Named("|cff909090") .. "  |cff909090no answer|r", 3, 0 end
  if f.listed == 0 or not f.cheapest then return Named("|cff909090") .. "  |cff909090none listed|r", 3, 0 end
  local u = Unanswered(id)
  if u then
    return string.format("%s  from %s, no answer: look again", Named("|cffc0c0c0"), Short(u.price)), 1, u.price
  end
  if lim and f.cheapest <= lim and not (sweeping and other.Coming(id)) then  -- there were some: bought, skipped or gone since
    return string.format("%s  |cff909090none left under %s|r", Named("|cff909090"), Short(lim)), 3, 0
  end
  if lim == 0 and why == "no prices" then
    return string.format("%s  |cff909090cheapest %s, a material has no price yet|r", Named("|cff909090"), Short(f.cheapest)), 1, f.cheapest
  end
  return string.format("%s  cheapest %s, limit %s", Named("|cffc0c0c0"), Short(f.cheapest), Short(lim)), 1, f.cheapest
end

-- The same row in columns. The cases are those of RowText, in its order.
function other.ItemRow(r, p)
  local id, f = r.what, found[r.what]
  local lim, why = Limit(id)
  lim = lim or 0
  local GREY, WHITE, name, hex = "|cff909090", "|cffffffff", r.name, ItemHex(id)
  local none = lim == 0 and why == "no prices"
  if p then
    local gap, over = other.Gap(p.low, lim)
    r.n, r.grey = p.n, over
    return other.Columns(r, name, hex or "|cff40ff40", p.low, none and "no limit yet" or gap, "|cff40ff40")
  end
  hex = hex or GREY
  if not f then return other.Columns(r, name, hex, nil, not S().noSearch and "..." or lim > 0 and "limit " .. Short(lim) or nil, GREY) end
  if f.failed then return other.Columns(r, name, hex, nil, "no answer", GREY) end
  if f.listed == 0 or not f.cheapest then return other.Columns(r, name, hex, nil, "none listed", GREY) end
  local u = Unanswered(id)
  if u then return other.Columns(r, name, hex, u.price, "no answer", WHITE) end
  if f.cheapest <= lim and not (sweeping and other.Coming(id)) then
    return other.Columns(r, name, hex, nil, "none left under " .. Short(lim), GREY)
  end
  if none then return other.Columns(r, name, hex, f.cheapest, "no limit yet", GREY) end
  local gap, over = other.Gap(f.cheapest, lim)
  r.grey = over
  return other.Columns(r, name, hex, f.cheapest, gap, WHITE)
end

-- A row's icon: the item's own, or a question mark for "Other greens". Greyed when there is nothing to buy.
local WIDE_ICON = 134400
local function SetRowIcon(row, what, dim)
  local tex = what == "wide" and WIDE_ICON or (C_Item.GetItemIconByID and C_Item.GetItemIconByID(what)) or WIDE_ICON
  if row.iconTex ~= tex then row.iconTex = tex; row.icon:SetTexture(tex) end
  if row.iconDim ~= dim then row.iconDim = dim; row.icon:SetDesaturated(dim); row.icon:SetAlpha(dim and 0.6 or 1) end
end

-- For the statistics window (1.1.11; before, a line on the panel): what a bracket's disenchants of the last 7 days made, at the materials' prices now, for
-- those whose cost is known. Kept for each bracket; the log is gone through only when it changes, or its oldest one
-- turns 7 days old; the prices are today's each time.
local weeks = {}                                  -- [lowest level of the bracket]
local function Week(def)
  local week, gen, now = weeks[def.lo], ns.AggGen and ns.AggGen(), time()
  if week and week.gen == gen and now <= week.good then return week end
  week = { lo = def.lo, gen = gen, good = math.huge, logged = 0, n = 0, paid = 0, mats = {} }
  weeks[def.lo] = week
  local entries = ns.DB().entries or {}
  for i = #entries, 1, -1 do
    local e = entries[i]
    local t = e.t or 0
    if t < now - WEEK - 3600 then break end       -- in time order (an hour's margin if the clock was moved back)
    if t >= now - WEEK and e.ilvl and e.ilvl >= def.lo and e.ilvl <= def.hi then
      local got = ns.Got(e)
      if next(got) then
        week.logged = week.logged + 1
        week.good = math.min(week.good, t + WEEK)
        if e.paid then
          week.n, week.paid = week.n + 1, week.paid + e.paid
          for id, n in pairs(got) do week.mats[id] = (week.mats[id] or 0) + n end
        end
      end
    end
  end
  return week
end
local function ProfitText(def)
  def = def or Def()
  local w, label = Week(def), def.label
  if w.logged == 0 then
    for key in pairs(ns.Agg()) do
      if key:match("^(%d+):") == tostring(w.lo) then return label .. ": no disenchants in the last 7 days." end
    end
    return label .. ": no disenchants yet."
  end
  local head = string.format("%s: %d disenchant%s in 7 days", label, w.logged, w.logged == 1 and "" or "s")
  if w.n == 0 then return head .. ", none with a known cost." end
  if w.n < w.logged then head = head .. string.format(" (cost known for %d)", w.n) end
  local value, missing = ns.ValueOf(w.mats)
  if missing or value <= 0 then return head .. "; not all its materials have a price yet." end
  local each = (value - w.paid) / w.n
  return string.format("%s, |c%s%s%s|r each at today's prices%s", head, each >= 0 and "ff40ff40+" or "ffff6060-", "",
    Short(math.abs(each)), w.n < LIMIT_LOGS and "; too few to judge." or ".")
end

-- One line for each bracket with disenchants in the last 7 days.
function ns.WeekTexts()
  local list = {}
  for _, def in ipairs(BRACKETS) do if Week(def).logged > 0 then list[#list + 1] = ProfitText(def) end end
  return list
end

-- Money to the copper, also over 1g (Short leaves the copper out there, and the lines wouldn't add up).
function other.Exact(c)
  c = math.floor(c + 0.5)
  if c < 10000 then return Short(c) end
  return string.format("%dg %ds %dc", math.floor(c / 10000), math.floor(c / 100) % 100, c % 100)
end
-- The steps from the reagents to the limit, in whole copper (1.1.12): total - cut - profit = v.now exactly, and adds (by reagent) make total
-- exactly: what rounding leaves over, a copper or two, goes to the one that adds the most.
function other.Steps(v)
  if v.steps then return v.steps end              -- (v lives for one frame)
  local total, adds, sum, top = math.floor(v.worth + 0.5), {}, 0, nil
  for id, amount in pairs(v.mats) do
    adds[id] = math.floor(amount * v.prices[id] + 0.5)
    sum = sum + adds[id]
    if not top or adds[id] > adds[top] or adds[id] == adds[top] and id < top then top = id end
  end
  adds[top] = adds[top] + total - sum
  local cut = total - math.floor(v.worth * ns.AH_CUT + 0.5)
  v.steps = { total = total, cut = cut, profit = total - cut - v.now, adds = adds }
  return v.steps
end
-- Where the amounts come from, for the mouse.
function other.Source(v)
  if v.src == "logs" then return "your own " .. v.n .. " disenchants" end
  return v.src == "disenchantry" and "Disenchantry's " .. v.n .. " samples" or "the standard odds"
end

-- What decides a limit, in words.
function other.Decides(why, kind) return why == "most" and "your maximum for " .. kind or "the lower of the two" end
-- The weapons' own limit at this level: the amount, or why there is none; second: what decides it.
function other.Weapons()
  local lim, why = TypicalLimit(2)
  if lim then return Short(lim), why end
  if why or Def().lo ~= HOME then return "no limit yet" end
  return Short(math.min(WEAPON_LIMIT, Ceiling(true)))
end
-- The limits in one line with the sums, for the chat. For the panel (1.1.11): the armor's sum { lim, why, v }, and the rest for the mouse.
-- A missing price: only the line, in both. brief: without the texts (a redraw needs them only while the mouse is on the sum).
function other.Limits(brief)
  local armor, why, v = TypicalLimit(4)
  local owed = other.OwedName()
  if owed then return "No price for " .. owed .. ": the auction house didn't answer. What needs it isn't offered." end
  if not armor and Def().lo ~= HOME then
    return "Not every material of " .. Def().label .. " has a price yet: nothing is offered until they do."
  end
  if not armor then
    return string.format("No material prices yet: up to %s for armor, %s for weapons until there are.",
      Short(math.min(ARMOR_LIMIT, Ceiling(false))), (other.Weapons()))
  end
  if brief then return nil, { lim = armor, why = why, v = v } end
  local set, def = Br()
  local also = set.wide and string.format(" Also any green %s.", def.label) or ""
  local function sums(t)
    local s, E = other.Steps(t), other.Exact
    return string.format("%s at today's prices - %s cut - %s profit = %s; %s at 3-day prices after the cut", E(s.total), E(s.cut), E(s.profit), E(t.now), E(t.avg))
  end
  local wlim, wwhy, wv = TypicalLimit(2)
  local weapons = wlim and string.format("Weapons: %s, %s (reagents: %s).", Short(wlim), other.Decides(wwhy, "weapons"), sums(wv))
    or "Weapons: " .. other.Weapons() .. "."
  return string.format("Most to pay for armor: %s, %s (reagents: %s). %s%s", Short(armor), other.Decides(why, "armor"), sums(v), weapons, also),
    { lim = armor, why = why, v = v },
    "For green armor with an Arcane Salvager down. How much of each reagent one item gives: from " .. other.Source(v) .. ". " .. weapons .. also
end
-- The same for the board's Buy panel tab; nil without prices.
function ns.LimitsNow()
  local lim, why, v = TypicalLimit(4)
  if not lim then return nil end
  local weapon, wwhy = other.Weapons()
  return string.format("Right now: |cffffffff%s|r for armor%s, |cffffffff%s|r for weapons%s. Armor's reagents: %s at today's prices, after the cut and your 10%%; %s at 3-day prices, after the cut.",
    Short(lim), why == "most" and " (your maximum)" or "", weapon, wwhy == "most" and " (your maximum)" or "", Short(v.now), Short(v.avg))
end
local function LimitsText() return (other.Limits()) end

-- The materials the chosen bracket's items can give, the likeliest from armor first: its list's items and, with "any
-- green" on, armor and weapons alike (weapons of 26-30 give another essence). From the standard odds, not your logs, so
-- a rare shard isn't missing. An item the game hasn't loaded counts as a green of the bracket, as in Limit.
function other.Materials()
  local set, def = Br()
  local rank, list = {}, {}
  local function add(ilvl, q, class)
    for id, amount in pairs(ns.Expected(ilvl, q, class, false, math.huge) or {}) do
      if not rank[id] then list[#list + 1] = id end
      rank[id] = math.max(rank[id] or 0, amount + (class == 4 and 100 or 0))
    end
  end
  for id, item in pairs(set.items) do
    local _, _, q, ilvl, _, _, _, _, _, _, _, class = GetItemInfo(id)
    if not ilvl then
      local _, _, _, _, _, classID = GetItemInfoInstant(id)
      q, ilvl, class = 2, def.lo + 2, classID or (item.weapon and 2 or 4)
    end
    if ilvl >= def.lo and ilvl <= def.hi then add(ilvl, q, class) end
  end
  if set.wide then add(def.lo + 2, 2, 2) end
  if set.wide or #list == 0 then add(def.lo + 2, 2, 4) end
  table.sort(list, function(a, b) if rank[a] ~= rank[b] then return rank[a] > rank[b] end return a < b end)
  return list
end

-- What each adds to the sum for green armor, under the buy button (1.1.12; before, only its price): amount x price now = what it adds, and
-- their total, the sum's first line. Without a sum: the price. v: MostFor's table of that sum.
function other.PaintMats(v)
  local list, seen, s = other.Materials(), {}, v and other.Steps(v)
  if v then                                       -- a reagent from your own log that the odds don't know belongs to the sum too: before one that doesn't
    local first, odd, rest = {}, {}, {}
    for _, id in ipairs(list) do seen[id] = true; table.insert(v.mats[id] and first or rest, id) end
    for id in pairs(v.mats) do if not seen[id] then odd[#odd + 1] = id end end
    table.sort(odd, function(a, b) if s.adds[a] ~= s.adds[b] then return s.adds[a] > s.adds[b] end return a < b end)
    for _, more in ipairs({ odd, rest }) do for _, id in ipairs(more) do first[#first + 1] = id end end
    list = first
  end
  panel.mat = {}
  for i, row in ipairs(panel.mats) do
    local id = list[i]
    row.id = id
    if id then
      panel.mat[id] = true
      SetRowIcon(row, id, false)
      row.name:SetText((ItemHex(id) or "|cffc0c0c0") .. ns.ItemName(id) .. "|r")
      local amount = v and v.mats[id]
      local now = amount and v.prices[id] or TwoPrices(id)
      row.amount, row.from = amount, amount and other.Source(v)
      if amount then                              -- three decimals under 1: with two, 0.05 x 1g 12s is far from what it adds
        row.price:SetText(string.format(amount < 1 and "|cffc0c0c0%.3f x %s =|r %s" or "|cffc0c0c0%.2f x %s =|r %s", amount, other.Exact(v.prices[id]), other.Exact(s.adds[id])))
      else
        row.price:SetText(now and Short(now) .. (v and " |cff909090(not in this sum)|r" or "") or "|cff909090no price yet|r")
      end
    end
    row:SetShown(id ~= nil)
  end
  local total, under = panel.total, panel.mats[math.max(math.min(#list, other.MATS), 1)]
  for _, t in ipairs({ total.label, total.amount }) do t:SetShown(v ~= nil) end
  if v then
    total.label:SetPoint("TOPLEFT", under, "BOTTOMLEFT", 15, -2)
    total.amount:SetPoint("TOPRIGHT", under, "BOTTOMRIGHT", 0, -2)
    total.amount:SetText(other.Exact(s.total))
    local n, rest = 0, 0                          -- more than there are rows for: told here, so the rows still add up
    for i = other.MATS + 1, #list do local adds = s.adds[list[i]]; if adds then n, rest = n + 1, rest + adds end end
    total.label:SetText("One item's reagents" .. (n > 0 and string.format(" (with %d more: %s)", n, other.Exact(rest)) or ""))
  end
end

-- How the most to pay comes about, step by step (1.1.12), over the list. Without a price: the line that says so, in its place.
function other.PaintSum()
  local over = GameTooltip:IsOwned(panel.why)
  local long, sum, tip = other.Limits(not over)
  panel.limits:SetText(sum and "" or long)
  panel.reason = tip
  if over and panel.why.tip ~= tip then other.WhyTip() end
  for _, line in ipairs(panel.sum) do line.label:SetShown(sum ~= nil); line.amount:SetShown(sum ~= nil) end
  panel.decides:SetShown(sum ~= nil)
  panel.armorLimit = sum and sum.lim
  if sum then
    local s, E = other.Steps(sum.v), other.Exact
    for i, text in ipairs({ E(s.total), "-" .. E(s.cut), "-" .. E(s.profit), E(sum.v.now), E(sum.v.avg), E(sum.lim) }) do panel.sum[i].amount:SetText(text) end
    panel.decides:SetText("(" .. other.Decides(sum.why, "armor") .. ")")
  end
  other.PaintOthers()
  return sum and sum.v
end
-- The small line under it: the weapons' limit, and on the right the marked item's when it is neither (your own limit for it, or a blue).
function other.PaintOthers()
  local id, mark = other.named, nil
  panel.othersFor = id
  if not panel.armorLimit then panel.weapons:SetText(""); panel.marked:SetText("") return end
  local text, why = other.Weapons()
  if type(id) == "number" then
    local lim, by = Limit(id)
    local _, _, _, _, _, class = GetItemInfoInstant(id)
    if lim and Short(lim) ~= (class == 2 and text or Short(panel.armorLimit)) then
      mark = "Marked item: " .. Short(lim) .. (by == "yours" and " (own limit)" or "")
    end
  end
  panel.weapons:SetText("Weapons: " .. text .. (why == "most" and not mark and " (your maximum)" or ""))
  panel.marked:SetText(mark or "")
end

-- The list and the sum over it. This is the costly part (every item's limit is worked out from material
-- prices), so it runs at most once every REDRAW_SECS however many events arrive: other addons' scans can
-- send thousands of "item info arrived" events, and redrawing for each one stalled the game.
local function Redraw()
  if not (panel and panel:IsShown()) then return end
  local set, def = Br()
  other.PaintMats(other.PaintSum())
  local per, wide = {}, nil                       -- one pass over the listings, however many there are
  for _, l in ipairs(listings) do if not l.paid then
    local p
    if l.wide then wide = wide or { n = 0 }; p = wide
    else p = per[l.id]; if not p then p = { n = 0 }; per[l.id] = p end end
    local u = l.price / l.qty
    p.n = p.n + 1
    if not p.low or u < p.low then p.low, p.lim = u, l.wide and LimitOf(l) or l.limit end
  end end
  local rows = {}
  for id in pairs(set.items) do
    local text, order, rank = RowText(id, per[id])
    rows[#rows + 1] = other.ItemRow({ full = text, order = order, rank = rank, name = NameOf(id), what = id }, per[id])
  end
  if set.wide then                                -- one row for everything the wider scan found
    local text, order, rank
    local u, un = Unanswered("wide")
    local hex, name = QualityHex(2) or "|cff40ff40", "Other greens " .. def.label
    local greens, r = hex .. name .. "|r", { name = "~", what = "wide" }
    if wide then
      local gap, over = other.Gap(wide.low, wide.lim)
      r.n, r.grey = wide.n, over
      other.Columns(r, name, hex, wide.low, gap, "|cff40ff40")
      text, order, rank = string.format("%s  |cff40ff40%d under their value, from %s|r", greens,
        wide.n, Short(wide.low)), 0, wide.low
      if over then text = string.format("%s  cheapest %s, limit %s", greens, Short(wide.low), Short(wide.lim)) end
    elseif u then
      other.Columns(r, name, hex, u.price, "no answer", "|cffffffff")
      text, order, rank = string.format("%s  %d with no answer, from %s: look again", greens, un, Short(u.price)), 1, u.price
    elseif wideFound then
      other.Columns(r, name, hex, nil, "none under their value", "|cff909090")
      text, order, rank = string.format("%s  |cff909090none under their value (%d looked at%s)|r", greens,
        wideFound.checked, wideFound.partial and ", not all" or ""), 3, 0
    else
      other.Columns(r, name, hex, nil, not S().noSearch and "..." or nil, "|cff909090")
      text, order, rank = greens .. (S().noSearch and "" or "  |cff909090...|r"), 2, 0
    end
    r.full, r.order, r.rank = text, order, rank
    rows[#rows + 1] = r
  end
  table.sort(rows, function(a, b)
    if a.order ~= b.order then return a.order < b.order end
    if a.rank ~= b.rank then return a.rank < b.rank end
    return a.name < b.name
  end)
  panel.list = rows
  other.PaintRows()
  UpdateButton()
end

-- The row of the item the buy button names gets a gold bar and a gold tint (1.1.10). No name on the button: no row.
function other.Mark()
  for _, row in ipairs(panel.rows) do
    local on = other.named ~= nil and row.what == other.named
    if row.marked ~= on then
      row.marked = on
      row.tint:SetShown(on)
      row.bar:SetShown(on)
    end
  end
  if panel.othersFor ~= other.named then other.PaintOthers() end
end
-- The mouse on the sum: what it is for, and the weapons' sum. Nothing when a price is missing: the line says it all.
function other.WhyTip()
  panel.reason = select(3, other.Limits())
  panel.why.tip = panel.reason
  if not panel.why.tip then GameTooltip:Hide() return end
  GameTooltip:SetOwner(panel.why, "ANCHOR_TOP")
  GameTooltip:SetText(panel.why.tip, 1, 1, 1, 1, true)
  GameTooltip:Show()
end
-- The mouse on a row: what a click does, and the whole line.
function other.RowTip(row)
  local does = row.what == pick and "Back to the cheapest" or "Show in auction house"
  row.tip = does .. (row.full or "")
  GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
  GameTooltip:SetText(does)
  if row.full then GameTooltip:AddLine(row.full, 1, 1, 1, true) end
  GameTooltip:Show()
end

-- The list shows MAX_ROWS rows, so the buy button never moves; the mouse wheel goes through a longer one.
function other.PaintRows()
  local rows = panel.list or {}
  local most = math.max(#rows - MAX_ROWS, 0)
  local from = math.min(panel.from or 0, most)
  panel.from = from
  for i = 1, MAX_ROWS do
    local r, row = rows[from + i], panel.rows[i]
    row.what, row.full = r and r.what, r and r.full
    if r then
      row.name:SetText((r.what == pick and "|cffffd100>|r " or "") .. r.label)
      row.price:SetText(r.price or "")
      row.say:SetText(r.say or "")
      local edge = r.price and row.price or r.say and row.say or row      -- the name gets all the room that is left
      if row.edge ~= edge then
        row.edge = edge
        row.name:SetPoint("RIGHT", edge, edge == row and "RIGHT" or "LEFT", edge == row and -2 or -6, 0)
      end
      SetRowIcon(row, r.what, r.order >= 2 or r.grey or false)
    end
    row:SetShown(r ~= nil)
    if r and GameTooltip:IsOwned(row) and row:IsMouseOver() and row.tip ~= (r.what == pick and "Back to the cheapest" or "Show in auction house") .. r.full then other.RowTip(row) end
  end
  other.Mark()
  panel.more:SetText(most > 0 and string.format("%d-%d of %d: scroll for the rest", from + 1, from + MAX_ROWS, #rows) or "")
  panel.thumb:SetShown(most > 0)
  if most > 0 then
    local room = MAX_ROWS * 14
    local h = math.max(room * MAX_ROWS / #rows, 14)
    panel.thumb:SetHeight(h)
    panel.thumb:SetPoint("TOPRIGHT", -4, panel.rowsTop - (room - h) * from / most)
  end
end

-- Something changed: the button now (it must always name what a click would buy), the list shortly.
local redrawPending
local SafeRedraw = ns.Safe(function() redrawPending = nil; Redraw() end, "buy redraw")
Update = function()
  if not (panel and panel:IsShown()) then return end
  UpdateButton()
  if redrawPending then return end
  redrawPending = true
  C_Timer.After(REDRAW_SECS, SafeRedraw)
end

-- The buy button and the lines under it: cheap enough to redo whenever the auction house stirs.
-- After each purchase the game and other addons send a few searches of their own, so for two or three
-- seconds the auction house flips between busy and ready. The button keeps its item and price through
-- that and only greys out; it names the reason only if a wait lasts LONG_WAIT seconds.
local waitFrom
local timers = {}
local function UpdateLater(which, secs)          -- one pending redraw per reason, so none blocks another
  if timers[which] then return end
  timers[which] = true
  C_Timer.After(secs, ns.Safe(function() timers[which] = nil; UpdateButton() end))
end

-- The bracket buttons: the chosen one lit, in white with a gold bar under it (the one waited for, while
-- purchases land). Repainted only when that changes.
function other.Chosen() return S().noSearch and 0 or Def().lo end          -- the button that is lit: a level, or 0
function ns.LightLevel(btn, lo)                  -- also for the board's level buttons
  local on = btn.lo == lo
  btn:SetText((on and "|cffffffff" or "|cffb09040") .. ns.LevelName(btn.lo) .. "|r")
  btn.bar:SetShown(on)
  if on then btn:LockHighlight() else btn:UnlockHighlight() end
end
local function PaintBrackets()
  local lo = nextBr or other.Chosen()
  if panel.lit == lo then return end
  panel.lit = lo
  for _, btn in ipairs(panel.brackets) do ns.LightLevel(btn, lo) end
  ns.LightLevel(panel.noSearch, lo)
end

-- A steady look while you buy (1.1.9). Each purchase switches the button off and on again within a second, sometimes twice, and the game
-- paints it grey and red each time: a flicker. It is still off at exactly the same moments (no click counts then); only its look stays,
-- with the next item's name and price on it: CALM seconds after a click, and BRIEF seconds of any wait in the FEW seconds after one.
-- A longer wait greys it out and says why, as before, and then it stays grey until it is really on again. Not while your click made it look
-- an item up again: that one you wait for.
other.CALM, other.BRIEF, other.FEW = 1.8, 0.7, 5
function other.Calm(l)                            -- how much longer it may look ready; nil: show it as it is
  local b, now = lastTry, GetTime()
  if not (b and l) or b.visit ~= visit.id or b.grey or now - b.at >= other.FEW then return nil end
  if other.wanted == l.auctionID or current and current.look then return nil end
  if other.Gold() < l.price + (Locked() and flight[1].price or 0) then return nil end
  local till = b.at + other.CALM
  if waitFrom and not Locked() then till = math.max(till, waitFrom + other.BRIEF) end
  if till <= now then b.grey = true return nil end
  return till - now
end
function other.Art(art)
  art = "Interface\\Buttons\\UI-Panel-Button-" .. art
  for _, part in ipairs({ "Left", "Middle", "Right" }) do if type(buyBtn[part]) == "table" then buyBtn[part]:SetTexture(art) end end
end
function other.Dress(calm)
  local over = calm and buyBtn.over or false
  buyBtn.calm = calm or false
  buyBtn:SetDisabledFontObject(not calm and "GameFontDisable" or over and "GameFontHighlight" or "GameFontNormal")
  other.Art(calm and "Up" or "Disabled")
  buyBtn.glow:SetShown(over)
end
-- Nothing to buy: the button is on (a click looks again) but grey (1.1.10). The game paints a button that is on red again when it is
-- pressed, let go or shown, so it is painted after each of those too.
function other.Idle(on)
  if on then other.Art("Disabled") elseif buyBtn.idle then other.Art("Up") end
  buyBtn.idle = on or false
end
function other.Hover()                            -- its label: only while a click does something, or is about to
  local tip = buyBtn.over and (buyBtn:IsEnabled() or buyBtn.calm) and (other.paused and "Carry on searching" or "Left: buy. Right: skip.") or nil
  local mine = GameTooltip:IsOwned(buyBtn)
  if tip and not (mine and buyBtn.tip == tip) then
    GameTooltip:SetOwner(buyBtn, "ANCHOR_TOP")
    GameTooltip:SetText(tip)
    GameTooltip:Show()
  elseif mine and not tip then
    GameTooltip:Hide()
  end
  buyBtn.tip = tip
end

UpdateButton = function()
  shown = nil                                     -- until the button names one, no click buys anything
  if not (panel and panel:IsShown()) then return end
  PaintBrackets()
  local l = Offer()
  local early = sweeping and other.Early()
  local wait, named, nothing                      -- named: the listing in the button's text; nothing: there is nothing to buy
  if nextBr then
    buyBtn:SetText(string.format("Switching to %s after this purchase", ns.LevelName(nextBr)))
    buyBtn:Disable()
  elseif Locked() then
    buyBtn:SetText("Buying " .. flight[1].name .. "...")
    buyBtn:Disable()
    named = flight[1].listing
  elseif other.paused then
    buyBtn:SetText(string.format("Paused, %d to go: click to carry on", #jobs + (current and 1 or 0)))
    buyBtn:Enable()
  elseif sweeping and not early then
    buyBtn:SetText(string.format("Searching the list... (%d of %d)", math.max(math.min(scanTotal - #jobs, scanTotal), 1), scanTotal))
    buyBtn:Disable()
  elseif l then
    named = l
    local gold, owed = other.Gold()
    if gold < l.price then
      if owed > 0 then UpdateLater("owed", other.OWED + 0.02) end
      buyBtn:SetText("Not enough gold: " .. l.name .. " " .. Short(l.price))
      buyBtn:Disable()
    else
      if current or not (Ready() or other.Keeps()) or (other.paidAt and GetTime() - other.paidAt < other.ANSWER and not other.Keeps()) then
        wait = "Waiting for the auction house..."
      end
      if wait then
        waitFrom = waitFrom or GetTime()
        local waited = GetTime() - waitFrom
        if waited < LONG_WAIT then UpdateLater("long", LONG_WAIT - waited + 0.02) end
        buyBtn:SetText(waited >= LONG_WAIT and wait or ("Buy " .. l.name .. "  " .. Short(l.price)))
        if waited >= LONG_WAIT then named = nil end
        buyBtn:Disable()
      else
        buyBtn:SetText("Buy " .. l.name .. "  " .. Short(l.price))
        buyBtn:Enable()
        shown = l
        if scan and not scan.first then scan.first = math.floor((GetTime() - scan.at) * 100 + 0.5) / 100 end   -- seconds to a button you can press
        local b = lastTry                         -- kept with the last click: how long until the button was back
        if b and not b.try.rdy and b.visit == visit.id and not InFlight(b) then
          b.try.rdy = math.floor((GetTime() - b.at) * 100 + 0.5) / 100
        end
      end
    end
  elseif S().noSearch then
    buyBtn:SetText("No search: click a level to search")
    buyBtn:Disable()
  else
    buyBtn:SetText("Nothing under your limits: look again")
    buyBtn:Enable()
    nothing = true
  end
  if not wait then waitFrom = nil end
  if buyBtn:IsEnabled() then
    buyBtn.calm = false
    buyBtn.glow:Hide()
    other.Idle(nothing)
    if lastTry then lastTry.grey = nil end
  else
    local calm = (wait or Locked()) and not nextBr and not other.paused and (not sweeping or early) and other.Calm(l)
    if calm then
      buyBtn:SetText("Buy " .. l.name .. "  " .. Short(l.price))
      named = l
      UpdateLater("calm", calm + 0.02)
    end
    buyBtn.idle = false
    other.Dress(calm and true or false)
  end
  other.named = named and (named.wide and "wide" or named.id) or nil
  other.Mark()
  other.Hover()
  local top
  if other.paused then
    top = "The search is paused while you shop. "
  elseif sweeping and other.ask.q then
    top = "The search waits for your answer in the auction house window. "
  elseif early then
    top = string.format(pick and Picked(early) and "The cheapest of your row. Click it again for all rows. %d more to look up. "
      or "The cheapest of all. Still to look up: %d more under the limits. ", #jobs + (current and 1 or 0))
  elseif sweeping then
    top = #listings > 0 and string.format("Searching your list: %d under the limits so far. ", #listings)
      or "Searching your list, then the cheapest is offered. "
  else
    local left = 0
    for _, x in ipairs(listings) do if not x.inflight then left = left + 1 end end
    top = (l and l.margin and l.margin > 0 and string.format("%s under its limit. ", Short(l.margin)) or "")
      .. (left > 1 and string.format("%d more under the limits. ", left - 1) or "")
      .. (pick and l and "Click it again for all rows. " or "")
  end
  panel.footer:SetText(top .. (visit.n > 0 and string.format("This visit: %d bought for %s.", visit.n, Short(visit.spent)) or "")
    .. (note and ("\n" .. note) or ""))
end

local function LoadNames()                       -- the list's names, for the rows and the searches
  if not C_Item.RequestLoadItemDataByID then return end
  for id in pairs(Br().items) do C_Item.RequestLoadItemDataByID(id) end
end

-- Choosing a bracket. Everything of the old one goes: its listings, its searches still to send, the row
-- picked. A search already sent is waited for, then dropped (see Stale). With purchases on their way it waits for
-- them, so no search can disturb them and nothing more is bought meanwhile.
local waitShow                                   -- an item to show once the mouse leaves the auction lists
function other.Choose(lo)                         -- "No search" keeps the level, for its list and limits
  if lo == 0 then S().noSearch = true else S().bracket, S().noSearch = lo, nil end
end
local function Switch(lo)
  nextBr = nil
  if lo == other.Chosen() then return end
  for _, l in ipairs(listings) do lately[l.auctionID] = l end  -- bought in the window a moment ago: still counts
  wipe(jobs); wipe(listings); wipe(found); wipe(unanswered)
  if current then current.dead = true end
  other.Choose(lo)
  pick, held, wideFound, shown, waitShow = nil, nil, nil, nil, nil
  other.paused = nil
  if panel then panel.from = 0 end
  LoadNames()
  if ahOpen then
    local kept = note                             -- "Bought X", if that is what let the switch go; not "click again"
    if kept and not (kept:find("^Bought ") or kept:find("^Paid ") or kept:find("^The game blocked")) then kept = nil end
    if lo == 0 then                               -- "No search": what was still to come is off
      scanTotal, sweeping = 0, nil
      other.CoverSoon()
    else
      StartScan()
    end
    note = kept
  end
  Redraw()
  if ns.RefreshBoard then ns.RefreshBoard() end
end
local function ChooseBracket(lo)
  if lo ~= 0 and not BY_LO[lo] then return end
  ns.Tape("C", "bracket", lo)
  if #flight > 0 and lo ~= other.Chosen() then
    nextBr = lo
    note = nil
    Update()
  else
    local waited = nextBr
    note = nil
    Switch(lo)
    if waited then Update() end
  end
end

-- Something changed: send whatever is next, and show it.
Kick = function()
  if nextBr and #flight == 0 then Switch(nextBr) end
  Pump()
  Update()
end

-- Opens one version of an item in the auction house's own window (its "buy" page, every auction of it).
-- The same thing a click on a search result does there; when that page already shows another item, its
-- list is asked for the new one. False if the window isn't there to do it.
local function ShowAfterMouse()
  if not waitShow then return end
  if not ahOpen then waitShow = nil return end
  if MouseOnAHList() then C_Timer.After(0.2, ns.Safe(ShowAfterMouse)) return end
  local key = waitShow
  waitShow = nil
  pcall(ShowInAuctionHouse, key)
end

-- A reagent (key.mat) is sold by the piece, on the window's other page: the amount and the Buy button stand ready there.
function other.ShowMat(ah, modes, contexts, id)
  local page, key = ah.CommoditiesBuyFrame, C_AuctionHouse.MakeItemKey(id)
  local info = C_AuctionHouse.GetItemKeyInfo(key)                      -- nil: not loaded yet
  if info and not info.isCommodity then return ShowInAuctionHouse(key) end
  if not (page and page.SetItemIDAndPrice and modes.CommoditiesBuy) then return false end
  local already = ah.GetDisplayMode and ah:GetDisplayMode() == modes.CommoditiesBuy
  page:SetItemIDAndPrice(id, ns.UnitPrice(id) or 0)
  local star = page.BuyDisplay and page.BuyDisplay.ItemDisplay and page.BuyDisplay.ItemDisplay.FavoriteButton
  if star and star.SetItemKey then star:SetItemKey(key) end
  ah:SetDisplayMode(modes.CommoditiesBuy)        -- showing the page searches the reagent by itself
  if already and ah.RefreshSearchResults and contexts and contexts.BuyCommodities then
    ah:RefreshSearchResults(contexts.BuyCommodities, key)
  end
  return true
end

function ShowInAuctionHouse(key)
  local ah, modes, contexts = _G["AuctionHouseFrame"], _G["AuctionHouseFrameDisplayMode"], _G["AuctionHouseSearchContext"]
  if not (key and ah and ah:IsShown() and ah.ItemBuyFrame and ah.SetDisplayMode and modes and modes.ItemBuy) then
    return false
  end
  if MouseOnAHList() then                        -- not under the mouse: shown once it leaves the list
    local loop = waitShow == nil
    waitShow = key                               -- the last row clicked wins
    Count("mouseWaits")
    if loop then C_Timer.After(0.2, ns.Safe(ShowAfterMouse)) end
    return true
  end
  other.hand = GetTime()                         -- the search the page makes is yours
  if key.mat then return other.ShowMat(ah, modes, contexts, key.itemID) end
  local already = ah.GetDisplayMode and ah:GetDisplayMode() == modes.ItemBuy
  ah.ItemBuyFrame:SetItemKey(key)
  ah:SetDisplayMode(modes.ItemBuy)               -- showing the page searches the item by itself
  if already and ah.RefreshSearchResults and contexts and contexts.BuyItems then
    ah:RefreshSearchResults(contexts.BuyItems, key)
  end
  return true
end

-- A row was clicked: that item's cheapest goes on the button (until none is left, or the row is clicked
-- again), and the auction house window shows all of its auctions.
local function PickRow(what)
  if not (what and ahOpen) then return end
  ns.Tape("C", "pick", what)
  if pick == what then                            -- again: back to the cheapest of all
    pick, note = nil, "Back to the cheapest of all."
    Update()
    return
  end
  local first
  for _, l in ipairs(listings) do
    if (what == "wide" and l.wide) or (what ~= "wide" and not l.wide and l.id == what) then first = l break end
  end
  local name = what == "wide" and "Other greens" or NameOf(what)
  local u = not first and Unanswered(what) or nil
  local short                                     -- the note when the window has something to add to it
  if first then
    pick, note = what, nil
  elseif u then                                   -- the window's search may get the answer the panel's didn't
    note = "No answer for " .. tostring(u.name) .. ": asking again in the auction house window."
    short = "No answer for " .. tostring(u.name) .. "."
  elseif S().noSearch and not found[what] then    -- nothing was asked, so nothing is known of it
    note = what == "wide" and "No search is on. Click a level to search it."
      or name .. " opens in the auction window. The button gets it if it's under its limit."
    short = "No search is on for " .. name .. "."
  elseif what ~= "wide" then
    local f = found[what]
    note = "No " .. name .. " under its limit" .. (f and f.cheapest and (" (cheapest " .. Short(f.cheapest) .. ")") or "")
      .. "; the button stays as it was."
    short = name .. ": nothing under its limit."
  else
    note = "No other greens under their value right now."
  end
  local key = first and first.key or u and u.key or (what ~= "wide" and ((found[what] and found[what].key)
    or { itemID = what, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }))  -- never listed: the plain item
  if key and #flight > 0 then
    -- Showing it searches the item, and a search while a purchase is on its way can make the server fail that
    -- purchase ("Internal auction error"): the window waits until they land.
    held = key
    note = (short and (short .. " It opens") or "The auction house window shows it") .. " once the purchase goes through."
    Count("rowHeld")
  else
    held = nil
    local ok, opened = pcall(ShowInAuctionHouse, key)
    if key and not (ok and opened) then
      note = (short and (short .. " The") or "The auction house") .. " window couldn't show it: open its Buy tab."
    end
  end
  Count("rowClicks")
  Update()
end

-- A reagent under the button was clicked: the auction house window opens on it.
function other.PickMat(id)
  if not (id and ahOpen) then return end
  ns.Tape("C", "mat", id)
  local key = { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0, mat = true }
  held, note = nil, nil
  if #flight > 0 then                             -- as in PickRow: no search while a purchase is on its way
    held = key
    note = ns.ItemName(id) .. " opens once the purchase goes through."
  else
    local ok, opened = pcall(ShowInAuctionHouse, key)
    if not (ok and opened) then note = "The auction house window couldn't show " .. ns.ItemName(id) .. ": open its Buy tab." end
  end
  Count("matClicks")
  Update()
end

function ns.LevelBar(btn)                        -- the gold bar under a level button, shown while it is lit
  btn.bar = btn:CreateTexture(nil, "OVERLAY")
  btn.bar:SetColorTexture(1, 0.82, 0, 1)
  btn.bar:SetPoint("BOTTOMLEFT", 6, -1)
  btn.bar:SetPoint("BOTTOMRIGHT", -6, -1)
  btn.bar:SetHeight(2)
end
local TOP = 103                                  -- the room the bracket buttons and the sum over the list take, with what is above the list anyway
other.MATS = 4                                   -- lines for materials under the buy button: no bracket gives more
local function CreatePanel()
  panel = CreateFrame("Frame", "DisenchantTallyBuy", UIParent, "BackdropTemplate")
  -- The room they and their total take, less what the footer doesn't need: four lines of it fit under four reagents and the total.
  -- So the text over the button (its first line) and the note stay within two lines each.
  local under = (other.MATS + 1) * 14 - 10
  panel:SetSize(330, 174 + TOP + MAX_ROWS * 14 + under)
  panel:SetFrameStrata("HIGH")
  panel:SetFrameLevel(150)                        -- over the sheets on the auction lists (other.NewSheet)
  ns.StyleWindow(panel)
  panel:SetMovable(true)
  panel:SetClampedToScreen(true)
  panel:EnableMouse(true)
  panel:RegisterForDrag("LeftButton")
  panel:SetScript("OnDragStart", function(self) self:StartMoving() end)
  panel:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint()
    S().pos = { point, relPoint, x, y }
  end)

  local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  title:SetPoint("TOPLEFT", 12, -10)
  title:SetText("Buy list")
  -- How the most to pay comes about: the steps, the limit, and the other limits in small (other.PaintSum).
  local function Text(font, point, x, y)
    local t = panel:CreateFontString(nil, "OVERLAY", font)
    t:SetPoint(point, x, y)
    return t
  end
  panel.limits = Text("GameFontHighlightSmall", "TOPLEFT", 12, -53)     -- in its place when a price is missing
  panel.limits:SetWidth(306)
  panel.limits:SetJustifyH("LEFT")
  panel.sum = {}
  for i, l in ipairs({ { "One item's reagents, at today's prices", -53 }, { "Auction house cut, 5%", -67 }, { "Your profit, 10% of the rest", -81 },
      { "That leaves", -98 }, { "At 3-day prices, after the cut", -112 }, { "Most to pay", -129 } }) do
    local font = i == 6 and "GameFontNormal" or "GameFontHighlightSmall"
    panel.sum[i] = { label = Text(font, "TOPLEFT", 12, l[2]), amount = Text(font, "TOPRIGHT", -12, l[2]) }
    panel.sum[i].label:SetText(l[1])
  end
  panel.decides = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  panel.decides:SetPoint("LEFT", panel.sum[6].label, "RIGHT", 5, 0)
  panel.weapons = Text("GameFontDisableSmall", "TOPLEFT", 12, -144)
  panel.marked = Text("GameFontDisableSmall", "TOPRIGHT", -12, -144)
  -- The columns' names, their edges as the rows' own (name, price, say).
  panel.heads = { Text("GameFontDisableSmall", "TOPLEFT", 27, -160), Text("GameFontDisableSmall", "TOPRIGHT", -92, -160),
    Text("GameFontDisableSmall", "TOPRIGHT", -12, -160) }
  for i, name in ipairs({ "Item", "Price", "Over or under" }) do panel.heads[i]:SetText(name) end
  panel.why = CreateFrame("Frame", nil, panel)     -- over the sum: the mouse on it says what it is for
  panel.why:SetPoint("TOPLEFT", 12, -52)
  panel.why:SetSize(306, 106)
  panel.why:SetScript("OnEnter", function() other.WhyTip() end)
  panel.why:SetScript("OnLeave", function() GameTooltip:Hide() end)
  panel.why:SetMouseMotionEnabled(true)
  panel.why:SetMouseClickEnabled(false)            -- the panel can still be dragged by it

  panel.brackets = {}
  for i, d in ipairs(BRACKETS) do
    local btn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    btn:SetSize(44, 20)
    btn:SetPoint("TOPLEFT", 12 + (i - 1) * 47, -28)
    btn.lo = d.lo
    ns.LevelBar(btn)
    btn:SetScript("OnClick", ns.Safe(function(self) ChooseBracket(self.lo) end, "buy bracket"))
    btn:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_TOP")
      GameTooltip:SetText("Item level " .. BY_LO[self.lo].label)
      GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    panel.brackets[i] = btn
  end
  local none = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  none:SetSize(71, 20)
  none:SetPoint("TOPLEFT", 247, -28)
  none.lo = 0
  ns.LevelBar(none)
  none:SetScript("OnClick", ns.Safe(function() ChooseBracket(0) end, "buy no search"))
  none:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText("Search nothing")
    GameTooltip:Show()
  end)
  none:SetScript("OnLeave", function() GameTooltip:Hide() end)
  panel.noSearch = none

  panel.rows = {}
  for i = 1, MAX_ROWS do                          -- each row is a button: click it to pick that item
    local r = CreateFrame("Button", nil, panel)
    r:SetPoint("TOPLEFT", 10, -73 - TOP - (i - 1) * 14)
    r:SetSize(310, 14)
    r.tint = r:CreateTexture(nil, "BACKGROUND")    -- these two: the row the buy button names (other.Mark)
    r.tint:SetAllPoints()
    r.tint:SetColorTexture(1, 0.82, 0, 0.2)
    r.bar = r:CreateTexture(nil, "ARTWORK")
    r.bar:SetColorTexture(1, 0.82, 0, 1)
    r.bar:SetPoint("TOPRIGHT", r, "TOPLEFT", 0, 0)
    r.bar:SetPoint("BOTTOMRIGHT", r, "BOTTOMLEFT", 0, 0)
    r.bar:SetWidth(2)
    r.icon = r:CreateTexture(nil, "ARTWORK")       -- the item's icon, left of its name
    r.icon:SetSize(12, 12)
    r.icon:SetPoint("LEFT", 2, 0)
    r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)    -- trim the icon's built-in border, as bag icons do
    r.say = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")        -- as wide as its text, so never cut
    r.say:SetPoint("RIGHT", -2, 0)
    r.price = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.price:SetPoint("RIGHT", -82, 0)
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")       -- from the icon to the first of those (other.PaintRows)
    r.name:SetPoint("LEFT", 17, 0)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r:SetScript("OnClick", ns.Safe(function(self) PickRow(self.what) end, "buy row"))
    r:SetScript("OnEnter", function(self)
      if self.what then other.RowTip(self) end
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    panel.rows[i] = r
  end
  panel.rowsTop = -73 - TOP
  panel.thumb = panel:CreateTexture(nil, "OVERLAY")  -- where in a longer list you are
  panel.thumb:SetColorTexture(0.75, 0.6, 0.3, 0.8)
  panel.thumb:SetWidth(4)
  panel.thumb:Hide()
  panel:EnableMouseWheel(true)
  panel:SetScript("OnMouseWheel", ns.Safe(function(self, delta)
    self.from = math.max((self.from or 0) - delta * 3, 0)
    other.PaintRows()
  end, "buy scroll"))
  panel.more = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  panel.more:SetPoint("TOPLEFT", 12, -76 - TOP - MAX_ROWS * 14)
  ns.Line(panel, 12, -68 - TOP, 306)

  buyBtn = CreateFrame("Button", "DisenchantTallyBuyButton", panel, "UIPanelButtonTemplate")
  buyBtn:SetSize(306, 30)
  buyBtn:SetPoint("BOTTOMLEFT", 12, 64 + under)
  buyBtn.glow = buyBtn:CreateTexture(nil, "OVERLAY")     -- the game's own glow under the mouse, which it leaves out while the button is off
  buyBtn.glow:SetTexture("Interface\\Buttons\\UI-Panel-Button-Highlight")
  buyBtn.glow:SetTexCoord(0, 0.625, 0, 0.6875)
  buyBtn.glow:SetBlendMode("ADD")
  buyBtn.glow:SetAllPoints()
  buyBtn.glow:Hide()
  if buyBtn.SetMotionScriptsWhileDisabled then buyBtn:SetMotionScriptsWhileDisabled(true) end     -- its hover label stays too
  -- Mouse clicks and key presses both land here. Some arrive as a press and a release, some as one of
  -- the two, so each acts on whichever comes first and ignores its other half.
  buyBtn:RegisterForClicks("AnyDown", "AnyUp")
  -- However long it is held: a release after a press is always that press's (0.29.1; before, one held over 2 s bought
  -- the next listing too). They are counted, because the mouse and a key (or two keys) can be down together. A
  -- release with no press left is a key that sends only the release, and acts. If presses never got their release (the
  -- mouse let go elsewhere, the button greyed out), that many such key presses are ignored, 4 at most: never one
  -- bought too many.
  local pressed, MOST_DOWN = {}, 4                -- 4: the mouse, the two keys a binding can have, a macro's
  buyBtn:SetScript("OnClick", ns.Safe(function(_, mouse, down)
    if down then
      pressed[mouse] = math.min((pressed[mouse] or 0) + 1, MOST_DOWN)
    elseif (pressed[mouse] or 0) > 0 then
      pressed[mouse] = pressed[mouse] - 1         -- the release of a press that already acted
      return
    end
    if not (panel:IsShown() and buyBtn:IsVisible()) then return end     -- a key still reaches a closed panel: never buy (or skip) unseen
    ns.Tape("C", mouse == "RightButton" and "skip" or "buy")
    if mouse == "RightButton" then               -- skip this one without buying it
      local l = shown
      if not nextBr and not Locked() and l then
        note = "Skipped " .. l.name .. " (" .. Short(l.price) .. ")."
        Count("skipped")
        skipped[l.auctionID] = true
        DropListing(l.auctionID)
        Kick()
      end
      return
    end
    Buy()
  end))
  local function over(on)
    buyBtn.over = on
    if buyBtn.calm then other.Dress(true) end
    other.Hover()
  end
  buyBtn:SetScript("OnEnter", ns.Safe(function() over(true) end, "buy button"))
  buyBtn:SetScript("OnLeave", ns.Safe(function() over(false) end, "buy button"))
  buyBtn:SetScript("OnHide", ns.Safe(function() over(false) end, "buy button"))
  for _, what in ipairs({ "OnMouseDown", "OnMouseUp", "OnShow" }) do
    buyBtn:HookScript(what, ns.Safe(function() if buyBtn.idle and buyBtn:IsEnabled() then other.Art("Disabled") end end, "buy button"))
  end

  panel.mats = {}                                 -- the materials and their prices, between the button and the footer
  for i = 1, other.MATS do
    local r = CreateFrame("Button", nil, panel)     -- click it to open that reagent in the auction house's window
    r:SetPoint("BOTTOMLEFT", 12, 61 + under - i * 14)
    r:SetSize(306, 14)
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r:SetScript("OnClick", ns.Safe(function(self) other.PickMat(self.id) end, "buy reagent"))
    r:SetScript("OnEnter", function(self)
      if not self.id then return end
      local _, src = ns.UnitPrice(self.id)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetText("Open in auction house")
      if src then GameTooltip:AddLine("Price: " .. src, 0.8, 0.8, 0.8) end
      local _, avg = TwoPrices(self.id)
      if avg then GameTooltip:AddLine("3-day average: " .. other.Exact(avg), 0.8, 0.8, 0.8) end
      if self.amount then
        GameTooltip:AddLine(string.format("Amount: %.4f each", self.amount), 0.8, 0.8, 0.8)
        GameTooltip:AddLine("From " .. self.from, 0.8, 0.8, 0.8)
      end
      GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(12, 12)
    r.icon:SetPoint("LEFT", 0, 0)
    r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.name:SetPoint("LEFT", 15, 0)
    r.price = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.price:SetPoint("RIGHT", 0, 0)
    r.name:SetPoint("RIGHT", r.price, "LEFT", -4, 0)     -- a long sum cuts the name short instead of running into it
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    panel.mats[i] = r
  end

  panel.total = {}                                -- under the last of them (other.PaintMats)
  for _, k in ipairs({ "label", "amount" }) do panel.total[k] = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall") end

  panel.footer = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  panel.footer:SetPoint("BOTTOMLEFT", 12, 10)
  panel.footer:SetWidth(306)
  panel.footer:SetJustifyH("LEFT")

  local again = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  again:SetSize(70, 20)
  again:SetPoint("TOPRIGHT", -28, -6)
  again:SetText("Look again")
  again:SetScript("OnClick", ns.Safe(function() ns.Tape("C", "again"); StartScan() end))
  again:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText("Search again")
    GameTooltip:Show()
  end)
  again:SetScript("OnLeave", function() GameTooltip:Hide() end)

  if ns.BoardGear then ns.BoardGear(panel, "TOPRIGHT", -102, -8) end -- the button board
  local close = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
  close:SetSize(22, 22)
  close:SetPoint("TOPRIGHT", 0, 0)
  close:SetScript("OnClick", function() panel:Hide() end)
  panel:Hide()
end

local function PlacePanel()
  local pos = S().pos
  local ahFrame = _G["AuctionHouseFrame"]          -- Blizzard's auction house (loads when you first open it)
  panel:ClearAllPoints()
  if pos then
    panel:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
  elseif ahFrame and ahFrame:IsShown() then
    panel:SetPoint("TOPLEFT", ahFrame, "TOPRIGHT", 6, 0)
  else
    panel:SetPoint("RIGHT", UIParent, "RIGHT", -40, 40)
  end
end

local function ShowPanel(show)
  if not panel then CreatePanel() end
  if show == nil then show = not panel:IsShown() end
  if show then PlacePanel(); panel:Show(); Redraw() else panel:Hide() end
end

----------------------------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------------------------
-- DisenchantLog, the addon this one was made from, has the same panel. With both loaded their searches would answer each other
-- (listed items shown as not listed) and one's purchases could fail on the other's searches. So this one stays out.
local toldTwin
local function TwinLoaded()
  if not (C_AddOns and C_AddOns.IsAddOnLoaded) then return false end
  local ok, loaded = pcall(C_AddOns.IsAddOnLoaded, "DisenchantLog")
  return ok and loaded and true or false
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED",
    "AUCTION_HOUSE_BROWSE_FAILURE", "ITEM_SEARCH_RESULTS_UPDATED", "AUCTION_HOUSE_THROTTLED_SYSTEM_READY",
    "AUCTION_HOUSE_BROWSE_RESULTS_ADDED", "COMMODITY_SEARCH_RESULTS_UPDATED",
    "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED", "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT",
    "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED",
    "AUCTION_HOUSE_PURCHASE_COMPLETED", "AUCTION_HOUSE_SHOW_ERROR", "AUCTION_HOUSE_SHOW_NOTIFICATION",
    "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION", "PLAYER_MONEY", "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }) do
  pcall(ev.RegisterEvent, ev, e)                  -- an event this client lacks must not stop the addon
end
-- Item info arrives thousands of times when other addons scan; it can only change the panel, which is up
-- only at the auction house, so it is listened to only there.
local function ItemInfoEvents(on)
  -- (the mouse: to know your own searches in the auction house window, see other.Shopped)
  for _, e in ipairs({ "GET_ITEM_INFO_RECEIVED", "ITEM_KEY_ITEM_INFO_RECEIVED", "GLOBAL_MOUSE_DOWN", "GLOBAL_MOUSE_UP" }) do
    pcall(on and ev.RegisterEvent or ev.UnregisterEvent, ev, e)
  end
end
ev:SetScript("OnEvent", ns.Safe(function(_, event, a1, a2, a3)
  if not ns.DB() then return end
  NoteEvent(event, a1)
  if event == "AUCTION_HOUSE_SHOW" then
    if TwinLoaded() then
      if not toldTwin then
        toldTwin = true
        say("DisenchantLog is on too, so its buy panel is used and this one stays closed. To use this one, turn DisenchantLog off in the AddOns list.")
      end
      return
    end
    ahOpen = true
    ItemInfoEvents(true)
    visit.n, visit.spent, note = 0, 0, nil
    other.showAt, other.visitAt = GetTime(), GetTime()
    queue.Reset()
    fresh, lastMoney = nil, GetMoney()
    wipe(skipped)
    other.ask.Reset()
    LoadNames()
    other.LoadMats()
    if S().auto then
      ShowPanel(true)
      -- The auction house's own first search is out by then and other.First waits for its answer; up to 1.0.2
      -- the list waited a whole second first.
      other.opened = (other.opened or 0) + 1
      other.Begin(other.opened, 0)
    end
  elseif event == "AUCTION_HOUSE_CLOSED" then
    ahOpen = false
    other.rescan, other.loading, other.heldIn, other.listOut = nil, nil, nil, nil
    other.LetGo(true)
    other.boughtAt = nil
    ItemInfoEvents(false)
    wipe(jobs); wipe(listings); wipe(unanswered)
    current, scanTotal, fresh, sweeping, shown, pick, lastMoney, held = nil, 0, nil, nil, nil, nil, nil, nil
    other.at, other.twiceAt = nil, nil
    other.paused, other.hand, other.lookedFor, other.lookedAt, other.wanted, other.theirsAt = nil, nil, nil, nil, nil, nil
    other.ask.Reset()
    waitShow = nil
    other.wait, other.restAt, other.restTill, other.showAt = nil, nil, nil, nil
    other.Cover()                                 -- off: nothing is searched any more
    queue.Report()
    queue.Reset()
    wipe(flight)
    if nextBr then                                -- a switch still waiting is made for the next visit
      other.Choose(nextBr)
      nextBr, wideFound = nil, nil
      wipe(found)
      if ns.RefreshBoard then ns.RefreshBoard() end
    end
    wipe(goldDue)
    wipe(lately)
    if panel then panel:Hide() end
  elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" or event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
    if event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" and other.echo ~= GetTime() then
      other.Answered()
      -- a list search that had to wait its turn went out after it was asked for (a purchase's repeat isn't a search)
      if not (other.echo and GetTime() - other.echo < 0.5) then wipe(other.ask.held) end
    end
    local ours = other.Browsing()
    if not ours then OnOtherResults() return end
    fresh = nil
    if event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
      OnBrowseResults()
    elseif current.kind == "wide" then
      if Stale(current) then Done(current) return end
      if current.mixed then other.Settle(current) return end
      if current.settling or not current.started then return end      -- more of someone else's results: the panel's own first page is still to come
      current.again = nil
      TakeWide(current, ns.Usable(a1) and type(a1) == "table" and a1 or nil)
      MoreOrFinishWide(current)
    end
  elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
    OnOtherResults()
    if ns.Usable(a1) and type(a1) == "number" then other.OnMat(a1) end
  elseif event == "GLOBAL_MOUSE_DOWN" or event == "GLOBAL_MOUSE_UP" then
    if event == "GLOBAL_MOUSE_DOWN" then other.Elsewhere() end
    if sweeping and S().pauseShop and other.OnList() then other.hand = GetTime() end
  elseif event == "AUCTION_HOUSE_BROWSE_FAILURE" then
    other.Answered()
    if current and current.kind == "keys" then
      Count("failures")
      if not current.mixed then other.ByName(current, {}) end
    elseif other.Browsing() and current.mixed and not Stale(current) then
      other.Settle(current)
    elseif current and current.kind == "browse" then
      Count("failures")
      if Stale(current) then Done(current) return end
      local f = found[current.id] or {}
      found[current.id] = f
      f.failed = true
      Done(current)
    elseif current and current.kind == "wide" then
      Count("failures")
      if Stale(current) then Done(current) return end
      current.partial = true
      FinishWide(current)
    end
  elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
    if ns.Usable(a1) and type(a1) == "table" then OnItemResults(a1) end  -- (always an item key from the game)
  elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
    Kick()
  elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
    OnDropped()
  elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED" or event == "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT"
      or event == "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED" then
    if event ~= "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED" then
      other.sawSent = true
      if current then current.went = true end
    end
    if event == "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED" then queue.OnQueued(); other.After("queued", type(queue.msg) == "table" and queue.msg or nil)
    elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" then other.After("sent", queue.OnSent())
    else other.After("answer") end
    -- one message is in flight at a time: the first answer after a click is the click's own
    if event == "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED" then
      for _, b in ipairs(flight) do if not b.answered then b.answered = true break end end
    end
    UpdateButton()
  elseif event == "AUCTION_HOUSE_PURCHASE_COMPLETED" then
    other.echo = GetTime()                        -- (first: the search paused for it must not go on in this very moment)
    other.After("done", ns.Usable(a1) and a1 or nil)
    if ns.Usable(a1) then OnPurchased(a1) end
    -- the last results come once more right behind it (all 605 items bought in recorded sessions), once even empty: not an
    -- answer, and not one to a search that purchase was holding up either (sent just now)
    local job = other.Browsing()
    if job and not job.started then
      job.mixed, job.tries = true, (job.tries or 0) - 1                 -- your own purchase uses up none of its tries
    end
  elseif event == "AUCTION_HOUSE_SHOW_ERROR" then
    OnError(ns.Usable(a1) and a1 or nil)
  elseif event == "AUCTION_HOUSE_SHOW_NOTIFICATION" or event == "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION" then
    OnNotice(a1, a2, a3)
  elseif event == "PLAYER_MONEY" then
    OnMoney()
    UpdateButton()                                -- "Not enough gold" may no longer hold
  elseif event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
    OnBlocked(a1, a2)
  elseif event == "ITEM_KEY_ITEM_INFO_RECEIVED" then
    if other.loading then Pump() end
  elseif event == "GET_ITEM_INFO_RECEIVED" then
    -- only the name of a buy list item, or of a material under the button, can change a row
    if a1 and (Br().items[a1] or (panel and panel.mat and panel.mat[a1])) then Update() end
  end
end, "buy"))

----------------------------------------------------------------------------------------------
-- Commands: /ddealer buy ...
----------------------------------------------------------------------------------------------
-- "45s", "1g20s", "1g 20s", "2500c"; a bare number is silver.
local function ParsePrice(text)
  text = (text or ""):match("^%s*(.-)%s*$")
  if text == "" then return nil end
  local g, s, c = text:match("(%d+)%s*g"), text:match("(%d+)%s*s"), text:match("(%d+)%s*c")
  if not (g or s or c) then
    local n = tonumber(text)
    return n and n > 0 and math.floor(n * 100) or nil
  end
  local total = (tonumber(g) or 0) * 10000 + (tonumber(s) or 0) * 100 + (tonumber(c) or 0)
  return total > 0 and total or nil
end

-- An item from a link or an ID at the start of the text, and whatever follows it.
local function ItemAndRest(text)
  text = text or ""
  local id = tonumber(text:match("item:(%d+)"))
  if id then return id, text:match("|r%s*(.-)$") or "", text:match("%[(.-)%]") end
  id = tonumber(text:match("^%s*(%d+)"))
  return id, text:match("^%s*%d+%s*(.-)$") or ""
end

local HELP = "Buy list: /ddealer buy (the panel, at the auction house), /ddealer buy list, /ddealer buy add <item> [price],"
  .. " /ddealer buy remove <item>, /ddealer buy limit <price> (the most for armor), /ddealer buy limit weapons <price>, /ddealer buy wide,"
  .. " /ddealer buy auto, /ddealer buy pause, /ddealer buy reset. Prices like 45s or 1g20s."

local function PrintList()
  local s, def = Br()
  say("Buy list for item level " .. def.label .. ":")
  say(LimitsText())
  local ids = {}
  for id in pairs(s.items) do ids[#ids + 1] = id end
  table.sort(ids, function(a, b) return NameOf(a) < NameOf(b) end)
  for _, id in ipairs(ids) do
    local lim, why, v = Limit(id)
    local tag = why == "value" and (v.now <= v.avg and " (at today's prices, after the cut and your 10%)" or " (at 3-day prices, after the cut)") or why == "yours" and " (your limit)"
      or why == "most" and " (the most you set)" or why == "no prices" and " (no prices yet)" or ""
    say(string.format("  %s: up to %s%s", NameOf(id), Short(lim), tag))
  end
end

ns.commands.buy = function(rest)
  local s = S()                                   -- shared settings; set = the chosen bracket's
  local set, def = Br()
  local cmd, arg = (rest or ""):match("^(%S*)%s*(.-)$")
  if cmd == "" then
    if ahOpen then ShowPanel() else
      PrintList()
      say((TwinLoaded() and "The panel stays closed while DisenchantLog is on. " or "The panel opens at the auction house. ") .. HELP)
    end
  elseif cmd == "list" then
    PrintList()
  elseif cmd == "add" then
    local id, after, linkName = ItemAndRest(arg)
    if not id then say("Add what? Shift-click an item into the command, or give its item ID.") return end
    if not set.items[id] then                     -- only this bracket's levels; what's on the list already may stay
      local name, _, _, ilvl = GetItemInfo(id)
      if not ilvl then
        if C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
        say("The game hasn't loaded that item yet: try again in a second.")
        return
      end
      if ilvl < def.lo or ilvl > def.hi then
        local lo = math.floor((ilvl - 1) / 5) * 5 + 1
        say(string.format("%s is item level %d: it belongs to %d-%d, not %s. %s", name or ("item " .. id), ilvl, lo, lo + 4, def.label,
          BY_LO[lo] and "Click that bracket on the buy panel first, then add it." or "The buy panel has no list for those."))
        return
      end
    end
    local price = ParsePrice(after)
    local _, _, _, _, _, classID = GetItemInfoInstant(id)
    local item = set.items[id] or {}
    set.items[id] = item
    item.name = (C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or item.name or linkName or ("item " .. id)
    item.weapon = classID == 2 or item.weapon or nil
    if price then item.limit = price end
    local lim = Limit(id)
    say(string.format("%s is on the %s buy list, up to %s.", item.name, def.label, Short(lim)))
    if ahOpen then StartScan() end
  elseif cmd == "remove" then
    local id = ItemAndRest(arg)
    if not (id and set.items[id]) then say("That item isn't on the " .. def.label .. " buy list.") return end
    local name = NameOf(id)
    set.items[id] = nil
    for i = #listings, 1, -1 do if listings[i].id == id then table.remove(listings, i) end end
    say(name .. " removed from the buy list.")
    Update()
  elseif cmd == "limit" then
    local weapons = arg:match("^weapons?%s+(.*)$")
    local price = ParsePrice(weapons or arg)
    if not price then say("Give a price, like /ddealer buy limit 70s or /ddealer buy limit weapons 2g.") return end
    if weapons then set.weaponLimit = price else set.limit = price end
    say(string.format("The most it will ever pay for %s: %s for armor, %s for weapons.", def.label, Short(Ceiling(false)), Short(Ceiling(true))))
    say(LimitsText())
    if ahOpen then StartScan() end
  elseif cmd == "wide" then
    set.wide = not set.wide
    say(string.format("Also look for any green %s under its limit: %s", def.label, set.wide and "on" or "off"))
    if ahOpen then StartScan() end
  elseif cmd == "testlookup" then
    say("The lookup test is over: purchases went through without a lookup, so the button now always buys on the first click.")
  elseif cmd == "boost" then
    s.boost = nil
    say("No longer needed: the limit follows what the materials are worth now, Lesser Nether included.")
  elseif cmd == "auto" then
    s.auto = not s.auto
    say("Buy panel opens and searches when you open the auction house: " .. (s.auto and "on" or "off (use /ddealer buy)"))
  elseif cmd == "pause" then
    s.pauseShop = not s.pauseShop or nil
    say("The buy panel's search pauses when you search or open something in the auction house yourself: " .. (s.pauseShop and "on" or "off"))
    if other.paused and not s.pauseShop then other.GoOn() elseif sweeping then other.keys:SetShown(s.pauseShop == true) end
  elseif cmd == "reset" then
    set.items, set.limit, set.weaponLimit, s.boost = nil, nil, nil, nil
    Br()                                          -- (the price history stays: other brackets' limits use it too)
    say("The " .. def.label .. " buy list and limits are back to the defaults.")
    if ahOpen then StartScan() end
  else
    say(HELP)
  end
end

ns.ShowBuyPanel = ShowPanel
ns.BuySettings, ns.ShortMoney = S, Short
ns.BuyBracket = Br                               -- the chosen bracket's settings, and { lo, hi, label }
ns.ChooseBracket, ns.BracketProfitText, ns.ChosenButton = ChooseBracket, ProfitText, other.Chosen
ns.BUY_DEFAULTS = { armor = ARMOR_CEILING, weapon = WEAPON_CEILING }
ns.TwoPrices, ns.TypicalLimit = TwoPrices, TypicalLimit
ns.BuyLimit = Limit
ns.OwedName = other.OwedName
ns.BuyAHOpen = function() return ahOpen and true or false end
ns.ParsePrice = ParsePrice
ns.loaded = ns.loaded or {}
ns.loaded.Buy = true
