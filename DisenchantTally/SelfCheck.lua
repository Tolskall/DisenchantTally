-- Part of Disenchant Dealer, free software under the GNU GPL v3 (LICENSE.txt); credits in README.txt.
-- DisenchantTally self-check and what's new.
--
-- The self-check runs a few seconds after each login and asks the game itself: is every function, event and
-- frame template the addon uses really there, did every file load to the end, are prices coming in?
-- The result is saved (DisenchantTallyDB.selfCheck) for bug reports. Chat hears about it
-- only on the first login of a new version, or when something that worked before has stopped working.
-- /ddealer selftest runs it now and lists every check; /ddealer new shows what changed in each version.
local _, ns = ...

local CHECK_DELAY = 8     -- seconds after login, so Auctionator and TSM have their prices loaded

-- What each version added, newest first. Only versions you can notice in game are listed.
local NOTES = {
  { "1.1.13", "The sum over the buy list has more room, taken from the empty strip at the bottom, and the longest messages down there are shorter." },
  { "1.1.12", "The buy list shows the whole sum behind the most to pay. Under the buy button: how much of each reagent one green armor gives on average, times its price today, and what that adds. Over the list: their total, less the auction house's 5% cut, less 10% for your profit, beside the same at 3-day prices after the cut. The lower of the two is the most to pay. Hover over a reagent for its 3-day average and where its amount comes from." },
  { "1.1.11", "New limits on the buy list. The most to pay is now the lower of two sums, both after the 5% cut: what the reagents are worth at today's prices, less 10%, and what they are worth at their 3-day average prices. Before, each reagent counted at the lower of the two, less 10%. The columns of the list have names. What a level made in the last 7 days moved to the statistics window, under By level." },
  { "1.1.10", "The buy list is easier to read: prices line up in columns with how far each is under or over its limit, a gold bar marks the row on the buy button, and rows over their limit are grey. Hover over a row for all of it, or over the limits line for how the limits are worked out. With nothing to buy the button is grey; a click still looks again." },
  { "1.1.9", "The buy button no longer flickers while you buy: it keeps its look and already names the next item. A click counts at the same moments as before." },
  { "1.1.8", "The first search of a level after you log in is no longer held up by reagent prices: the game skips a question about a reagent it hasn't loaded yet, so all of them are loaded when the auction house opens, and a skipped question is asked again at once. New command: /ddealer, with everything the old one did; the old one still works." },
  { "1.1.7", "New name: Disenchant Dealer. Your saved data, settings and keys stay as they were. The buy button comes up much sooner after you open the auction house or click a level. Your list is asked for in one question where the game allows it, the cheapest find is looked up first, and the button works as soon as nothing cheaper can still come; the rest is looked up while you aren't buying. Reagent prices seen less than 5 minutes ago aren't asked for again. \"Any green\" stops at the first page that is over every limit." },
  { "1.1.6", "The buy button comes back sooner more often: a purchase now counts as confirmed when it is answered and your gold went down by exactly its price, even if the auction house's \"purchased\" is still to come. And while you buy, other addons' question for your own auctions waits until 2 seconds after your last purchase, or your next mouse click off the panel: it used to push your next click out of the line. Still one purchase at a time, one click each." },
  { "1.1.5", "The buy button comes back as soon as your purchase is confirmed. A click then goes out before the auction house's own refresh, which saves up to about 0.7 seconds a purchase. That moment is short; if you miss it, the button comes back a little later, as before. It is still one purchase at a time. Now and then the auction house drops such an early click: nothing is bought, and the panel says to click again." },
  { "1.1.4", "\"Pause search while I shop\" moved from the board's Settings tab to its Buy panel tab, under Searching. Your choice is kept. After some purchases (about 4 in 10) the buy button comes back about 0.3 seconds sooner: the game keeps a click made then and sends it as soon as the auction house is free. The rest of the wait is the auction house's own." },
  { "1.1.3", "The buy panel looks up the reagents' prices at the auction house itself, at the start of each search; Auctionator's or TSM's price is used when that fails. Click a reagent under the buy button to open it in the auction house, ready to buy. The buy button comes back sooner after a purchase, and a click the game ignores is noticed at once instead of after 5 seconds. New on the Settings tab, off at the start: \"Pause search while I shop\" stops the search when you search or open something yourself, and one click carries on. The disenchant bar's statistics arrow sits in its corner, the brown strip is gone (drag the bar by its left side), and the hover labels are short." },
  { "1.1.2", "Buying in the auction house's own window while the panel searches no longer leaves its arrows turning for good: the search waits while that window asks, Accept is grey for a moment if the item has to be loaded again, and a question that gets no answer closes by itself within about 10 seconds. A page of \"any green\" that gets lost is asked for once more. Loot after the mailbox is no longer called mail money, several sales taken at once are all written down, prices of gear you are wearing are kept, and \"this session\" on the board stays right after a /reload. The gold record and the mailbox record now keep their last 10,000 entries each instead of 50,000, so the saved file can't grow too big to load: anything older is dropped. Your disenchant log is never cut." },
  { "1.1.1", "The board (the window with all the buttons) now always shows whole, on top of the statistics window. Before, the two showed through each other when they overlapped. The arrow that opens the statistics under the disenchant bar is at the bar's top left now, and a bit bigger. New button \"No search\" beside the levels on the buy panel: the panel stays open and searches nothing until you click a level, and the auction house opens on the button you left it on." },
  { "1.1.0", "The first version for everyone. The buy panel buys one item at a time: when the search is done, the button names the cheapest listing under its limit, and it waits for the answer to each purchase before the next one." },
  { "1.0.6", "The buy panel shows what the materials are worth: under the buy button stands each dust, essence and shard the chosen level's items can disenchant into, with its price now. When the limits count one lower (its average of the last three days), that price is behind it in grey. A material without a price says \"no price yet\". It changes with the level you click." },
  { "1.0.4", "The disenchant bar no longer gets \"blocked from an action only available to the Blizzard UI\" when you press it with a spell cursor (the glowing hand) up: the same press clears the cursor and disenchants the item shown. Leaving the auction house puts one line in chat with how your clicks went. An item bought in the auction house's own window is no longer also written down as a purchase from the panel. At the mailbox, prices kept for items you no longer have are dropped, so they stop standing in front of the right ones. The mailbox record and the gold record now keep their last 50,000 entries instead of 3,000." },
  { "1.0.3", "What you paid: disenchants now get the prices of the items in your bags, in the order they came out of the mail. Disenchanting some while more of the same item were still in the mail left extra prices behind, and later ones were logged with those old prices. Old prices from your mail are dropped the next time you disenchant that item; what is already in your log stays as it is. The board: a gold line on the Main tab (your gold and the last 24 hours; click it for the breakdown) in place of the Gold record and Mailbox record buttons (/ddealer gold and /ddealer mail still work). The Buy panel tab has the level buttons, so you can change every level's limits away from the auction house. The arrow on the disenchant bar opens this session's statistics under it, live. Statistics: \"By level\" is one row a level with icons, and each tab says what it covers. The buy panel starts searching sooner and no longer stops while your mouse is on the auction list (click the list to use it during a search); a long buy list scrolls with the mouse wheel." },
  { "1.0.2", "Buy panel: six more crafted greens on the starting lists. 26-30: Lesser Wizard's Robe, Silvered Bronze Gauntlets, Azure Silk Vest, Green Iron Gauntlets. 31-35: Silk Headband. 36-40: Guardian Gloves. If you already have lists, the new items join them the first time you open each bracket; your own items and limits stay, and one you remove stays off (/ddealer buy remove with its link or ID, or the board's Items tab if you have one in your bags)." },
  { "1.0.0", "The first version. /ddealer opens a board with a button for everything; middle-click the minimap icon does too. The disenchant bar, the statistics and the buy panel each have a page or button there. Prices come from Auctionator or TSM, so have one of them installed." },
}
local FIRST_TIME_NOTES = 1   -- someone who has never seen these notes gets the newest one, not all of them

