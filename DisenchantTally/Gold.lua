-- Part of Disenchant Dealer, free software under the GNU GPL v3 (LICENSE.txt); credits in README.txt.
-- Disenchant Dealer: the gold record
-- Every time your gold changes, it is written down with why: an auction purchase or deposit, postage, money from
-- the mailbox, a repair, a vendor buy or sale, a trainer, a flight, a trade, a quest, loot. Each
-- change keeps its time, place and reason, and a change nothing explains
-- is kept as "unknown" with its time and place, so it can be found afterwards.
--
-- The game says only that gold changed (PLAYER_MONEY, no amount, no reason), so the reason is what happened just
-- before: an action seen in the last few seconds (a purchase sent, matched on its price; an auction posted, a repair,
-- a vendor buy, a flight taken, a quest's money, a window just shut), else the window open (merchant, mailbox,
-- auction house, trainer, trade, guild bank, loot), else "unknown". Mail and trade go through a confirm step on
-- Forever, so for them the open window decides, not a hook. Hooks only note that something was tried; the gold change
-- itself is what gets recorded.
-- The saved data is shared by every character on the account, so each record and the last gold seen are kept per
-- character (the game's own ID for it), and the button shows the character you're on.
-- Written from the game's own events and functions (checked against Forever's API documentation).

local _, ns = ...
local say, Money, Usable = ns.say, ns.Money, ns.Usable

-- Records kept in DisenchantTallyDB.gold at most; past it, the oldest 200 go at once. 3,000 up to 1.0.3, which at some 480
-- a day was 6 days, then 50,000. 10,000 since 1.1.2 (about 3 weeks): with 50,000 here and in the mailbox record the saved
-- file could grow past what the game can load in one go. The disenchant log itself is never cut.
local KEEP = 10000
local TRIM_TO = KEEP - 200
local CHAT_MIN = 10000            -- an unknown change of 1g or more gets a chat line
local DAY = 86400
local SHOW_UNKNOWN = 10           -- the button lists at most the newest 10 unexplained changes
local LOGIN_RETRY = 3             -- seconds: gold can read 0 just after a login or loading screen; read again
local LOGIN_TRIES = 5             -- up to 5 times (15 s) before a 0 is believed
local CHAT_WAIT = 3               -- seconds (the quest check below counts whole seconds, up to 2) before the "can't tell why" line, so a quest's money can still be named

