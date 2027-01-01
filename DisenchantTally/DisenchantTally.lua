-- Part of Disenchant Dealer, free software under the GNU GPL v3 (LICENSE.txt); credits in README.txt.
-- Disenchant Dealer
-- Records each disenchant: the item, what it gave, and whether an Arcane Salvager was down.
-- Shows what a piece of gear is worth to disenchant on its tooltip, from your own logs and
-- auction prices (Auctionator, or TSM as a fallback).
-- Data is saved in DisenchantTallyDB (SavedVariables) on /reload or logout.
--
-- Written for WoW Forever (patch 1.60.1, interface 16001). Forever runs on the modern
-- (Midnight) client, so this uses the C_ namespaced APIs and respects "secret values":
-- in restricted situations (boss fights, dungeon chat lockdown, combat) some event values
-- are hidden from addons, and any string work on them throws an error. Every value that
-- can be secret is checked with issecretvalue() before it is touched.

local ADDON, ns = ...
local DE_SPELL_ID = 13262
local SALVAGER_ITEM_ID = 279985
local SALVAGER_NAME = "Arcane Salvager"
local SALVAGER_SECONDS = 15 * 60  -- how long /ddealer placed marks disenchants as Salvager
local SALVAGER_BUFF = 1283701     -- the buff you have next to a placed Arcane Salvager (ID from Disenchantry, MIT)
-- A placed Salvager is a camp object: it stands 15 minutes, needs a campfire nearby, and every camp object
-- shares a 1-hour cooldown (WoW Forever camping guides).
local SALVAGER_LIFE = 15 * 60
local SALVAGER_RECENT = 600  -- the bar offers to place one only if you had the buff this recently
-- Two spells are both called "Arcane Salvager": placing the item beside a
-- campfire casts 1307223 (10 seconds; the bag count drops by one), and making one casts 1263056 (Vision Dust and
-- Lesser Nether go down, the bag count goes up). Only placing starts the 15-minute clock.
local SALVAGER_PLACE_SPELL = 1307223
local SALVAGER_MAKE_SPELL = 1263056
local DZ_MIN = 20                 -- Disenchantry samples in a group before they replace the standard odds
local LOOT_WINDOW = 4      -- seconds after a disenchant during which loot is credited to it (the longest wait)
-- A disenchant is written as soon as its results are complete, not after the whole window:
-- at once when the chat lines match the loot window, otherwise this long after the last result seen.
-- (SETTLE_DONE is a short grace for Forever's "You receive item:" bonus lines, pushed right after the loot.)
local SETTLE_DONE, SETTLE_LOOT, SETTLE_CHAT, SETTLE_BAG = 0.3, 1.2, 0.8, 0.6
local MIN_LOGS = 10        -- logs in a group before your own numbers replace the standard odds
local AH_CUT = 0.95        -- you keep 95% of a sale

local GetItemInfo = C_Item.GetItemInfo
local GetItemInfoInstant = C_Item.GetItemInfoInstant
local GetItemCount = C_Item.GetItemCount
local GetContainerItemLink = C_Container.GetContainerItemLink

----------------------------------------------------------------------------------------------
-- Standard disenchant odds, used until there are enough of your own logs (or Disenchantry samples).
-- Chances follow Disenchantry's table (MIT, x_Raven_x), which comes from "Disenchanting tables" on Warcraft Wiki, by its
-- contributors, CC BY-SA 4.0: https://warcraft.wiki.gg/wiki/Disenchanting_tables
-- (license: https://creativecommons.org/licenses/by-sa/4.0/). Changed: rearranged as below, and field 13 added.
-- Greens: { highest item level, dust, dust min, dust max, essence, essence min, essence max, shard,
--           armor dust %, armor essence %, weapon dust %, weapon essence % }; the shard gets the rest.
----------------------------------------------------------------------------------------------
-- Field 13, where set: the essence weapons give instead. On Forever green weapons of item level 21-30
-- give Greater Magic Essence, not an astral one (noted by KorwinEconomy, MIT).
local GREEN = {
  { 15, 10940, 1, 2, 10938, 1, 2, nil,   80, 20, 20, 80 }, -- Strange Dust, Lesser Magic Essence
  { 20, 10940, 2, 3, 10939, 1, 2, 10978, 75, 20, 20, 75 }, -- Greater Magic Essence, Small Glimmering Shard
  { 25, 10940, 4, 6, 10998, 1, 2, 10978, 75, 15, 15, 75, 10939 }, -- Lesser Astral Essence
  { 30, 11083, 1, 2, 11082, 1, 2, 11084, 75, 20, 20, 75, 10939 }, -- Soul Dust, Greater Astral Essence, Large Glimmering
  { 35, 11083, 2, 5, 11134, 1, 2, 11138, 75, 20, 20, 75 }, -- Lesser Mystic Essence, Small Glowing Shard
  { 40, 11137, 1, 2, 11135, 1, 2, 11139, 75, 20, 20, 75 }, -- Vision Dust, Greater Mystic Essence, Large Glowing
  { 45, 11137, 2, 5, 11174, 1, 2, 11177, 75, 20, 20, 75 }, -- Lesser Nether Essence, Small Radiant Shard
  { 50, 11176, 1, 2, 11175, 1, 2, 11178, 75, 20, 20, 75 }, -- Dream Dust, Greater Nether Essence, Large Radiant
  { 55, 11176, 2, 5, 16202, 1, 2, 14343, 75, 20, 22, 75 }, -- Lesser Eternal Essence, Small Brilliant Shard
  { 60, 16204, 1, 2, 16203, 1, 2, 14344, 75, 20, 22, 75 }, -- Illusion Dust, Greater Eternal Essence, Large Brilliant
  { 65, 16204, 2, 5, 16203, 2, 3, 14344, 75, 20, 22, 75 },
}
-- Blues give one shard; from item level 56 there is a 0.5% chance of a Nexus Crystal instead.
local BLUE = { { 25, 10978 }, { 30, 11084 }, { 35, 11138 }, { 40, 11139 }, { 45, 11177 }, { 50, 11178 }, { 55, 14343 }, { 65, 14344, 20725 } }

-- Every material above, for counting bags before and after a disenchant.
local MATS = { 20725 } -- Nexus Crystal
do
  local seen = { [20725] = true }
  local function add(id) if id and not seen[id] then seen[id] = true; MATS[#MATS + 1] = id end end
  for _, r in ipairs(GREEN) do add(r[2]); add(r[5]); add(r[8]) end
  for _, r in ipairs(BLUE) do add(r[2]) end
end

----------------------------------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------------------------------
-- True if v is a normal value we are allowed to read and compare. The secret check must come
-- first: addon code may not even compare a secret value with nil or test it with "if".
local function Usable(v)
  if issecretvalue and issecretvalue(v) then return false end
  return v ~= nil
end

local function SpellName(id)
  if not Usable(id) then return nil end
  return C_Spell.GetSpellName(id)
end

local DE_NAME = SpellName(DE_SPELL_ID) or "Disenchant"

local db              -- DisenchantTallyDB
local pending         -- the disenchant being cast
local lastLock        -- the last bag item picked or locked
local lastEntry       -- the last entry written, to attach loot to
local earlyLoot       -- loot window contents seen before the cast finished
-- Working data for disenchants still collecting loot (not saved):
-- entry -> { open, at, chat = {}, loot = {}, bag = gains seen in the bags }
local work = setmetatable({}, { __mode = "k" })
local buffIndex = {}  -- "buff list text" -> index into db.buffSets
local agg = {}        -- group key -> { n, mats = { [id] = total } }, built from the log
local itemAgg = {}    -- "itemID:salv" -> { n, mats }, the same per item, built from the log
local aggGen = 0      -- goes up whenever agg or itemAgg change, so values worked out from them can be kept
local ITEM_MIN = 5    -- disenchants of one item before its own results are shown and used
local session = { n = 0, mats = {} }

local function say(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cff9b7bffDisenchant Dealer:|r " .. msg)
end

-- Errors in this addon's own code are saved to DisenchantTallyDB.errors, so they can go into a bug
-- report instead of vanishing (WoW hides Lua errors unless "Display Lua errors" is on).
local VERSION = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version") or "?"
local earlyErrors, warnedError = {}, false
local function RecordError(err)
  local list = earlyErrors
  if db then db.errors = db.errors or {}; list = db.errors end
  local msg = tostring(err)
  for _, e in ipairs(list) do
    if e.msg == msg then e.n = e.n + 1; e.last = time(); return end
  end
  if ns.Tape then pcall(ns.Tape, "X", msg) end  -- to the test bench's recorder, if there is one
  if #list >= 20 then table.remove(list, 1) end
  list[#list + 1] = { msg = msg, stack = debugstack and debugstack(2, 6, 0) or nil, n = 1, first = time(), last = time(), v = VERSION }
  if not warnedError then
    warnedError = true
    say("|cffff6060hit an error.|r /ddealer errors shows it, for a bug report.")
  end
end
-- How long this addon's handlers take, for bug reports: { [tag] = { [event] = { calls, ms,
-- longest ms, calls over 50 ms } } } for this session, saved to DisenchantTallyDB.perf at logout (the last 10).
-- It shows which part of the addon costs frame time when the game's own addon meter says it's slow.
local perf, perfStart = {}, time()
local SLOW_MS = 50
local function Perf(tag, what, ms)
  local t = perf[tag]
  if not t then t = {}; perf[tag] = t end
  local r = t[what]
  if not r then r = { 0, 0, 0, 0 }; t[what] = r end
  r[1], r[2] = r[1] + 1, r[2] + ms
  if ms > r[3] then r[3] = ms end
  if ms > SLOW_MS then r[4] = r[4] + 1 end
end
local Now = debugprofilestop

-- Wrap a handler so an error in it is recorded instead of lost (and the rest of the addon keeps going).
-- With a tag it is timed as well, by event when it's an event handler (its second argument names one).
-- No table or function is made per call: some events come thousands at a time.
local function Safe(fn, tag)
  if not (tag and Now) then
    return function(...) xpcall(fn, RecordError, ...) end
  end
  return function(...)
    local t0 = Now()
    xpcall(fn, RecordError, ...)
    local _, what = ...
    Perf(tag, type(what) == "string" and what or "-", Now() - t0)
  end
end
ns.Safe, ns.Perf, ns.PerfNow = Safe, Perf, Now

-- At logout: this session's timings, rounded, with the longest-running first in the report.
local function SavePerf()
  if not db or not next(perf) then return end
  local rows = {}
  for tag, t in pairs(perf) do
    for what, r in pairs(t) do
      rows[#rows + 1] = { tag, what, r[1], math.floor(r[2] + 0.5), math.floor(r[3] * 10 + 0.5) / 10, r[4] }
    end
  end
  table.sort(rows, function(a, b)                    -- the ones called most first among equals, so which 40 stay isn't chance
    if a[4] ~= b[4] then return a[4] > b[4] end
    return a[3] > b[3]
  end)
  while #rows > 40 do table.remove(rows) end
  db.perf = db.perf or {}
  db.perf[#db.perf + 1] = { t = perfStart, secs = time() - perfStart, v = VERSION, rows = rows }
  while #db.perf > 10 do table.remove(db.perf, 1) end
end

-- One look for every window: dark, with a thin gold border and gold lines (after Disenchantry's windows).
local BACKDROP = { bgFile = "Interface\\Buttons\\WHITE8X8",          -- solid, so nothing shows through
  edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = false, edgeSize = 14,
  insets = { left = 3, right = 3, top = 3, bottom = 3 } }
ns.LINE_COLOR = { 0.75, 0.6, 0.3, 0.35 }
function ns.StyleWindow(f)
  f:SetBackdrop(BACKDROP)
  f:SetBackdropColor(0.075, 0.062, 0.05, 0.97)
  f:SetBackdropBorderColor(0.75, 0.6, 0.3, 0.9)
end
-- A thin gold line across a window.
function ns.Line(parent, x, y, width)
  local line = parent:CreateTexture(nil, "ARTWORK")
  local c = ns.LINE_COLOR
  line:SetColorTexture(c[1], c[2], c[3], c[4])
  line:SetPoint("TOPLEFT", x, y)
  line:SetSize(width, 1)
  return line
end

local function Money(c)
  if not c then return "?" end
  c = math.floor(c + 0.5)
  local g, s, cp = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
  if g > 0 then return string.format("%dg %02ds", g, s) end
  if s > 0 then return string.format("%ds %02dc", s, cp) end
  return cp .. "c"
end

local function ItemName(id)
  return (GetItemInfo(id)) or ("item " .. tostring(id))
end

local function ItemIDFromLink(link)
  if not Usable(link) or type(link) ~= "string" then return nil end
  return tonumber(link:match("item:(%d+)"))
end

local function IsDisenchant(spellID)
  if not Usable(spellID) then return false end
  if spellID == DE_SPELL_ID then return true end
  return SpellName(spellID) == DE_NAME
end

local function DescribeItem(link)
  local info = { id = ItemIDFromLink(link), link = Usable(link) and link or nil }
  if info.link then
    local name, _, quality, ilvl, reqLevel, _, _, _, equipLoc = GetItemInfo(info.link)
    info.name, info.q, info.ilvl, info.req, info.equip = name, quality, ilvl, reqLevel, equipLoc
    local _, _, _, _, _, classID, subclassID = GetItemInfoInstant(info.link)
    info.class, info.sub = classID, subclassID
  end
  return info
end

-- Buffs can be secret in combat; anything unreadable is skipped, and any surprise is caught.
local function PlayerBuffs()
  local out = {}
  pcall(function()
    for i = 1, 40 do
      local a = C_UnitAuras.GetBuffDataByIndex("player", i)
      if not Usable(a) then break end
      if Usable(a.name) then
        out[#out + 1] = Usable(a.spellId) and (a.name .. "#" .. a.spellId) or a.name
      end
    end
  end)
  return out
end

local function CountMats()
  local c = {}
  for _, id in ipairs(MATS) do c[id] = GetItemCount(id) or 0 end
  return c
end

----------------------------------------------------------------------------------------------
-- Session ledger: your gold and the disenchanting materials in your bags at the start of each
-- session, and as they stand now. The
-- start is noted when the session begins, the end whenever gold or bags change and at logout.
-- One record per session (DisenchantTallyDB.sessions), so an old "before" is never overwritten.
----------------------------------------------------------------------------------------------
local LEDGER_MAX = 200

local function Ledger()
  db.sessions = db.sessions or {}
  local s = db.sessions[#db.sessions]
  if not s or s.start ~= db.sessionStart then
    s = { start = db.sessionStart }
    db.sessions[#db.sessions + 1] = s
    while #db.sessions > LEDGER_MAX do table.remove(db.sessions, 1) end
  end
  return s
end

local leaving                -- between PLAYER_LEAVING_WORLD and the next PLAYER_ENTERING_WORLD
-- counts: the bag counts just taken (BAG_UPDATE_DELAYED counts once for the log and the ledger), else counted now.
local function NoteLedger(counts)
  -- On the way out (logout, /reload, a loading screen) the game empties your gold and bags before
  -- the addon is done: noting them then saved every session's end as 0c (0.11.0-0.13.3).
  if leaving or not (db and db.sessionStart) then return end
  local money = GetMoney()
  if type(money) ~= "number" or not Usable(money) then return end
  local s = Ledger()
  local mats = {}
  for id, n in pairs(type(counts) == "table" and counts or CountMats()) do if n > 0 then mats[id] = n end end
  if not s.gold0 then s.gold0, s.mats0 = money, mats end
  s.gold, s.mats, s.at = money, mats, time()
end

----------------------------------------------------------------------------------------------
-- Prices: what the buy panel just saw at the auction house, then Auctionator, then TSM. Cached for a minute.
----------------------------------------------------------------------------------------------
local priceCache = {}
local function AddonPrice(id)                   -- what the price addons say
  local hit = priceCache[id]
  if hit and GetTime() - hit.at < 60 then return hit.p, hit.src end
  local p, src
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if api and api.GetAuctionPriceByItemID then
    local ok, v = pcall(api.GetAuctionPriceByItemID, ADDON, id)
    if ok and type(v) == "number" and v > 0 then p, src = v, "Auctionator" end
  end
  if not p and TSM_API and TSM_API.GetCustomPriceValue then
    for _, s in ipairs({ "DBMinBuyout", "DBMarket" }) do
      local ok, v = pcall(TSM_API.GetCustomPriceValue, s, "i:" .. id)
      if ok and type(v) == "number" and v > 0 then p, src = v, "TSM"; break end
    end
  end
  priceCache[id] = { p = p, src = src, at = GetTime() }
  return p, src
end
local LIVE_SECS = 1800                          -- a price the buy panel looked up itself counts this long
local live = {}                                 -- [id] = { p, at }: this session only, never saved
-- p nil: its search failed. Then the price addons' price counts, but never a higher one than was seen here a moment ago: a search
-- without an answer can't lift a limit.
function ns.SetLivePrice(id, p)
  local old = live[id]
  priceCache[id] = nil
  if not p and old and GetTime() - old.at < LIVE_SECS then
    local addon = AddonPrice(id)
    if not addon or old.p < addon then return end
  end
  live[id] = p and { p = p, at = GetTime() } or nil
end
local function UnitPrice(id)
  local seen = live[id]
  if seen and GetTime() - seen.at < LIVE_SECS then return seen.p, "auction house" end
  return AddonPrice(id)
end
ns.AddonPrice = AddonPrice

-- Average value of one disenchant (after the AH cut), from average materials { [id] = amount }.
local function ValueOf(avgMats)
  local total, missing = 0, false
  for id, amount in pairs(avgMats) do
    local p = UnitPrice(id)
    if p then total = total + p * amount else missing = true end
  end
  return total * AH_CUT, missing
end

-- What a piece of gear would sell for on the AH (before the cut), by link. Auctionator, then TSM.
local function ItemAuctionValue(link)
  if not Usable(link) or type(link) ~= "string" then return nil end
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if api and api.GetAuctionPriceByItemLink then
    local ok, v = pcall(api.GetAuctionPriceByItemLink, ADDON, link)
    if ok and type(v) == "number" and v > 0 then return v end
  end
  if TSM_API and TSM_API.GetCustomPriceValue and TSM_API.ToItemString then
    local ok, itemString = pcall(TSM_API.ToItemString, link)
    if ok and itemString then
      local ok2, v = pcall(TSM_API.GetCustomPriceValue, "DBMinBuyout", itemString)
      if ok2 and type(v) == "number" and v > 0 then return v end
    end
  end
end

-- TSM price of an item by link, from a TSM price source name ("DBMarket", "avgBuy"); nil without TSM.
local function TSMValue(source, link)
  if not (TSM_API and TSM_API.GetCustomPriceValue and TSM_API.ToItemString) then return nil end
  local ok, itemString = pcall(TSM_API.ToItemString, link)
  if not (ok and itemString) then return nil end
  local ok2, v = pcall(TSM_API.GetCustomPriceValue, source, itemString)
  if ok2 and type(v) == "number" and v > 0 then return v end
end

-- What a piece of gear could realistically sell for, for the bar's price check. The cheapest
-- listing alone can spike: buy out every cheap copy and the next one up may be 1g. So when TSM's
-- market value (an average over days) is known, take the lower of the two.
local function ItemSaleValue(link)
  local now = ItemAuctionValue(link)
  if not now then return nil end
  local market = TSMValue("DBMarket", link)
  return market and math.min(now, market) or now
end

----------------------------------------------------------------------------------------------
-- What each item really cost. Every buyout goes through C_AuctionHouse.PlaceBid with the auction's
-- number and the price, whoever sends it: Blizzard's auction house, the buy panel, TSM or Auctionator.
-- When the "you won" notice for that auction comes, the price is kept under the item's name
-- (DisenchantTallyDB.paid). Each disenchant takes the price of the one that came out of the mail first among
-- those you still hold, so profit is against what that item cost and not TSM's average over weeks. Kept
-- PAID_DAYS days, PAID_MAX per item.
-- m = its item came out of the mail (Mail.lua); those are kept in the order they came. Until 1.0.3 a
-- disenchant took the oldest price of all, also one whose item was still in the mail; that mail then found its
-- price gone and kept it again, and the extra prices piled up in front of the right ones.
----------------------------------------------------------------------------------------------
local PAID_MAX, PAID_DAYS = 400, 30
local BID_SECS = 600         -- a bid waits this long for its "won" notice
local BID_GUESS_SECS = 15    -- a notice without an auction number takes a bid from this recently
local bids = {}              -- { id = auctionID, p = copper, at = GetTime() }, oldest first

local function OnPlaceBid(auctionID, amount)
  if not (Usable(auctionID) and Usable(amount)) then return end
  amount = tonumber(amount)
  if not amount or amount <= 0 then return end
  local now = GetTime()
  while bids[1] and now - bids[1].at > BID_SECS do table.remove(bids, 1) end
  bids[#bids + 1] = { id = auctionID, p = amount, at = now }
  while #bids > 200 do table.remove(bids, 1) end
end

-- The price sent for this auction (taken off the list), or nil.
local function ClaimBid(auctionID)
  if auctionID ~= nil then
    for i, b in ipairs(bids) do
      if b.id == auctionID then table.remove(bids, i) return b.p end
    end
    return nil
  end
  local now = GetTime()
  for i, b in ipairs(bids) do
    if now - b.at <= BID_GUESS_SECS then table.remove(bids, i) return b.p end
  end
end

local function NotePaid(name, p)
  db.paid = db.paid or {}
  local list = db.paid[name] or {}
  db.paid[name] = list
  list[#list + 1] = { p = p, t = time() }
  while #list > PAID_MAX do table.remove(list, 1) end
end

-- A purchase taken from the mail (Mail.lua): if its "you won" notice already kept this price, that entry
-- is marked as found in the mail and goes last; otherwise (bought where no notice reached us) the price is kept now.
local function NoteMailPaid(name, p)
  if not (db and Usable(name) and type(name) == "string" and type(p) == "number" and p > 0) then return end
  local list = db.paid and db.paid[name]
  for i, e in ipairs(list or {}) do
    if e.p == p and not e.m then
      table.remove(list, i)
      e.m, e.t = true, time()
      list[#list + 1] = e
      return
    end
  end
  NotePaid(name, p)
  list = db.paid[name]
  list[#list].m = true
end

local function PaidList(name)
  local list = Usable(name) and type(name) == "string" and db.paid and db.paid[name]
  if not list then return nil end
  local cutoff = time() - PAID_DAYS * 86400
  while list[1] and list[1].t < cutoff do table.remove(list, 1) end
  if #list == 0 then db.paid[name] = nil return nil end
  return list
end

-- The price of the next one of this item, taken (a disenchant) or only looked at (peek). held = what you have of
-- it, this one included (Held). With n in the bags, the last n prices that came out of the mail are theirs, and
-- the first of those is next; prices before them belong to items long gone. None from the mail: the same with
-- the other prices. Taking one also drops the prices from the mail beyond what you still have, bank included.
-- held.m = how many came out of the mail by the time it was counted: mail that arrives during the cast is left out.
local function TakePaid(name, held, peek)
  local list = PaidList(name)
  if not list then return nil end
  local from = {}
  for i, e in ipairs(list) do if e.m and #from < (held and held.m or #list) then from[#from + 1] = i end end
  local mailed = #from
  if mailed == 0 then for i, e in ipairs(list) do if not e.m then from[#from + 1] = i end end end
  if #from == 0 then return nil end
  local at = from[math.max(1, #from - math.max(1, held and held.n or 1) + 1)]
  if peek then return list[at].p end
  local p = table.remove(list, at).p
  if held and held.all and mailed > 0 then
    local extra, i = mailed - held.all, 1
    while extra > 0 and list[i] do
      if list[i].m then table.remove(list, i); extra = extra - 1 else i = i + 1 end
    end
  end
  if #list == 0 then db.paid[name] = nil end
  return p
end

-- /ddealer undo puts the price back for the next one.
local function GivePaidBack(name, p)
  if not (Usable(name) and type(name) == "string" and p) then return end
  db.paid = db.paid or {}
  local list = db.paid[name] or {}
  db.paid[name] = list
  table.insert(list, 1, { p = p, t = time(), m = true })
end

local function LinkName(link)
  if not (Usable(link) and type(link) == "string") then return nil end
  return (GetItemInfo(link)) or link:match("%[(.-)%]")
end

-- How many of this item you have: n in the bags (by name: "of the Eagle" and "of the Bear" share an item ID),
-- all = with the bank, by ID; m = prices of it that came out of the mail so far. nil when the item isn't known.
-- The one just disenchanted often still shows in its slot when the next cast starts (about 1 in 3 in recorded
-- sessions): it isn't counted, unless that slot is the one being cast on (thisBag, thisSlot).
local lastDone               -- { bag, slot, link, at } of the last disenchant
local function Held(link, name, thisBag, thisSlot)
  name = LinkName(link) or name
  if not (Usable(name) and type(name) == "string") then return nil end
  local n, gone, m = 0, 0, 0
  local d = lastDone and GetTime() - lastDone.at < 2 and not (lastDone.bag == thisBag and lastDone.slot == thisSlot) and lastDone
  for bag = 0, NUM_BAG_SLOTS do
    for slot = 1, C_Container.GetContainerNumSlots(bag) do
      local l = GetContainerItemLink(bag, slot)
      if LinkName(l) == name then
        if d and d.bag == bag and d.slot == slot and d.link == l then gone = 1 else n = n + 1 end
      end
    end
  end
  for _, e in ipairs(db.paid and db.paid[name] or {}) do if e.m then m = m + 1 end end
  local id = Usable(link) and ItemIDFromLink(link)
  local all = id and GetItemCount(id, true)
  return { n = n, m = m, all = Usable(all) and type(all) == "number" and math.max(all - gone, n, 1) or nil }
end

-- What you paid for this item: what you paid for the next one to disenchant, else TSM's average
-- from its purchase records, else what the buy panel paid on average; or nil.
local function PaidFor(link)
  if not Usable(link) or type(link) ~= "string" then return nil end
  local name = LinkName(link)
  return (PaidList(name) and TakePaid(name, Held(link), true)) or TSMValue("avgBuy", link)
    or (ns.BuyAverage and ns.BuyAverage(ItemIDFromLink(link))) or nil
end

-- Leftover prices. Prices kept for items you no longer have sat in front of the right ones for up to
-- PAID_DAYS. At the mailbox every copy you own can be seen:
-- bags, bank, what you wear and the mail not yet taken. So Mail.lua calls this once the inbox is fully shown and has settled,
-- with what the inbox holds by name ({ [name] = { n = count, id = itemID } }). For each item with kept prices,
-- the newest as many as you hold stay (new prices are added at the end, and ones found in the mail move there),
-- the older ones go. Prices kept in the last PAID_KEEP_SECS always stay: their mail may not have shown up yet.
-- An item whose ID can't be told (so its bank count can't either) is left as it is. Only db.paid changes,
-- never the log's entries or the prices already written into them. Returns how many were dropped.
local PAID_KEEP_SECS = 3600
local function DropOldPaid(inbox)
  if not (db and db.paid and type(inbox) == "table") or InCombatLockdown() then return 0 end
  local bags, ids = {}, {}
  for bag = 0, NUM_BAG_SLOTS do
    for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
      local l = GetContainerItemLink(bag, slot)
      local name = LinkName(l)
      if name then
        bags[name] = (bags[name] or 0) + 1
        ids[name] = ids[name] or ItemIDFromLink(l)
      end
    end
  end
  local worn = {}                                     -- counted slot by slot: up to 1.1.1 these prices went too
  for slot = 1, 19 do
    local l = GetInventoryItemLink("player", slot)
    local name = LinkName(l)
    if name then
      worn[name] = (worn[name] or 0) + 1
      ids[name] = ids[name] or ItemIDFromLink(l)
    end
  end
  for name, m in pairs(inbox) do if m.id then ids[name] = ids[name] or m.id end end
  local need = {}
  for name in pairs(db.paid) do if not ids[name] then need[name] = true end end
  if next(need) then                                  -- the item's ID from the log or the mailbox record
    for i = #db.entries, 1, -1 do
      local e = db.entries[i]
      if need[e.name] and e.id then ids[e.name] = e.id; need[e.name] = nil end
    end
    for _, r in ipairs(db.mail or {}) do
      if need[r.n] and r.id then ids[r.n] = r.id; need[r.n] = nil end
    end
  end
  local now, dropped = time(), 0
  for name, list in pairs(db.paid) do
    local id = ids[name]
    if type(name) == "string" and type(list) == "table" and id then
      local okA, all = pcall(C_Item.GetItemCount, id, true)
      local okB, inBags = pcall(C_Item.GetItemCount, id)
      if okA and okB and type(all) == "number" and type(inBags) == "number" then
        local held = (bags[name] or 0) + (worn[name] or 0) + math.max(0, all - inBags) + (inbox[name] and inbox[name].n or 0)
        local old = #list - held                        -- the first `old` prices are older than every copy held
        if old > 0 then
          local kept = {}
          for i, e in ipairs(list) do
            if i <= old and now - (type(e.t) == "number" and e.t or 0) >= PAID_KEEP_SECS then dropped = dropped + 1
            else kept[#kept + 1] = e end
          end
          db.paid[name] = #kept > 0 and kept or nil
        end
      end
    end
  end
  return dropped
end

----------------------------------------------------------------------------------------------
-- Salvager tracking
----------------------------------------------------------------------------------------------
local itemUsedAt          -- GetTime() when you last used a Salvager from your bags

local function SecondsSinceSalvager()
  if db.lastSalvagerAt then return time() - db.lastSalvagerAt end
end

-- The Salvager's bonus comes with a buff you have while next to it; that is what decides.
local function HasSalvagerBuff()
  if not (C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID) then return false end
  local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, SALVAGER_BUFF)
  return ok and Usable(aura) and type(aura) == "table"
end

-- /ddealer placed marks the next 15 minutes by hand, in case the buff is ever missed.
local function PlacedRecently()
  local since = SecondsSinceSalvager()
  return since ~= nil and since <= SALVAGER_SECONDS
end

local function SalvagerActive()
  return db.manualSalvager or HasSalvagerBuff() or PlacedRecently()
end

-- Seconds left on the Salvager buff, when the game gives the buff an end time; nil otherwise
-- (a buff you have only while near the Salvager may have none).
local function SalvagerTimeLeft()
  if not (C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID) then return nil end
  local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, SALVAGER_BUFF)
  if not (ok and Usable(aura) and type(aura) == "table") then return nil end
  local ends = aura.expirationTime
  if not (Usable(ends) and type(ends) == "number") or ends <= 0 then return nil end
  return math.max(0, ends - GetTime())
end

-- Seconds until you can place another camp object (they share a 1-hour cooldown), or nil when you can.
local function SalvagerCooldown()
  if not (C_Item and C_Item.GetItemCooldown) then return nil end
  local ok, start, duration = pcall(C_Item.GetItemCooldown, SALVAGER_ITEM_ID)
  if not (ok and Usable(start) and Usable(duration) and type(start) == "number" and type(duration) == "number") then return nil end
  if start <= 0 or duration <= 1.5 then return nil end   -- nothing running, or only the global cooldown
  local left = start + duration - GetTime()
  return left > 0 and left or nil
end

-- What the disenchant bar should do about the Salvager (Queue.lua):
--   "on"     you have its buff, or have marked disenchants as Salvager by hand: disenchant
--   "away"   no buff, but the one you placed is still standing (seconds left): it's out of reach (you
--            stepped away, or changed layer)
--   "place"  no buff, you were disenchanting with one in the last SALVAGER_RECENT seconds (yours or
--            someone else's at the camp), you have one in your bags (how many) and its cooldown is done
--   "none"   any other time: disenchant without it (seconds until you can place one, when that's what waits)
local function SalvagerPlan()
  if not db then return "none", nil, 0 end
  if db.manualSalvager or HasSalvagerBuff() then return "on" end
  local count = GetItemCount(SALVAGER_ITEM_ID) or 0
  local since = db.placedAt and time() - db.placedAt
  if since and since >= 0 and since < SALVAGER_LIFE then return "away", SALVAGER_LIFE - since, count end
  if count > 0 and session.lastSalvAt and GetTime() - session.lastSalvAt < SALVAGER_RECENT then
    local cd = SalvagerCooldown()
    if cd then return "none", cd, count end
    return "place", nil, count
  end
  return "none", nil, count
end

-- Decided once when the disenchant happens and saved as entry.salv. Older entries are worked out.
local function SalvagerLikely(entry, buffs)
  if entry.salv ~= nil then return entry.salv end
  if entry.manual or entry.sb then return true end
  if entry.sinceSalv and entry.sinceSalv <= SALVAGER_SECONDS then return true end
  for _, b in ipairs(buffs or entry.buffs or {}) do
    if b:find("#" .. SALVAGER_BUFF, 1, true) or b:lower():find("salvag") then return true end
  end
  return false
end

-- Buff lists repeat from one disenchant to the next, so each distinct list is saved once.
local function BuffSetIndex(list)
  local key = table.concat(list, ",")
  local i = buffIndex[key]
  if not i then
    db.buffSets[#db.buffSets + 1] = key
    i = #db.buffSets
    buffIndex[key] = i
  end
  return i
end

-- The buff's own timing, if the game gives one: { d = duration, x = seconds left } (kept with each
-- "buff on" in the saved data). Nothing when the buff has no end time.
local function SalvagerBuffTiming()
  if not (C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID) then return nil end
  local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, SALVAGER_BUFF)
  if not (ok and Usable(aura) and type(aura) == "table") then return nil end
  local d, ends = aura.duration, aura.expirationTime
  local out = {}
  if Usable(d) and type(d) == "number" and d > 0 then out.d = math.floor(d + 0.5) end
  if Usable(ends) and type(ends) == "number" and ends > 0 then out.x = math.floor(ends - GetTime() + 0.5) end
  return (out.d or out.x) and out or nil
end

-- m:s, for the clock.
local function MinSec(secs) return string.format("%d:%02d", math.floor(secs / 60), math.floor(secs % 60)) end

-- The Salvager clock: one line for the disenchant bar's third line and the top of the button board.
-- Green while you have the buff (time left from the buff, else from your placing, else from "I placed the
-- Salvager"), red when yours still stands but you're out of its reach, then when the next can go down
-- (camp objects share a 1-hour cooldown). "" when there's nothing to say.
local function SalvagerClock()
  if not db then return "" end
  local cd = SalvagerCooldown()
  local count = GetItemCount(SALVAGER_ITEM_ID) or 0
  -- kept short: the bar's line shows about 34 characters
  local nextIn = cd and (" |cff909090(next " .. math.ceil(cd / 60) .. "m)|r") or ""
  local placedLeft                                   -- seconds left on the one you placed, while it stands
  if db.placedAt then
    local l = SALVAGER_LIFE - (time() - db.placedAt)
    if l > 0 and l <= SALVAGER_LIFE then placedLeft = l end
  end
  if db.manualSalvager or HasSalvagerBuff() or PlacedRecently() then
    local left = SalvagerTimeLeft() or placedLeft
    if not left and PlacedRecently() then left = SALVAGER_SECONDS - SecondsSinceSalvager() end
    if left then return "|cff40c040Salvager " .. MinSec(left) .. " left|r" .. nextIn end
    return "|cff40c040Salvager on|r" .. nextIn
  end
  if placedLeft then return "|cffff6060Out of reach: " .. MinSec(placedLeft) .. " left|r" .. nextIn end
  local recent = session.lastSalvAt and GetTime() - session.lastSalvAt < SALVAGER_RECENT
  if cd then return (recent and "|cffff6060" or "|cff909090") .. "Next Salvager in " .. math.ceil(cd / 60) .. "m|r" end
  if recent then return "|cffff6060Salvager buff gone" .. (count == 0 and ", none left" or "") .. "|r" end
  if count > 0 then return string.format("|cff909090%d Salvager%s in bags|r", count, count == 1 and "" or "s") end
  return ""
end

-- byHand: /ddealer placed, which marks the next 15 minutes. Placing one is just noted; its buff decides.
local function MarkSalvager(source, byHand, extra)
  local ev = { t = time(), source = source }
  if extra then for k, v in pairs(extra) do ev[k] = v end end
  db.salvagerEvents[#db.salvagerEvents + 1] = ev
  while #db.salvagerEvents > 300 do table.remove(db.salvagerEvents, 1) end
  if byHand then
    db.lastSalvagerAt = time()
    say("Disenchants for the next 15 minutes are marked as Salvager.")
  end -- placing one is only recorded: the buff decides, and is announced at the first disenchant

end

----------------------------------------------------------------------------------------------
-- Groups: item-level bracket of 5, armor or weapon, green or blue, Salvager or not.
----------------------------------------------------------------------------------------------
local function Bracket(ilvl) return math.floor((ilvl - 1) / 5) * 5 + 1 end

local function GroupKey(ilvl, q, class, salv)
  if not (ilvl and q and class) then return nil end
  return string.format("%d:%s:%d:%d", Bracket(ilvl), class == 2 and "W" or "A", q, salv and 1 or 0)
end

local function GroupLabel(ilvl, q, class)
  local lo = Bracket(ilvl)
  return string.format("%d-%d %s %s", lo, lo + 4, q == 3 and "blue" or (q == 4 and "epic" or "green"), class == 2 and "weapon" or "armor")
end

-- Sum a list of { id, n } records into { [id] = n }.
local function Totals(list)
  local m = {}
  for _, r in ipairs(list or {}) do
    if r.id then m[r.id] = (m[r.id] or 0) + r.n end
  end
  return m
end

local function Same(a, b)
  for k, v in pairs(a) do if b[k] ~= v then return false end end
  for k, v in pairs(b) do if a[k] ~= v then return false end end
  return true
end

-- What came out of a disenchant, as { [id] = n }. Saved entries keep it in entry.got; entries
-- from earlier versions of the addon kept raw lists, which are summed here.
local function Got(entry)
  if entry.got then return entry.got end
  for _, k in ipairs({ "chat", "loot", "bag" }) do
    if entry[k] and #entry[k] > 0 then return Totals(entry[k]) end
  end
  return {}
end

local function AddToAgg(entry)
  local got = Got(entry)
  if next(got) == nil then return end -- nothing seen: leave it out of the averages
  local key = GroupKey(entry.ilvl, entry.q, entry.class, SalvagerLikely(entry))
  if not key then return end
  local g = agg[key]
  if not g then g = { n = 0, mats = {} }; agg[key] = g end
  aggGen = aggGen + 1
  g.n = g.n + 1
  for id, n in pairs(got) do g.mats[id] = (g.mats[id] or 0) + n end
  if entry.id then
    local ik = entry.id .. ":" .. (key:sub(-1))
    local it = itemAgg[ik]
    if not it then it = { n = 0, mats = {} }; itemAgg[ik] = it end
    it.n = it.n + 1
    for id, n in pairs(got) do it.mats[id] = (it.mats[id] or 0) + n end
  end
end

local function RebuildAgg()
  agg, itemAgg = {}, {}
  aggGen = aggGen + 1
  for _, e in ipairs(db.entries) do AddToAgg(e) end
end

-- Expected materials per disenchant from the standard odds.
-- With the Salvager (measured on ~1,100 Salvager disenchants, every item level bracket): the dust and
-- essence amounts roll one higher at the top (Vision Dust 2-5 becomes 2-6, essences 1-2 become 1-3), each
-- amount still equally likely; which material you get and shards are unchanged. Not measured on blues.
local function TableMats(ilvl, q, class, salv)
  if q == 3 then
    if salv then return nil end
    for _, r in ipairs(BLUE) do
      if ilvl <= r[1] then return r[3] and { [r[2]] = 0.995, [r[3]] = 0.005 } or { [r[2]] = 1 } end
    end
    return nil
  end
  if q ~= 2 then return nil end
  for _, r in ipairs(GREEN) do
    if ilvl <= r[1] then
      local dustP, essP
      if class == 2 then dustP, essP = r[11] / 100, r[12] / 100 else dustP, essP = r[9] / 100, r[10] / 100 end
      local shardP = r[8] and (1 - dustP - essP) or 0
      local m = {}
      local bonus = salv and 1 or 0
      m[r[2]] = dustP * (r[3] + r[4] + bonus) / 2
      m[(class == 2 and r[13]) or r[5]] = essP * (r[6] + r[7] + bonus) / 2
      if r[8] then m[r[8]] = shardP end
      return m
    end
  end
end

-- Disenchantry (MIT, x_Raven_x) keeps per-item disenchant samples, split with and without the
-- Salvager buff. If it is installed, they are grouped the same way as this addon's own logs.
local dzAgg, dzAt
local function DisenchantryAgg()
  if dzAgg and GetTime() - dzAt < 300 then return dzAgg end
  dzAgg, dzAt = {}, GetTime()
  local samples = type(DisenchantryDB) == "table" and DisenchantryDB.disenchantSamples
  if type(samples) ~= "table" then return dzAgg end
  for key, s in pairs(samples) do
    if type(key) == "string" and type(s) == "table" and type(s.count) == "number" and type(s.materials) == "table" then
      local q, ilvl, cls, mode = key:match(":(%d+):(%d+):(%d+):(%a+)$")
      q, ilvl, cls = tonumber(q), tonumber(ilvl), tonumber(cls)
      if q and ilvl and ilvl > 0 and (cls == 2 or cls == 4) then
        local gk = GroupKey(ilvl, q, cls, mode == "salvager")
        local g = dzAgg[gk] or { n = 0, mats = {} }
        dzAgg[gk] = g
        g.n = g.n + s.count
        for id, m in pairs(s.materials) do
          if type(id) == "number" and type(m) == "table" and type(m.total) == "number" then
            g.mats[id] = (g.mats[id] or 0) + m.total
          end
        end
      end
    end
  end
  return dzAgg
end

-- Expected materials per disenchant for a group: your logs when there are 10, else your Disenchantry
-- samples when there are 20, else the standard odds (with the Salvager's +1 rule for greens).
-- minLogs: ask for more logs (or samples) than that; the buy limits want 100.
-- Returns avgMats, number of samples, and the source: "logs", "disenchantry", "odds" or "salvager odds".
local function Expected(ilvl, q, class, salv, minLogs)
  local key = GroupKey(ilvl, q, class, salv)
  local g = agg[key]
  if g and g.n >= (minLogs or MIN_LOGS) then
    local m = {}
    for id, total in pairs(g.mats) do m[id] = total / g.n end
    return m, g.n, "logs"
  end
  local d = key and DisenchantryAgg()[key]
  if d and d.n >= (minLogs or DZ_MIN) then
    local m = {}
    for id, total in pairs(d.mats) do m[id] = total / d.n end
    return m, d.n, "disenchantry"
  end
  local m = TableMats(ilvl, q, class, salv)
  return m, g and g.n or 0, m and (salv and "salvager odds" or "odds") or nil
end

local function MatsText(m)
  local parts = {}
  for id, amount in pairs(m) do parts[#parts + 1] = { amount, string.format("%.2f %s", amount, ItemName(id)) } end
  table.sort(parts, function(a, b) return a[1] > b[1] end)
  for i, p in ipairs(parts) do parts[i] = p[2] end
  return table.concat(parts, ", ")
end

----------------------------------------------------------------------------------------------
-- Which item is being disenchanted, and spotting the Salvager being placed.
----------------------------------------------------------------------------------------------
local function RememberBagItem(bag, slot)
  if bag == nil or slot == nil then return end
  local link = GetContainerItemLink(bag, slot)
  if not Usable(link) then return end
  -- Only weapons and armor can be disenchanted, so nothing else is a candidate (a Salvager or a stack
  -- of dust clicked just before casting must not be taken for the item being disenchanted).
  local _, _, _, _, _, classID = GetItemInfoInstant(link)
  if classID ~= 2 and classID ~= 4 then return end
  lastLock = { link = link, at = GetTime(), bag = bag, slot = slot }
  if pending and not pending.link and GetTime() - pending.at < 5 then
    pending.link, pending.bag, pending.slot = link, bag, slot
    pending.held = Held(link, nil, bag, slot)
  end
end

-- Right-clicking a bag item (also how /use bag slot macros and TSM's button reach the game).
local function OnUseBagItem(bag, slot)
  if bag == nil or slot == nil then return end
  local link = GetContainerItemLink(bag, slot)
  if Usable(link) and not SpellIsTargeting() and ItemIDFromLink(link) == SALVAGER_ITEM_ID then
    itemUsedAt = GetTime()
    MarkSalvager("item used")
    return
  end
  RememberBagItem(bag, slot)
end

-- "/use Arcane Salvager" style macros go through C_Item.UseItemByName instead.
local function OnUseItemByName(itemInfo)
  if not Usable(itemInfo) or SpellIsTargeting() then return end
  if itemInfo == SALVAGER_ITEM_ID or itemInfo == SALVAGER_NAME
     or (type(itemInfo) == "string" and ItemIDFromLink(itemInfo) == SALVAGER_ITEM_ID) then
    itemUsedAt = GetTime()
    MarkSalvager("item used")
  end
end

hooksecurefunc(C_Container, "UseContainerItem", Safe(OnUseBagItem))
hooksecurefunc(C_Container, "PickupContainerItem", Safe(RememberBagItem))
-- Every buyout, whoever sends it: what it cost (see "What each item really cost").
if C_AuctionHouse and C_AuctionHouse.PlaceBid then hooksecurefunc(C_AuctionHouse, "PlaceBid", Safe(OnPlaceBid)) end
hooksecurefunc(C_Item, "UseItemByName", Safe(OnUseItemByName))

----------------------------------------------------------------------------------------------
-- Reading what came out: chat lines, the loot window, and bag counts as a last resort.
----------------------------------------------------------------------------------------------
-- Turn a format string such as "You receive loot: %sx%d" into a Lua pattern.
-- A trailing period is optional, since Forever's strings have none and other clients do.
local function ToPattern(fmt)
  if type(fmt) ~= "string" then return nil end
  fmt = fmt:gsub("%.$", "")
  fmt = fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1")
  fmt = fmt:gsub("%%s", "(.+)"):gsub("%%d", "(%%d+)")
  return "^" .. fmt .. "%.?$"
end
local LOOT_STRINGS = { -- multiple-item forms first, so "x3" is not swallowed by the single form
  { "LOOT_ITEM_SELF_MULTIPLE", "You receive loot: %sx%d" },
  { "LOOT_ITEM_PUSHED_SELF_MULTIPLE", "You receive item: %sx%d" },
  { "LOOT_ITEM_SELF", "You receive loot: %s" },
  { "LOOT_ITEM_PUSHED_SELF", "You receive item: %s" },
}
local LOOT_PATTERNS = {}
for _, s in ipairs(LOOT_STRINGS) do
  local p = ToPattern(_G[s[1]] or s[2])
  if p then LOOT_PATTERNS[#LOOT_PATTERNS + 1] = { p = p, pushed = s[1]:find("PUSHED") ~= nil } end
end

local function ParseLootMessage(msg)
  if not Usable(msg) or type(msg) ~= "string" then return nil end
  for _, lp in ipairs(LOOT_PATTERNS) do
    local link, n = msg:match(lp.p)
    if link then
      return { id = ItemIDFromLink(link), n = tonumber(n) or 1, pushed = lp.pushed or nil }
    end
  end
end

local function ReadLootSlots()
  local slots = {}
  local fromItem
  for slot = 1, GetNumLootItems() do
    local link = GetLootSlotLink(slot)
    local _, name, qty = GetLootSlotInfo(slot)
    if Usable(link) then
      slots[#slots + 1] = { id = ItemIDFromLink(link), n = Usable(qty) and qty or 1, name = Usable(name) and name or nil }
    end
    local guid = GetLootSourceInfo(slot)
    if Usable(guid) and type(guid) == "string" then
      if guid:find("^Item") then fromItem = true elseif fromItem == nil then fromItem = false end
    end
  end
  return slots, fromItem -- true: from an item; false: a mob, chest or node; nil: could not tell
end

local function Summary(entry)
  local got = Got(entry)
  local order = {}
  for id in pairs(got) do order[#order + 1] = id end
  table.sort(order, function(a, b) return got[a] > got[b] end)
  local parts, value, priced = {}, 0, #order > 0
  for _, id in ipairs(order) do
    parts[#parts + 1] = got[id] .. " " .. ItemName(id)
    local p = UnitPrice(id)
    if p then value = value + p * got[id] else priced = false end
  end
  local what = entry.name or (entry.link and entry.link:match("%[(.-)%]")) or "unknown item"
  local lvl = entry.ilvl and (" (" .. entry.ilvl .. ")") or ""
  local worth = priced and (" = " .. Money(value * AH_CUT)) or ""
  local salv = SalvagerLikely(entry) and " |cff40c040[Salvager]|r" or ""
  return what .. lvl .. " -> " .. (#parts > 0 and table.concat(parts, ", ") or "nothing seen") .. worth .. salv
end

-- Bags, as a last resort: material gains seen after a disenchant succeeds (and before the next one
-- does) are credited to it. Only used when neither the chat lines nor the loot window were readable.
local lastCounts      -- material counts after the last bag change
local pendingBag      -- gains seen while a cast was still going (its loot window opened early)
local recentGot       -- what the last finished disenchant got that hasn't reached the bags yet
local Settle          -- defined with Finish
local function OnBagsChanged()
  local now = CountMats()
  if lastCounts then
    local gained = {}
    for _, id in ipairs(MATS) do
      local d = (now[id] or 0) - (lastCounts[id] or 0)
      if d > 0 then gained[#gained + 1] = { id = id, n = d } end
    end
    -- Gains belonging to a disenchant that was already written (finished early) are not new loot.
    if #gained > 0 and recentGot and GetTime() - recentGot.at < LOOT_WINDOW then
      local rest = {}
      for _, g in ipairs(gained) do
        local left = recentGot.left[g.id] or 0
        local used = math.min(left, g.n)
        recentGot.left[g.id] = left - used
        if g.n > used then rest[#rest + 1] = { id = g.id, n = g.n - used } end
      end
      gained = rest
    end
    if #gained > 0 then
      -- At a fast pace the last disenchant's loot often lands while the next cast is already going,
      -- so it goes to the last disenchant while that one is still collecting.
      local w = lastEntry and work[lastEntry]
      local target
      if w and w.open then
        target = w.bag
        if #w.chat == 0 and #w.loot == 0 then Settle(lastEntry, SETTLE_BAG) end
      elseif pending then
        pendingBag = pendingBag or {}
        target = pendingBag
      end
      if target then for _, g in ipairs(gained) do target[#target + 1] = g end end
    end
  end
  lastCounts = now
end

-- Settle what came out: chat lines first, then the loot window, then bag counts.
-- Only the result is saved, plus the other sources when they disagree with it.
local function Finish(entry)
  local w = work[entry]
  if not w or not w.open then return end
  w.open = nil
  local sources = { chat = Totals(w.chat), loot = Totals(w.loot), bag = Totals(w.bag) }
  for _, k in ipairs({ "chat", "loot", "bag" }) do
    if next(sources[k]) ~= nil then entry.got, entry.src = sources[k], k; break end
  end
  if entry.got then
    local pushed = {}
    for _, r in ipairs(w.chat) do
      if r.pushed and r.id then pushed[r.id] = (pushed[r.id] or 0) + r.n end
    end
    if next(pushed) ~= nil then entry.pushed = pushed end
    for _, k in ipairs({ "loot", "bag" }) do
      if k ~= entry.src and next(sources[k]) ~= nil and not Same(sources[k], entry.got) then
        entry.diff = entry.diff or {}
        entry.diff[k] = sources[k]
      end
    end
    AddToAgg(entry)
    session.n = session.n + 1
    for id, n in pairs(entry.got) do session.mats[id] = (session.mats[id] or 0) + n end
  else
    entry.got = {}
    session.missed = (session.missed or 0) + 1
  end
  work[entry] = nil
  -- Loot already counted from chat or the loot window may still be on its way to the bags.
  recentGot = nil
  if entry.src ~= "bag" and next(entry.got) ~= nil then
    local seen, left = Totals(w.bag), {}
    for id, n in pairs(entry.got) do left[id] = math.max(0, n - (seen[id] or 0)) end
    recentGot = { entry = entry, at = GetTime(), left = left }
  end
  if not db.quiet then say(Summary(entry)) end
  if ns.OnFinish then ns.OnFinish(entry) end
end

-- Write the disenchant `delay` seconds from now, unless more results come in first (they restart it).
Settle = function(entry, delay)
  local w = entry and work[entry]
  if not (w and w.open) then return end
  w.tok = (w.tok or 0) + 1
  local tok = w.tok
  C_Timer.After(delay, Safe(function()
    if work[entry] == w and w.tok == tok then Finish(entry) end
  end))
end

-- Nearly done once the chat lines account for everything the loot window showed: only a pushed
-- bonus line can still follow, and those come in right behind.
local function DoneIfComplete(entry)
  local w = entry and work[entry]
  if w and w.open and #w.loot > 0 and #w.chat > 0 then
    local chat, loot = Totals(w.chat), Totals(w.loot)
    for id, n in pairs(loot) do if (chat[id] or 0) < n then return false end end
    Settle(entry, SETTLE_DONE)
    return true
  end
end

local function NewPending(castGUID, targetName)
  pending = { at = GetTime(), castGUID = castGUID }
  pendingBag = nil
  if Usable(targetName) and type(targetName) == "string" and targetName ~= "" then pending.targetName = targetName end
  if lastLock and GetTime() - lastLock.at < 2 then
    pending.link, pending.bag, pending.slot = lastLock.link, lastLock.bag, lastLock.slot
  end
  -- counted now, while the item is still in the bags: by the time the cast is done it may be gone
  pending.held = Held(pending.link, pending.targetName, pending.bag, pending.slot)
end

local function StartEntry()
  local link = pending.link
  if not link and lastLock and GetTime() - lastLock.at < 5 then link = lastLock.link end
  local item = DescribeItem(link)
  local buffs = PlayerBuffs()
  local entry = {
    t = time(), id = item.id, name = item.name or pending.targetName, ilvl = item.ilvl, q = item.q, class = item.class,
    char = UnitName("player"), manual = db.manualSalvager or nil, sinceSalv = SecondsSinceSalvager(),
    sb = HasSalvagerBuff() or nil,
    b = BuffSetIndex(buffs), iv = ItemAuctionValue(link),
  }
  local exact = TakePaid(entry.name, pending.held or Held(link, entry.name))
  lastDone = pending.slot and { bag = pending.bag, slot = pending.slot, link = pending.link, at = GetTime() } or nil
  if exact then entry.paid, entry.pw = exact, 1 else entry.paid = PaidFor(link) end
  entry.salv = SalvagerLikely(entry, buffs)
  if entry.sb then session.lastSalvAt = GetTime() end
  if entry.salv and not session.salvSaid then
    session.salvSaid = true
    say("|cff40c040Salvager buff active:|r disenchants are counted as Salvager.")
  end
  local w = { open = true, at = GetTime(), chat = {}, loot = {}, bag = pendingBag or {} }
  pendingBag = nil
  if earlyLoot and GetTime() - earlyLoot.at < 2 then w.loot = earlyLoot.slots end
  earlyLoot = nil
  work[entry] = w
  db.entries[#db.entries + 1] = entry
  if entry.t - (db.lastActive or 0) > 3600 then
    db.sessionStart = entry.t; ns.sessionStart = entry.t
    NoteLedger()                                       -- the new session's "before"
  end
  db.lastActive = entry.t
  lastEntry = entry
  pending = nil
  C_Timer.After(LOOT_WINDOW, Safe(function() Finish(entry) end))  -- the longest it waits
  if #w.loot > 0 then Settle(entry, SETTLE_LOOT) elseif #w.bag > 0 then Settle(entry, SETTLE_BAG) end
end

local function OnLootWindow()
  local slots, fromItem = ReadLootSlots()
  if #slots == 0 or fromItem == false then return end
  local w = lastEntry and work[lastEntry]
  if w and w.open and #w.loot == 0 then
    w.loot = slots
    if not DoneIfComplete(lastEntry) then Settle(lastEntry, SETTLE_LOOT) end
  elseif pending then
    -- The loot window opened before the cast-finished event; hold it for the entry.
    earlyLoot = { at = GetTime(), slots = slots }
  end
end

----------------------------------------------------------------------------------------------
-- Tooltip: what this piece of gear is worth to disenchant.
----------------------------------------------------------------------------------------------
-- How one item disenchants against its item level group, from 5+ of your own disenchants of it
-- (with the Salvager if there are enough, else without): { n, value, group, salv, mats } or nil.
local function ItemCompare(id)
  if not id then return nil end
  local _, _, q, ilvl, _, _, _, _, _, _, _, class = GetItemInfo(id)
  if not (q and ilvl and class) then return nil end
  for _, salv in ipairs({ true, false }) do
    local it = itemAgg[id .. ":" .. (salv and 1 or 0)]
    if it and it.n >= ITEM_MIN then
      local m = {}
      for mid, total in pairs(it.mats) do m[mid] = total / it.n end
      local gm = Expected(ilvl, q, class, salv)
      return { n = it.n, value = (ValueOf(m)), group = gm and (ValueOf(gm)) or nil, salv = salv, mats = m }
    end
  end
end

local function TooltipText(ilvl, q, class)
  local normal, nN, srcN = Expected(ilvl, q, class, false)
  local salv, nS, srcS = Expected(ilvl, q, class, true)
  local function label(src, n)
    if src == "logs" then return string.format(" (%d logs)", n) end
    if src == "disenchantry" then return string.format(" (%d in Disenchantry)", n) end
    if src == "salvager odds" then return " (standard odds +1)" end
    return " (standard odds)"
  end
  if not normal and not salv then return nil end
  local function part(m, prefix)
    local v, missing = ValueOf(m)
    if v > 0 and not missing then return prefix .. Money(v) end
    if v > 0 then return prefix .. "~" .. Money(v) end
    return prefix .. MatsText(m)
  end
  local bits = {}
  if normal then bits[#bits + 1] = part(normal, "") .. label(srcN, nN) end
  if salv then bits[#bits + 1] = part(salv, "Salvager ") .. label(srcS, nS) end
  return "Disenchant: " .. table.concat(bits, "  |  ")
end

-- The game refreshes a tooltip several times a second while it is up, so the two lines are worked out
-- once per item and kept for a second, or until a disenchant changes the averages (aggGen).
local TIP_KEEP = 1
local tipCache = {}   -- item ID -> { at, gen, text, compare }; only the item last hovered is kept

local function TooltipLines(id, ilvl, q, class)
  local c = tipCache[id]
  local now = GetTime()
  if c and c.gen == aggGen and now - c.at < TIP_KEEP then return c.text, c.compare end
  local text = TooltipText(ilvl, q, class)
  local compare
  local ic = ItemCompare(id)
  if ic and ic.group and ic.group > 0 then
    compare = string.format("This item: %d disenchants%s, %s each (its group %s)", ic.n,
      ic.salv and " with the Salvager" or "", Money(ic.value), Money(ic.group))
  end
  if not c then c = {}; tipCache = { [id] = c } end
  c.at, c.gen, c.text, c.compare = now, aggGen, text, compare
  return text, compare
end

local function OnItemTooltip(tooltip, data)
  if not db or db.noTooltip then return end
  if tooltip.IsForbidden and tooltip:IsForbidden() then return end
  local id = data and data.id
  if not Usable(id) or type(id) ~= "number" then return end
  local _, _, q, ilvl, _, _, _, _, equipLoc, _, _, class = GetItemInfo(id)
  if not (q and ilvl and class) or (class ~= 2 and class ~= 4) or q < 2 or q > 3 then return end
  if equipLoc == "INVTYPE_BODY" or equipLoc == "INVTYPE_TABARD" or equipLoc == "" then return end
  local text, compare = TooltipLines(id, ilvl, q, class)
  if text then tooltip:AddLine(text, 0.61, 0.48, 1, true) end
  if compare then tooltip:AddLine(compare, 0.6, 0.6, 0.6, true) end  -- grey: the same odds as its group, so the gap is luck
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, Safe(OnItemTooltip, "tooltip"))
end

----------------------------------------------------------------------------------------------
-- Reports
----------------------------------------------------------------------------------------------
local function Stats()
  local rows = {}
  for key, g in pairs(agg) do
    local lo, kind, q, salv = key:match("^(%d+):(%a):(%d+):(%d)$")
    lo, q = tonumber(lo), tonumber(q)
    rows[#rows + 1] = { lo = lo, class = kind == "W" and 2 or 4, q = q, salv = salv == "1", g = g }
  end
  if #rows == 0 then say("Nothing logged yet.") return end
  table.sort(rows, function(a, b)
    if a.lo ~= b.lo then return a.lo < b.lo end
    if a.q ~= b.q then return a.q < b.q end
    if a.class ~= b.class then return a.class > b.class end
    return (a.salv and 1 or 0) < (b.salv and 1 or 0)
  end)
  for _, r in ipairs(rows) do
    local m = {}
    for id, total in pairs(r.g.mats) do m[id] = total / r.g.n end
    local v, missing = ValueOf(m)
    local worth = v > 0 and string.format(" = %s%s each, after AH cut", missing and "~" or "", Money(v)) or ""
    say(string.format("%s, %s, %d: %s%s", GroupLabel(r.lo, r.q, r.class), r.salv and "Salvager" or "no Salvager", r.g.n, MatsText(m), worth))
  end
end

local function SessionReport()
  if session.n == 0 then say("No disenchants this session yet.") return end
  local total, missing = ValueOf(session.mats)
  say(string.format("This session: %d disenchants. %s", session.n, (MatsText(session.mats):gsub("(%d+)%.00 ", "%1 "))))
  if total > 0 then say(string.format("Materials worth %s%s after the AH cut (%s per disenchant).", missing and "about " or "", Money(total), Money(total / session.n))) end
  if session.missed then say(session.missed .. " disenchant(s) where nothing was seen; those are left out.") end
end

----------------------------------------------------------------------------------------------
-- Salvager watch: notice when the Boosted Disenchanting buff comes and goes. Each change is noted in
-- salvagerEvents, and if it goes while you have
-- been disenchanting with it, you're told at once, so the rest aren't done without it by mistake.
-- Out of combat only: buffs can't be read in a fight.
----------------------------------------------------------------------------------------------
local buffWas
local function WatchSalvager()
  if not db or InCombatLockdown() then return end
  local now = HasSalvagerBuff()
  if buffWas == nil or now == buffWas then buffWas = now return end
  buffWas = now
  MarkSalvager(now and "buff on" or "buff off", false, now and SalvagerBuffTiming() or nil)
  if not now and session.lastSalvAt and GetTime() - session.lastSalvAt < 600 and not db.noSalvWarn then
    say("|cffff6060Salvager buff gone:|r you've left its range, or it has run out. Disenchants from now on are plain"
      .. " until you're next to one again. (/ddealer salvwarn turns this warning off.)")
    if UIErrorsFrame then UIErrorsFrame:AddMessage("Salvager buff gone", 1, 0.35, 0.35) end
    local kit = _G["SOUNDKIT"]                         -- Blizzard's sound list (SharedXML)
    if PlaySound and kit and kit.RAID_WARNING then pcall(PlaySound, kit.RAID_WARNING) end
  end
  if ns.RefreshQueue then ns.RefreshQueue() end
end

----------------------------------------------------------------------------------------------
-- Auction notices: "A buyer has been found for your auction of X", expired, won. The game sends
-- them as events wherever you are (not as CHAT_MSG_SYSTEM), with the item's name. Kept so the
-- saved data says what sold and when, even before the gold is collected from the mail.
-- On this auction house a stack of materials sells a few at a time, so one notice is one sale,
-- not one whole listing. Enum.AuctionHouseNotification: 1 removed, 2 won, 4 sold, 5 expired.
----------------------------------------------------------------------------------------------
local AH_KINDS = { [1] = "removed", [2] = "won", [4] = "sold", [5] = "expired" }
local AH_MAX = 500
local lastNotice
local function NoteAuction(event, kind, text, auctionID)
  if not db or not Usable(kind) or type(kind) ~= "number" or not AH_KINDS[kind] then return end
  local item = Usable(text) and type(text) == "string" and text ~= "" and text or nil
  if kind == 2 and item then                          -- won: keep what it cost
    local p = ClaimBid(Usable(auctionID) and auctionID or nil)
    if p then NotePaid(item, p) end
  end
  -- If the client sends both forms of one notice, keep one.
  local now = GetTime()
  if lastNotice and lastNotice.event ~= event and lastNotice.kind == kind and lastNotice.item == item
    and now - lastNotice.at < 0.3 then return end
  lastNotice = { event = event, kind = kind, item = item, at = now }
  db.ah = db.ah or {}
  db.ah[#db.ah + 1] = { t = time(), k = AH_KINDS[kind], item = item }
  while #db.ah > AH_MAX do table.remove(db.ah, 1) end
end

----------------------------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------------------------
local f = CreateFrame("Frame")
for _, e in ipairs({ "ADDON_LOADED", "ITEM_LOCKED", "LOOT_READY", "LOOT_OPENED", "CHAT_MSG_LOOT",
    "BAG_UPDATE_DELAYED", "PLAYER_ENTERING_WORLD" }) do
  f:RegisterEvent(e)
end
-- Not core to logging, so registered carefully: an event this client lacks must not stop the addon.
for _, e in ipairs({ "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN", "PLAYER_LOGOUT", "PLAYER_MONEY",
    "PLAYER_LEAVING_WORLD", "AUCTION_HOUSE_SHOW_NOTIFICATION", "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION" }) do
  pcall(f.RegisterEvent, f, e)
end
-- Cast events for the player only: other units' casts can arrive as secret values in dungeons and raids.
for _, e in ipairs({ "UNIT_SPELLCAST_SENT", "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED",
    "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED", "UNIT_AURA" }) do
  f:RegisterUnitEvent(e, "player")
end
f:RegisterEvent("PLAYER_REGEN_ENABLED")

f:SetScript("OnEvent", Safe(function(_, event, ...)
  if event == "ADDON_LOADED" then
    if ... ~= ADDON then return end
    DisenchantTallyDB = DisenchantTallyDB or {}
    db = DisenchantTallyDB
    db.addonVersion = VERSION
    for _, e in ipairs(earlyErrors) do RecordError(e.msg) end
    db.version = 3
    db.entries = db.entries or {}
    db.salvagerEvents = db.salvagerEvents or {}
    db.buffSets = db.buffSets or {}
    buffIndex = {}
    for i, key in ipairs(db.buffSets) do buffIndex[key] = i end
    local version, build = GetBuildInfo()
    db.build = tostring(version) .. "." .. tostring(build)
    RebuildAgg()
    -- A session is one sitting: it carries on through /reload and
    -- logging back in, and a new one starts after an hour without disenchanting.
    if not db.sessionStart or time() - (db.lastActive or 0) > 3600 then db.sessionStart = time() end
    db.lastActive = time()
    ns.sessionStart = db.sessionStart
    return
  end
  if not db then return end

  if event == "UNIT_SPELLCAST_SENT" then
    local unit, target, castGUID, spellID = ...
    if unit == "player" and IsDisenchant(spellID) then NewPending(castGUID, target) end
  elseif event == "UNIT_SPELLCAST_START" then
    local unit, castGUID, spellID = ...
    if unit == "player" and not pending and IsDisenchant(spellID) then NewPending(castGUID) end
  elseif event == "ITEM_LOCKED" then
    local bag, slot = ...
    if pending and not pending.link then RememberBagItem(bag, slot) end
  elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
    local unit, castGUID, spellID = ...
    if unit ~= "player" then return end
    if IsDisenchant(spellID) then
      if not pending then NewPending(castGUID) end
      StartEntry()
    else
      local name = SpellName(spellID)
      local placing = Usable(spellID) and spellID == SALVAGER_PLACE_SPELL
      if placing or (Usable(name) and name:lower():find("salvag")) then
        MarkSalvager("spell: " .. (Usable(name) and name or "?") .. " #" .. (Usable(spellID) and tostring(spellID) or "?"))
        -- Yours is down: the clock starts. Only the placing spell starts it (making one has the same name and
        -- would restart the 15 minutes); another Salvager-named spell counts only right after you used the
        -- item, in case Forever ever gives placing a new ID.
        if placing or (name == SALVAGER_NAME and spellID ~= SALVAGER_MAKE_SPELL and itemUsedAt
            and GetTime() - itemUsedAt < 15) then
          db.placedAt = time()
          itemUsedAt = nil
        end
        if ns.RefreshQueue then ns.RefreshQueue() end
      end
    end
  elseif event == "UNIT_SPELLCAST_FAILED" or event == "UNIT_SPELLCAST_INTERRUPTED" then
    local unit, castGUID = ...
    if unit == "player" and pending and Usable(castGUID) and pending.castGUID == castGUID then pending = nil end
  elseif event == "LOOT_READY" or event == "LOOT_OPENED" then
    OnLootWindow()
  elseif event == "BAG_UPDATE_DELAYED" or event == "PLAYER_ENTERING_WORLD" then
    if event == "PLAYER_ENTERING_WORLD" then leaving = nil end
    OnBagsChanged()
    if event == "PLAYER_ENTERING_WORLD" then
      WatchSalvager()
      C_Timer.After(3, Safe(function() NoteLedger() end))  -- bags may still be filling in right after login
    else
      NoteLedger(lastCounts)                           -- just counted by OnBagsChanged
    end
  elseif event == "PLAYER_MONEY" then
    NoteLedger()
  elseif event == "UNIT_AURA" or event == "PLAYER_REGEN_ENABLED" then
    WatchSalvager()
  elseif event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
    -- "Interface action blocked" for this addon: the disenchant bar touched something protected.
    local who, fn = ...
    if Usable(who) and who == ADDON then
      RecordError((event == "ADDON_ACTION_BLOCKED" and "Interface action blocked: " or "Action forbidden: ")
        .. (Usable(fn) and tostring(fn) or "?"))
    end
  elseif event == "PLAYER_LEAVING_WORLD" then
    leaving = true
  elseif event == "PLAYER_LOGOUT" then
    db.lastActive = time()
    SavePerf()
  elseif event == "AUCTION_HOUSE_SHOW_NOTIFICATION" or event == "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION" then
    NoteAuction(event, ...)
  elseif event == "CHAT_MSG_LOOT" then
    local msg = ...
    local w = lastEntry and work[lastEntry]
    if w and w.open and GetTime() - w.at < LOOT_WINDOW then
      local r = ParseLootMessage(msg)
      if r then
        w.chat[#w.chat + 1] = r
        if not DoneIfComplete(lastEntry) then Settle(lastEntry, #w.loot > 0 and SETTLE_LOOT or SETTLE_CHAT) end
      end
    elseif recentGot and recentGot.entry == lastEntry and GetTime() - recentGot.at < LOOT_WINDOW
        and ParseLootMessage(msg) then
      db.lateLines = (db.lateLines or 0) + 1         -- a result line after it was written: should not happen
    end
  end
end, "log"))

----------------------------------------------------------------------------------------------
-- Slash commands
----------------------------------------------------------------------------------------------
local HELP = "Buttons: /ddealer alone opens a board with a button for everything; the minimap icon (left: bar, right: stats, middle or ctrl: the board). Commands: /ddealer bar, /ddealer bartip, /ddealer stats, /ddealer session, /ddealer placed, /ddealer salvager, /ddealer buffs, /ddealer block, /ddealer blocked, /ddealer unblock, /ddealer protect, /ddealer tooltip, /ddealer quiet, /ddealer undo, /ddealer errors, /ddealer salvwarn, /ddealer salvplace, /ddealer buy (buy list at the auction house), /ddealer mail (mailbox record), /ddealer gold (gold record), /ddealer barmail, /ddealer barprofit, /ddealer selftest, /ddealer new (what changed)"

-- Where things stand, in a few lines: for /ddealer help and the top of the button board.
local function StatusLines()
  local lines = {}
  local since = SecondsSinceSalvager()
  local _, src = AddonPrice(11137)
  if not src then _, src = UnitPrice(11137) end
  local thisSession = ns.SessionCount and ns.SessionCount() or session.n   -- the bar's own count: it lasts over a /reload
  lines[#lines + 1] = string.format("%d disenchants logged (%d this session). Prices from: %s.", #db.entries, thisSession,
    src or "none found (install Auctionator or TSM)")
  local clock = SalvagerClock()                       -- the Salvager clock, kept current while the board is open
  if db.manualSalvager then
    lines[#lines + 1] = "Salvager marking is ON (manual)." .. (clock ~= "" and ("  " .. clock) or "")
  elseif PlacedRecently() and not HasSalvagerBuff() then
    lines[#lines + 1] = string.format("Marked as Salvager by hand %d min ago (no buff seen).  %s", math.floor(since / 60), clock)
  elseif clock ~= "" then
    lines[#lines + 1] = clock
  else
    lines[#lines + 1] = "No Salvager buff."
  end
  local rec = ns.RecordStatus and ns.RecordStatus()
  if rec then lines[#lines + 1] = rec end
  return lines
end
ns.StatusLines = StatusLines

SLASH_DISENCHANTTALLY1, SLASH_DISENCHANTTALLY2 = "/ddealer", "/dtally"   -- (the second: the command up to 1.1.7)
SlashCmdList.DISENCHANTTALLY = Safe(function(msg)
  if not db then return end
  msg = (msg or ""):lower():match("^%s*(.-)%s*$")
  local cmd, rest = msg:match("^(%S*)%s*(.-)$")
  if msg == "" and ns.ToggleBoard then
    ns.ToggleBoard()                                 -- /ddealer alone: the button board
  elseif ns.commands[cmd] then
    ns.commands[cmd](rest)
  elseif msg == "stats chat" then
    Stats()
  elseif msg == "session" then
    SessionReport()
  elseif msg == "salvager" then
    db.manualSalvager = not db.manualSalvager or nil
    say("Marking every disenchant as Salvager: " .. (db.manualSalvager and "|cff40c040ON|r" or "|cffff6060OFF|r"))
  elseif msg == "placed" then
    MarkSalvager("you typed /ddealer placed", true)
  elseif msg == "buffs" then
    local b = PlayerBuffs()
    say(#b > 0 and ("Your buffs: " .. table.concat(b, ", ")) or "No readable buffs right now.")
  elseif msg == "tooltip" then
    db.noTooltip = not db.noTooltip or nil
    say("Disenchant value on item tooltips: " .. (db.noTooltip and "off" or "on"))
  elseif msg == "quiet" then
    db.quiet = not db.quiet or nil
    say("Chat lines after each disenchant: " .. (db.quiet and "off" or "on"))
  elseif msg == "salvwarn" then
    db.noSalvWarn = not db.noSalvWarn or nil
    say("Warning when the Salvager buff goes: " .. (db.noSalvWarn and "off" or "on"))
  elseif msg == "errors" or msg == "errors clear" then
    if msg == "errors clear" then db.errors = nil; say("Error list cleared.") return end
    if not db.errors or #db.errors == 0 then say("No errors recorded.") return end
    for _, e in ipairs(db.errors) do say(string.format("%dx (v%s) %s", e.n, tostring(e.v), e.msg)) end
    say("/ddealer errors clear empties the list.")
  elseif msg == "undo" then
    local e = table.remove(db.entries)
    if e and e.pw then GivePaidBack(e.name, e.paid) end
    RebuildAgg()
    if ns.OnFinish then ns.OnFinish() end              -- the statistics on screen
    say(e and ("Removed: " .. Summary(e)) or "Nothing to remove.")
  else
    for _, line in ipairs(StatusLines()) do say(line) end
    say(HELP)
  end
end)

----------------------------------------------------------------------------------------------
-- Shared with the bar and window files (Queue.lua, StatsWindow.lua)
----------------------------------------------------------------------------------------------
ns.commands = ns.commands or {}
ns.Tape = ns.Tape or function() end         -- a no-op here; the test bench puts a recorder in its place
ns.MATS = MATS
ns.DB = function() return db end
ns.Agg = function() return agg end
ns.AggGen = function() return aggGen end   -- changes whenever the averages do (Buy.lua keeps values by it)
ns.ItemAgg = function() return itemAgg end
ns.ItemCompare, ns.ITEM_MIN = ItemCompare, ITEM_MIN
ns.session = session
ns.say, ns.Money, ns.Usable, ns.ItemName, ns.MatsText = say, Money, Usable, ItemName, MatsText
-- The ledger record of the current session, or nil.
function ns.Ledger()
  local s = db and db.sessions and db.sessions[#db.sessions]
  if s and s.start == db.sessionStart then return s end
end
ns.UnitPrice, ns.ValueOf, ns.ItemAuctionValue, ns.Expected = UnitPrice, ValueOf, ItemAuctionValue, Expected
ns.ItemSaleValue, ns.PaidFor, ns.NoteMailPaid = ItemSaleValue, PaidFor, NoteMailPaid
ns.DropOldPaid = DropOldPaid
ns.VERSION = VERSION
ns.SalvagerPlan, ns.SALVAGER_LIFE, ns.SALVAGER_NAME = SalvagerPlan, SALVAGER_LIFE, SALVAGER_NAME
ns.NoteLedger = NoteLedger
ns.SalvagerTimeLeft = SalvagerTimeLeft
ns.SalvagerClock, ns.SALVAGER_PLACE_SPELL, ns.SALVAGER_MAKE_SPELL = SalvagerClock, SALVAGER_PLACE_SPELL, SALVAGER_MAKE_SPELL
function ns.SalvagerRecent() return session.lastSalvAt ~= nil and GetTime() - session.lastSalvAt < 600 end
ns.SalvagerActive, ns.GroupLabel, ns.Got, ns.SalvagerLikely = SalvagerActive, GroupLabel, Got, SalvagerLikely
ns.DE_NAME, ns.DE_SPELL_ID, ns.AH_CUT, ns.SALVAGER_ITEM_ID = DE_NAME, DE_SPELL_ID, AH_CUT, SALVAGER_ITEM_ID
ns.IsDisenchant = IsDisenchant
ns.HasSalvagerBuff = HasSalvagerBuff
ns.PrintStats, ns.SessionReport = Stats, SessionReport
ns.loaded = ns.loaded or {}
ns.loaded.DisenchantTally = true