-- Everything the addon calls in C_ namespaces. Keep in step with the code: the test bench checks it.
local FUNCTIONS = {
  "C_AddOns.GetAddOnMetadata", "C_AuctionHouse.GetBrowseResults", "C_AuctionHouse.GetItemSearchResultInfo",
  "C_AuctionHouse.GetNumItemSearchResults", "C_AuctionHouse.PlaceBid", "C_AuctionHouse.QueryOwnedAuctions", "C_AuctionHouse.SendBrowseQuery", "C_AuctionHouse.SearchForItemKeys",
  "C_AuctionHouse.SendSearchQuery", "C_AuctionHouse.IsThrottledMessageSystemReady",
  "C_AuctionHouse.GetNumCommoditySearchResults", "C_AuctionHouse.GetCommoditySearchResultInfo",
  "C_AuctionHouse.MakeItemKey", "C_AuctionHouse.GetItemKeyInfo",
  "C_AuctionHouse.RequestMoreBrowseResults", "C_AuctionHouse.HasFullBrowseResults", "C_AuctionHouse.HasFullItemSearchResults",
  "C_Container.GetContainerItemInfo", "C_Container.GetContainerItemLink", "C_Container.GetContainerNumSlots",
  "C_Item.GetItemCooldown", "C_Item.GetItemCount", "C_Item.GetItemIconByID", "C_Item.GetItemInfo",
  "C_Item.GetItemInfoInstant", "C_Item.GetItemNameByID", "C_Item.GetItemQualityColor",
  "C_Item.RequestLoadItemDataByID", "C_Item.UseItemByName", "C_Spell.GetSpellName", "C_Timer.After",
  "C_UnitAuras.GetBuffDataByIndex", "C_UnitAuras.GetPlayerAuraBySpellID", "debugprofilestop",
  "GetInboxHeaderInfo", "GetInboxInvoiceInfo", "GetInboxItem", "GetInboxNumItems", "TakeInboxItem", "TakeInboxMoney", "AutoLootMailItem",
  "C_AuctionHouse.ConfirmCommoditiesPurchase", "C_AuctionHouse.PostItem", "C_AuctionHouse.PostCommodity",
  "C_AuctionHouse.ConfirmPostItem", "C_AuctionHouse.ConfirmPostCommodity", "GetRealmName",
  "UnitGUID", "GetMoney", "GetRealZoneText", "GetSubZoneText", "RepairAllItems", "BuyMerchantItem", "BuybackItem",
  "BuyTrainerService", "TakeTaxiNode",
}
-- Every event the addon registers.
local EVENTS = {
  "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN", "ADDON_LOADED", "AUCTION_HOUSE_BROWSE_FAILURE",
  "AUCTION_HOUSE_BROWSE_RESULTS_ADDED", "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_CLOSED",
  "AUCTION_HOUSE_PURCHASE_COMPLETED", "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_SHOW_ERROR",
  "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION", "AUCTION_HOUSE_SHOW_NOTIFICATION",
  "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED",
  "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED", "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT",
  "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "BAG_UPDATE_DELAYED", "COMMODITY_SEARCH_RESULTS_UPDATED", "CHAT_MSG_LOOT", "GET_ITEM_INFO_RECEIVED",
  "GLOBAL_MOUSE_DOWN", "GLOBAL_MOUSE_UP",
  "ITEM_KEY_ITEM_INFO_RECEIVED", "ITEM_LOCKED", "ITEM_SEARCH_RESULTS_UPDATED", "LOOT_OPENED", "LOOT_READY", "MAIL_CLOSED", "MAIL_FAILED", "MAIL_SHOW",
  "MAIL_SUCCESS", "MAIL_INBOX_UPDATE",
  "MODIFIER_STATE_CHANGED",
  "PLAYER_ENTERING_WORLD", "PLAYER_LEAVING_WORLD", "PLAYER_LOGIN", "PLAYER_LOGOUT", "PLAYER_MONEY", "PLAYER_REGEN_DISABLED",
  "PLAYER_REGEN_ENABLED", "UI_ERROR_MESSAGE", "UNIT_AURA", "UNIT_SPELLCAST_FAILED",
  "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_SENT", "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED",
  "MERCHANT_SHOW", "MERCHANT_CLOSED", "TRAINER_SHOW", "TRAINER_CLOSED", "TAXIMAP_OPENED", "TAXIMAP_CLOSED",
  "TRADE_SHOW", "TRADE_CLOSED", "GUILDBANKFRAME_OPENED", "GUILDBANKFRAME_CLOSED", "LOOT_CLOSED", "QUEST_TURNED_IN",
  "PLAYER_INTERACTION_MANAGER_FRAME_HIDE",
}
local TEMPLATES = { "BackdropTemplate", "GameTooltipTemplate", "InputBoxTemplate",
  "SecureActionButtonTemplate", "UICheckButtonTemplate", "UIPanelButtonTemplate", "UIPanelCloseButton",
  "UIPanelScrollFrameTemplate" }