-- What an action means for gold: its reason, its sign (-1 gold goes, +1 gold comes, 0 either way), how long it stays
-- a candidate, and the window it belongs to (an action of the auction house doesn't explain gold at the mailbox).
-- Purchases wait longest: on a busy auction house the gold goes 0.4-2.1 s after the click, and a purchase can wait
-- for the server for several seconds (buy timeouts).
local ACTIONS = {
  bid      = { "auction purchase", -1, 15, "ah" },
  commod   = { "auction purchase", -1, 15, "ah" },
  post     = { "auction deposit", -1, 5, "ah" },
  repair   = { "repair", -1, 5 },
  vendor   = { "vendor buy", -1, 5 },
  buyback  = { "buyback", -1, 5 },
  trainer  = { "trainer", -1, 5 },
  flight   = { "flight", -1, 10 },
  quest    = { "quest", 1, 3 },
  loot     = { "loot", 1, 3 },
  trade    = { "trade", 0, 3 },   -- the trade window just shut: its gold can land a moment later
  mail     = { "mail money", 0, 3, nil, "postage or money sent" },   -- the mailbox just shut: the same (1.1.2)
}
-- A window open: what a change means there, gold going / gold coming. In this order when several are open.
local PLACES = {
  { "trade", "trade", "trade" },
  { "mail", "postage or money sent", "mail money" },
  { "merchant", "vendor buy or repair", "vendor sale" },
  { "ah", "auction house (no purchase or post seen)", "auction house" },
  { "trainer", "trainer", "trainer" },
  { "taxi", "flight", "flight" },
  { "gbank", "guild bank", "guild bank" },
  { "loot", "loot", "loot" },
}
local OPEN_EVENTS = {
  MERCHANT_SHOW = { "merchant", true }, MERCHANT_CLOSED = { "merchant", false },
  MAIL_SHOW = { "mail", true }, MAIL_CLOSED = { "mail", false },
  AUCTION_HOUSE_SHOW = { "ah", true }, AUCTION_HOUSE_CLOSED = { "ah", false },
  TRAINER_SHOW = { "trainer", true }, TRAINER_CLOSED = { "trainer", false },
  TAXIMAP_OPENED = { "taxi", true }, TAXIMAP_CLOSED = { "taxi", false },
  TRADE_SHOW = { "trade", true }, TRADE_CLOSED = { "trade", false },
  GUILDBANKFRAME_OPENED = { "gbank", true }, GUILDBANKFRAME_CLOSED = { "gbank", false },
  LOOT_OPENED = { "loot", true }, LOOT_CLOSED = { "loot", false },
}

-- Forever never sent MAIL_CLOSED in recorded sessions, so the mailbox counted as open until the next loading screen and
-- loot was called "mail money". The game's own mail window closes on this event (1.1.2).
local HIDE_EVENT = "PLAYER_INTERACTION_MANAGER_FRAME_HIDE"
local MAILBOX = Enum.PlayerInteractionType and Enum.PlayerInteractionType.MailInfo or 17

local open = {}       -- [place] = true while its window is open
local marks = {}      -- actions waiting for their gold: { kind, at, amount }
local last            -- gold at the last change seen (nil until the first PLAYER_ENTERING_WORLD is settled)
local leaving = true  -- until PLAYER_ENTERING_WORLD, and from PLAYER_LEAVING_WORLD: gold isn't to be trusted then
local who             -- the character played: its GUID, else "name-realm"
local settling = 0    -- counts loading screens: a re-read from an earlier one does nothing
local tradeMoved      -- gold moved while the trade window was open

local function Who()
  if who then return who end
  local okG, g = pcall(UnitGUID, "player")          -- the realm's name isn't always there; the GUID tells characters apart
  if okG and Usable(g) and type(g) == "string" and g ~= "" then who = g; return who end
  local okN, n = pcall(UnitName, "player")
  local okR, r = pcall(GetRealmName)
  if okN and okR and Usable(n) and Usable(r) and type(n) == "string" and type(r) == "string" and n ~= "" and r ~= "" then
    return n .. "-" .. r                             -- not kept: the GUID is asked for again next time
  end
  return "?"
end

local function Records()
  local db = ns.DB()
  db.gold = db.gold or {}
  return db.gold
end

-- Gold last seen, per character (DisenchantTallyDB is the whole account's).
local function GoldAt()
  local db = ns.DB()
  if type(db.goldAt) ~= "table" then db.goldAt = {} end
  return db.goldAt
end

local function GoldNow()
  local ok, m = pcall(GetMoney)
  if ok and type(m) == "number" and Usable(m) then return m end
end

local function Place()
  local z = GetRealZoneText and GetRealZoneText() or nil
  local s = GetSubZoneText and GetSubZoneText() or nil
  return Usable(z) and z ~= "" and z or nil, Usable(s) and s ~= "" and s or nil
end

-- amount: what the action is worth when the game says (a purchase's bid, a quest's money), so its change is
-- matched on the copper.
local function Mark(kind, amount)
  marks[#marks + 1] = { kind = kind, at = GetTime(), amount = type(amount) == "number" and Usable(amount) and amount or nil }
  while #marks > 60 do table.remove(marks, 1) end
end

local function OtherWindow(place)
  for p in pairs(open) do if p ~= place then return true end end
end

-- The reason for a change of d copper:
-- (1) an action priced at exactly that much (or two purchases whose prices add up to it: the game can charge two in
--     one go); purchases can fail, so a priced action never explains any other amount;
-- (2) else the newest unpriced action still waiting with the right sign, unless it belongs to a window that is shut
--     while another is open (a commodity purchase that failed doesn't explain postage);
-- (3) else the window open; (4) else "unknown".
local function Why(d)
  local now, sign, size = GetTime(), d < 0 and -1 or 1, math.abs(d)
  for i = #marks, 1, -1 do                                     -- expired ones go
    if now - marks[i].at > ACTIONS[marks[i].kind][3] then table.remove(marks, i) end
  end
  for i, m in ipairs(marks) do
    if m.amount == size and ACTIONS[m.kind][2] == sign then
      table.remove(marks, i)
      return ACTIONS[m.kind][1]
    end
  end
  if sign < 0 then
    for i = 1, #marks - 1 do
      local a = marks[i]
      if a.amount and a.kind == "bid" then
        for j = i + 1, #marks do
          local b = marks[j]
          if b.amount and b.kind == "bid" and a.amount + b.amount == size then
            table.remove(marks, j); table.remove(marks, i)
            return "auction purchase"
          end
        end
      end
    end
  end
  for i = #marks, 1, -1 do
    local m = marks[i]
    local a = ACTIONS[m.kind]
    if not m.amount and (a[2] == sign or (a[2] == 0 and not next(open))) and not (a[4] and not open[a[4]] and OtherWindow(a[4])) then
      if m.kind ~= "mail" then table.remove(marks, i) end        -- (several mails' gold can still be on its way)
      return sign < 0 and a[5] or a[1]
    end
  end
  for _, p in ipairs(PLACES) do
    if open[p[1]] then return sign < 0 and p[2] or p[3] end
  end
  return "unknown"
end

local function Keep(d, g, why)
  local list = Records()
  local z, s = Place()
  local r = { t = time(), d = d, g = g, why = why, z = z, s = s, c = Who() }
  list[#list + 1] = r
  if why == "trade" then tradeMoved = true end
  if #list > KEEP then                                          -- dropped in one go, not one shift a change
    local cut = #list - TRIM_TO
    for i = 1, TRIM_TO do list[i] = list[i + cut] end
    for i = #list, TRIM_TO + 1, -1 do list[i] = nil end
  end
  GoldAt()[Who()] = g
  if why == "unknown" and math.abs(d) >= CHAT_MIN then
    C_Timer.After(CHAT_WAIT, ns.Safe(function()
      if r.why ~= "unknown" then return end                     -- named since (a quest's money)
      say(string.format("Gold went %s %s and I can't tell why (%s). It's in the gold record (/ddealer gold, or the gold line on the board).",
        d < 0 and "down" or "up", Money(math.abs(d)), table.concat({ z or "?", s }, ", ")))
    end))
  end
end

local function OnMoney()
  if leaving or not last then return end
  local now = GoldNow()
  if not now then return end
  local d = now - last
  last = now
  if d ~= 0 then Keep(d, now, Why(d)) end
end

-- A quest's money can come before QUEST_TURNED_IN: a gain of exactly that much just written as unknown is the quest's.
local function QuestMoney(money)
  local list = Records()
  local r = list[#list]
  if r and r.why == "unknown" and r.d == money and time() - r.t <= 2 then
    r.why = "quest"
  else
    Mark("quest", money)
  end
end

-- Logging in, a /reload or the end of a loading screen: gold read again. After a loading screen, a change from
-- before it is kept with its reason. At login or after a /reload, a difference from this character's last saved
-- gold happened while the addon couldn't see it (logged out, or before this version): "between sessions".
-- Gold can read 0 (or nothing) for a moment then: against gold seen before, it is read again every few seconds, up
-- to LOGIN_TRIES times; gold can't really go to 0 while logged out or on a loading screen. A re-read left over from
-- an earlier loading screen does nothing.
local function OnEnterWorld(gen, tries)
  if gen ~= settling then return end
  local now = GoldNow()
  local was = last or GoldAt()[Who()]
  if (not now or (now == 0 and type(was) == "number" and was > 0)) and tries < LOGIN_TRIES then
    C_Timer.After(LOGIN_RETRY, ns.Safe(function() OnEnterWorld(gen, tries + 1) end))
    return                                                      -- still "leaving" until then
  end
  if not now then return end
  leaving = false
  if last then
    if now ~= last then Keep(now - last, now, Why(now - last)) end
  elseif type(was) == "number" and was ~= now then
    Keep(now - was, now, "between sessions")
  end
  last = now
  GoldAt()[Who()] = now
end

----------------------------------------------------------------------------------------------
-- What was tried (hooks note it; the gold change decides)
----------------------------------------------------------------------------------------------
local function Hook(tbl, name, kind, priced)
  if tbl and type(tbl[name]) == "function" then
    hooksecurefunc(tbl, name, ns.Safe(function(_, amount) Mark(kind, priced and amount or nil) end))
  end
end
Hook(C_AuctionHouse, "PlaceBid", "bid", true)              -- PlaceBid(auctionID, bidAmount)
Hook(C_AuctionHouse, "ConfirmCommoditiesPurchase", "commod")
Hook(C_AuctionHouse, "PostItem", "post")
Hook(C_AuctionHouse, "PostCommodity", "post")
-- A post that asked to be confirmed takes its deposit at the confirm: that one post's mark is moved to now.
local function Confirmed()
  for i = #marks, 1, -1 do
    if marks[i].kind == "post" then table.remove(marks, i) break end
  end
  Mark("post")
end
for _, name in ipairs({ "ConfirmPostItem", "ConfirmPostCommodity" }) do
  if C_AuctionHouse and type(C_AuctionHouse[name]) == "function" then
    hooksecurefunc(C_AuctionHouse, name, ns.Safe(Confirmed))
  end
end
Hook(_G, "RepairAllItems", "repair")
Hook(_G, "BuyMerchantItem", "vendor")
Hook(_G, "BuybackItem", "buyback")
Hook(_G, "BuyTrainerService", "trainer")
Hook(_G, "TakeTaxiNode", "flight")

local frame = CreateFrame("Frame")
for e in pairs(OPEN_EVENTS) do pcall(frame.RegisterEvent, frame, e) end
for _, e in ipairs({ "PLAYER_MONEY", "PLAYER_ENTERING_WORLD", "PLAYER_LEAVING_WORLD", "QUEST_TURNED_IN" }) do
  pcall(frame.RegisterEvent, frame, e)
end
pcall(frame.RegisterEvent, frame, HIDE_EVENT)
frame:SetScript("OnEvent", ns.Safe(function(_, event, ...)
  if not ns.DB() then return end
  if event == HIDE_EVENT then
    if (...) ~= MAILBOX then return end
    event = "MAIL_CLOSED"
  end
  if event == "PLAYER_MONEY" then
    OnMoney()
  elseif OPEN_EVENTS[event] then
    local o = OPEN_EVENTS[event]
    local was = open[o[1]]
    open[o[1]] = o[2] or nil
    if event == "LOOT_CLOSED" then Mark("loot")               -- looted money can land just after the window shuts
    elseif event == "MAIL_CLOSED" then if was then Mark("mail") end
    elseif event == "TRADE_SHOW" then tradeMoved = nil
    elseif event == "TRADE_CLOSED" and was and not tradeMoved then Mark("trade") end -- a trade's too, if not seen yet
  elseif event == "QUEST_TURNED_IN" then
    local _, _, money = ...
    if Usable(money) and type(money) == "number" and money > 0 then QuestMoney(money) end
  elseif event == "PLAYER_ENTERING_WORLD" then
    settling = settling + 1
    OnEnterWorld(settling, 0)
  elseif event == "PLAYER_LEAVING_WORLD" then
    settling = settling + 1
    leaving = true
    for k in pairs(open) do open[k] = nil end                 -- emptied in place: ns.GoldParts.open stays the same table
  end
end, "gold"))

----------------------------------------------------------------------------------------------
-- The board's gold line: what you have, and what the last 24 hours came to. "Between sessions" is left out
-- of the total: it is gold that moved while the addon wasn't there, and as long as the game doesn't tell the
-- characters apart (who = "?"), it is also the difference between two of them.
-- Returns gold now, the total, the reasons (biggest first: { why, d, n }), and what was left out.
----------------------------------------------------------------------------------------------
function ns.GoldDay()
  local cut, me, list = time() - DAY, Who(), Records()
  local total, away, by, order = 0, 0, {}, {}
  for i = #list, 1, -1 do
    local r = list[i]
    if type(r.t) ~= "number" or r.t <= cut - 3600 then break end  -- in time order (an hour's margin for the clock)
    if r.t > cut and type(r.d) == "number" and (r.c == nil or r.c == me) then
      local why = r.why or "unknown"
      if why == "between sessions" then
        away = away + r.d
      else
        total = total + r.d
        if not by[why] then by[why] = { why = why, d = 0, n = 0 }; order[#order + 1] = by[why] end
        by[why].d, by[why].n = by[why].d + r.d, by[why].n + 1
      end
    end
  end
  table.sort(order, function(a, b)
    if math.abs(a.d) ~= math.abs(b.d) then return math.abs(a.d) > math.abs(b.d) end
    return a.why < b.why
  end)
  return GoldNow() or last, total, order, away
end

-- /ddealer gold: the last 24 hours in chat, with every change nothing explained.
ns.commands = ns.commands or {}
ns.commands.gold = function()
  local cut, me = time() - DAY, Who()
  local okN, name = pcall(UnitName, "player")
  name = okN and Usable(name) and type(name) == "string" and name or "this character"
  local by, order, unknown, n = {}, {}, {}, 0
  for _, r in ipairs(Records()) do
    if type(r.t) == "number" and r.t > cut and type(r.d) == "number" and (r.c == nil or r.c == me) then
      n = n + 1
      local why = r.why or "unknown"
      if not by[why] then by[why] = { 0, 0, 0, 0 }; order[#order + 1] = why end
      local v = by[why]
      v[1], v[2] = v[1] + r.d, v[2] + 1
      if r.d < 0 then v[3] = v[3] - r.d else v[4] = v[4] + r.d end
      if why == "unknown" or why == "between sessions" then unknown[#unknown + 1] = r end
    end
  end
  if n == 0 then
    say("Gold record: no gold changes in the last 24 hours on this character. Every change is written down from now on.")
    return
  end
  table.sort(order, function(a, b) return math.abs(by[a][1]) > math.abs(by[b][1]) end)
  local total = 0
  for _, why in ipairs(order) do                                  -- the same total as the board's gold line
    if why ~= "between sessions" then total = total + by[why][1] end
  end
  say(string.format("Gold record, last 24 hours (%s): %d changes, %s%s in all%s.", name, n, total < 0 and "-" or "+",
    Money(math.abs(total)), by["between sessions"] and " (between sessions not counted)" or ""))
  for _, why in ipairs(order) do
    local v = by[why]
    if v[3] > 0 and v[4] > 0 then                                 -- gold both ways (trade, the mailbox): show each
      say(string.format("  %s: %s out, %s in (%d)", why, Money(v[3]), Money(v[4]), v[2]))
    else
      say(string.format("  %s: %s%s (%d)", why, v[1] < 0 and "-" or "+", Money(math.abs(v[1])), v[2]))
    end
  end
  local first = math.max(1, #unknown - SHOW_UNKNOWN + 1)
  if first > 1 then say(string.format("  (%d older unexplained changes not shown)", first - 1)) end
  for i = first, #unknown do
    local r = unknown[i]
    say(string.format("  %s at %s: %s%s in %s%s", r.why, date("%H:%M", r.t), r.d < 0 and "-" or "+",
      Money(math.abs(r.d)), r.z or "?", r.s and (", " .. r.s) or ""))
  end
end

ns.GoldParts = { Why = Why, Mark = Mark, open = open, marks = marks,
  Reset = function() last, leaving, who = nil, true, nil end }
ns.loaded = ns.loaded or {}
ns.loaded.Gold = true