-- Each file sets ns.loaded[name] on its last line, so a file that stopped partway shows up here.
local FILES = { "NoDE", "DisenchantTally", "Queue", "StatsWindow", "Buttons", "Buy", "Mail", "Market", "Gold", "Board" }
-- Materials from 41-45 greens: Vision Dust, Greater Mystic Essence, Lesser Nether Essence,
-- Large Glowing Shard, Small Radiant Shard.
local PRICED = { 11137, 11135, 11174, 11139, 11177 }

local ADDON_NAMES = { Auctionator = "Auctionator", TradeSkillMaster = "TSM" }

local function VersionNumber(v)
  local a, b, c = tostring(v or ""):match("^(%d+)%.(%d+)%.?(%d*)")
  if not a then return 0 end
  return tonumber(a) * 10000 + tonumber(b) * 100 + (tonumber(c) or 0)
end

local function Lookup(path)
  local t = _G
  for part in path:gmatch("[^%.]+") do
    if type(t) ~= "table" then return nil end
    t = t[part]
  end
  return t
end

local function Loaded(name)
  if not (C_AddOns and C_AddOns.IsAddOnLoaded) then return nil end
  local ok, loaded = pcall(C_AddOns.IsAddOnLoaded, name)
  return ok and loaded or false
end

-- Runs every check. Returns the record saved as DisenchantTallyDB.selfCheck.
local function Run()
  local rec = { v = ns.VERSION, t = time(), problems = {}, warnings = {}, passed = 0 }
  local db = ns.DB()
  rec.build = db and db.build
  -- One group of checks: total things checked, the ones that failed, and how to describe them.
  local function check(total, bad, problem)
    rec.passed = rec.passed + total - #bad
    if #bad > 0 then rec.problems[#rec.problems + 1] = problem .. ": " .. table.concat(bad, ", ") end
  end

  local missingFns = {}
  for _, path in ipairs(FUNCTIONS) do
    if type(Lookup(path)) ~= "function" then missingFns[#missingFns + 1] = path end
  end
  check(#FUNCTIONS, missingFns, "game functions missing (what uses them is off)")

  if C_EventUtils and C_EventUtils.IsEventValid then
    local bad = {}
    for _, e in ipairs(EVENTS) do
      local ok, valid = pcall(C_EventUtils.IsEventValid, e)
      if ok and valid == false then bad[#bad + 1] = e end
    end
    check(#EVENTS, bad, "events this client doesn't have")
  else
    rec.warnings[#rec.warnings + 1] = "can't check events (C_EventUtils.IsEventValid missing)"
  end

  if C_XMLUtil and C_XMLUtil.GetTemplateInfo then
    local bad = {}
    for _, name in ipairs(TEMPLATES) do
      local ok, info = pcall(C_XMLUtil.GetTemplateInfo, name)
      if not (ok and info) then bad[#bad + 1] = name end
    end
    check(#TEMPLATES, bad, "frame templates missing")
  end

  local stopped = {}
  for _, name in ipairs(FILES) do
    if not (ns.loaded and ns.loaded[name]) then stopped[#stopped + 1] = name .. ".lua" end
  end
  check(#FILES, stopped, "files that stopped loading partway (see /ddealer errors)")

  check(1, (db and type(db.entries) == "table") and {} or { "DisenchantTallyDB" }, "saved data didn't load")

  local priced, src = 0, nil
  for _, id in ipairs(PRICED) do
    local p, s = ns.UnitPrice(id)
    s = select(2, ns.AddonPrice(id)) or s
    if p then priced, src = priced + 1, src or s end
  end
  rec.prices = string.format("%d of %d from %s", priced, #PRICED, src or "nowhere")
  if priced == 0 then
    rec.warnings[#rec.warnings + 1] = "no material prices yet: scan the auction house with Auctionator, or let TSM sync"
  end

  local addons = {}
  for name, short in pairs(ADDON_NAMES) do
    if Loaded(name) then addons[#addons + 1] = short end
  end
  table.sort(addons)
  rec.addons = table.concat(addons, ", ")
  if (rec.addons or "") == "" then
    rec.warnings[#rec.warnings + 1] = "neither Auctionator nor TSM is loaded: no prices"
  end

  local errs = 0
  for _, e in ipairs(db and db.errors or {}) do
    if e.v == ns.VERSION then errs = errs + e.n end
  end
  rec.errors = errs
  return rec
end

local say = function(msg) ns.say(msg) end

local function ShowNotes(since, limit)
  local shown, newer = 0, VersionNumber(since)
  for _, n in ipairs(NOTES) do
    if VersionNumber(n[1]) > newer and (not limit or shown < limit) then
      if shown == 0 then say("What's new:") end
      DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100" .. n[1] .. "|r " .. n[2])
      shown = shown + 1
    end
  end
  return shown
end

local function Report(rec, verbose)
  if #rec.problems == 0 then
    say(string.format("v%s self-check: |cff40c040all %d checks passed.|r Prices: %s.", tostring(rec.v), rec.passed, rec.prices))
  else
    say(string.format("v%s self-check: |cffff6060%d problem%s|r (%d checks passed).",
      tostring(rec.v), #rec.problems, #rec.problems == 1 and "" or "s", rec.passed))
    for _, p in ipairs(rec.problems) do DEFAULT_CHAT_FRAME:AddMessage("  |cffff6060-|r " .. p) end
  end
  if verbose or #rec.problems > 0 then
    for _, w in ipairs(rec.warnings) do DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100-|r " .. w) end
  end
  if verbose then
    say(string.format("Price addons loaded: %s. Errors in this version so far: %d.", rec.addons ~= "" and rec.addons or "none", rec.errors))
  end
end

local function SameProblems(a, b)
  if not (a and b) or #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end

local function AtLogin()
  local db = ns.DB()
  if not db then return end
  local before = db.selfCheck
  local rec = Run()
  db.selfCheck = rec
  local newVersion = not before or before.v ~= rec.v
  if newVersion or (#rec.problems > 0 and not SameProblems(rec.problems, before.problems)) then
    Report(rec)
  end
  if VersionNumber(db.notesSeen) < VersionNumber(rec.v) then
    ShowNotes(db.notesSeen, not db.notesSeen and FIRST_TIME_NOTES or nil)
    db.notesSeen = rec.v
  end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", ns.Safe(function()
  C_Timer.After(CHECK_DELAY, ns.Safe(AtLogin))
end))

ns.commands.selftest = function()
  local db = ns.DB()
  local rec = Run()
  if db then db.selfCheck = rec end
  Report(rec, true)
end
ns.commands.new = function()
  if ShowNotes(nil) == 0 then say("No notes.") end
end
ns.SelfCheck = Run
ns.SELFCHECK_LISTS = { functions = FUNCTIONS, events = EVENTS, templates = TEMPLATES, files = FILES, notes = NOTES }
ns.loaded = ns.loaded or {}
ns.loaded.SelfCheck = true
