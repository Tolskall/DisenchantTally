-- Part of Disenchant Dealer, free software under the GNU GPL v3 (LICENSE.txt); credits in README.txt.
-- Disenchant Dealer: the mailbox record
-- Every auction house purchase and sale comes to you by mail, however it was made: the buy panel, Blizzard's
-- auction house window, TSM, Auctionator or any other addon. Each auction mail carries a receipt
-- (GetInboxInvoiceInfo): "buyer" for an auction you won, with what you paid, or "seller" for one you sold,
-- with the price, the house's cut and the deposit back. So when you take one (by hand, with Open All, or with
-- any addon's open-all: they all go through TakeInboxItem, TakeInboxMoney or AutoLootMailItem), its receipt
-- is read and kept in DisenchantTallyDB.mail.
--
-- A take is only a request: the server can refuse it (bags full). So a purchase counts once its item comes
-- (MAIL_SUCCESS with that item, or the item showing up in your bags) and a sale once its gold does (your
-- money rising by exactly that much); MAIL_FAILED or no answer in TAKE_SECS drops it. Twenty headbands
-- bought at the same price are twenty mails and twenty takes, so each counts on its own.
--
-- A purchase also gives the disenchant log what that item cost (DisenchantTallyDB.paid), unless the "you won"
-- notice already did when it was bought.
--
-- The same way of reading mail is used by ForeverForge Auction, Blackthornes, Hammerprice and auxForever on
-- Forever; this file is written from the game's own mail API, none of their code is in it.

local _, ns = ...
local say, Usable = ns.say, ns.Usable

-- Records kept in DisenchantTallyDB.mail, oldest dropped first. 3,000 up to 1.0.3, which at some 190 a day was 16 days.
-- 10,000 since 1.1.2, about 7 weeks (50,000 before): see KEEP in Gold.lua.
local KEEP = 10000
local TAKE_SECS = 30       -- a take waits this long for its item or its gold
local MAX_ATTACH = 16      -- attachments a mail can hold (ATTACHMENTS_MAX_RECEIVE)

local takes = {}           -- takes waiting for the server: { kind, id, n, q, p, cut, dep, money, have, at }
local visit                -- what this visit to the mailbox recorded: { b, bs, s, ss }
local lastMoney

local function Num(v) if Usable(v) and type(v) == "number" then return v end end
local function Str(v) if Usable(v) and type(v) == "string" and v ~= "" then return v end end
local function Count(id) local ok, n = pcall(C_Item.GetItemCount, id) return ok and Num(n) or 0 end

local function Records()
  local db = ns.DB()
  db.mail = db.mail or {}
  return db.mail
end

-- What the mail at this index is: an auction purchase still holding its item, an auction sale still holding
-- its gold, or nil (anything else, or already emptied).
local function Read(index)
  if type(index) ~= "number" then return nil end
  local ok, kind, name, _, bid, buyout, deposit, cut, _, _, _, count = pcall(GetInboxInvoiceInfo, index)
  if not ok then return nil end
  kind, name = Str(kind), Str(name)
  if kind ~= "buyer" and kind ~= "seller" then return nil end
  local okH, _, _, _, _, money, cod = pcall(GetInboxHeaderInfo, index)
  if not okH or (Num(cod) or 0) > 0 then return nil end
  local m = { n = name, q = math.max(1, Num(count) or 1), at = GetTime() }
  if kind == "buyer" then
    m.kind, m.p = "b", Num(bid) or Num(buyout)
    if not m.p or m.p <= 0 then return nil end
    for a = 1, MAX_ATTACH do
      local okI, _, rawID, _, n = pcall(GetInboxItem, index, a)
      local id = okI and Num(rawID) or nil
      if id then
        m.id = m.id or id
        m.items = (m.items or 0) + (Num(n) or 1)
      end
    end
    if not m.id then return nil end
    m.q = math.max(m.q, m.items or 1)
  else
    m.kind, m.money = "s", Num(money)
    if not m.money or m.money <= 0 then return nil end
    m.p, m.cut, m.dep = Num(bid), Num(cut), Num(deposit)
  end
  return m
end

local function Keep(m)
  local list = Records()
  local zone = GetRealZoneText and GetRealZoneText()
  list[#list + 1] = { t = time(), k = m.kind, id = m.id, n = m.n, q = m.q, p = m.p, cut = m.cut, dep = m.dep,
                      net = m.money, z = Str(zone) }
  if #list > KEEP then                            -- in one go: a longer record from before 1.1.2 can have thousands to drop
    local cut = #list - KEEP
    for i = 1, KEEP do list[i] = list[i + cut] end
    for i = #list, KEEP + 1, -1 do list[i] = nil end
  end
  if m.kind == "b" then
    if m.q == 1 and m.n and ns.NoteMailPaid then ns.NoteMailPaid(m.n, m.p) end
    if visit then visit.b, visit.bs = visit.b + 1, visit.bs + m.p end
  elseif visit then
    visit.s, visit.ss = visit.s + 1, visit.ss + (m.money or 0)
  end
end

local function Expire()
  local now = GetTime()
  for i = #takes, 1, -1 do
    if now - takes[i].at > TAKE_SECS then table.remove(takes, i) end
  end
end

-- A take was asked for. which: "item", "money" or "all" (AutoLootMailItem).
local function OnTake(index, which)
  if not ns.DB() then return end
  local m = Read(index)
  if not m then return end
  if (which == "item" and m.kind ~= "b") or (which == "money" and m.kind ~= "s") then return end
  Expire()
  if m.kind == "b" then m.have = Count(m.id) else lastMoney = lastMoney or GetMoney() end
  takes[#takes + 1] = m
end

-- A purchase counts. Any other take of the same item still waiting now expects one more of it in the bags.
local function Confirm(i)
  local m = table.remove(takes, i)
  for _, o in ipairs(takes) do
    if o.kind == "b" and o.id == m.id then o.have = o.have + m.q end
  end
  Keep(m)
  return m
end

-- The server says an item came (MAIL_SUCCESS): the oldest purchase waiting for it counts, unless the bags
-- already showed that one (credit).
local credit = {}          -- [itemID] = purchases counted from the bags before their MAIL_SUCCESS came
local function ItemArrived(id)
  if (credit[id] or 0) > 0 then credit[id] = credit[id] - 1 return end
  for i, m in ipairs(takes) do
    if m.kind == "b" and m.id == id then Confirm(i) return end
  end
end

-- Bags changed: a purchase whose item is now there counts, oldest first (in case MAIL_SUCCESS doesn't come).
local function CheckBags()
  local i = 1
  while takes[i] do
    local m = takes[i]
    if m.kind == "b" and Count(m.id) >= m.have + m.q then
      Confirm(i)
      credit[m.id] = (credit[m.id] or 0) + 1
    else
      i = i + 1
    end
  end
end

-- Gold came: the sale whose gold it is counts, or the sales taken one after the other whose gold is exactly the rise
-- together (the oldest first). Up to 1.1.1 only one sale or all of them were tried: of three, two at once were lost.
local function MoneyArrived()
  local now = GetMoney()
  local rise = lastMoney and now - lastMoney or 0
  lastMoney = now
  if rise <= 0 then return end
  for i, m in ipairs(takes) do
    if m.kind == "s" and m.money == rise then table.remove(takes, i) Keep(m) return end
  end
  for from = 1, #takes do
    local sum, to = 0, nil
    for i = from, #takes do
      if takes[i].kind == "s" then sum = sum + takes[i].money end
      if sum >= rise then to = i break end
    end
    if to and sum == rise then
      local paid = {}
      for i = to, from, -1 do
        if takes[i].kind == "s" then table.insert(paid, 1, table.remove(takes, i)) end
      end
      for _, m in ipairs(paid) do Keep(m) end
      return
    end
  end
end

local function Failed(id)
  for i, m in ipairs(takes) do
    if m.kind == "b" and m.id == id then table.remove(takes, i) return end
  end
end

-- Hooked when the mailbox first opens (the functions are there by then): Blizzard's window and every
-- addon's open-all call these, so each take is seen whoever asks for it.
local hooked
local function Hook()
  if hooked or not (hooksecurefunc and GetInboxInvoiceInfo and GetInboxHeaderInfo and GetInboxItem) then return end
  hooked = true
  if TakeInboxItem then hooksecurefunc("TakeInboxItem", ns.Safe(function(index) OnTake(index, "item") end, "mail")) end
  if TakeInboxMoney then hooksecurefunc("TakeInboxMoney", ns.Safe(function(index) OnTake(index, "money") end, "mail")) end
  if AutoLootMailItem then hooksecurefunc("AutoLootMailItem", ns.Safe(function(index) OnTake(index, "all") end, "mail")) end
end

-- Leftover prices: once the inbox is fully shown and has had SETTLE_SECS without a change, what it holds
-- goes to ns.DropOldPaid (DisenchantTally.lua), which keeps the prices of what you still have and drops the rest.
-- Once a visit. Not while a take is waiting for the server (an item is on its way to the bags), not in combat,
-- and not when the inbox shows fewer mails than it holds: then the next update tries again.
local SETTLE_SECS = 2
local settleN = 0
local function Settled(n)
  if n ~= settleN or not (visit and not visit.cleared and ns.DropOldPaid) then return end
  if #takes > 0 or InCombatLockdown() then return end
  local ok, rawShown, rawTotal = pcall(GetInboxNumItems)
  local shown = ok and Num(rawShown) or nil
  local total = ok and Num(rawTotal) or nil
  if not shown or shown ~= (total or shown) then return end
  local inbox = {}
  for index = 1, shown do
    for a = 1, MAX_ATTACH do
      local okI, rawName, rawID, _, count = pcall(GetInboxItem, index, a)
      local name = okI and Str(rawName) or nil
      if okI and Num(rawID) and not name then return end   -- an item not named yet: can't be counted, so wait
      if name then
        local m = inbox[name] or { n = 0 }
        inbox[name] = m
        m.n, m.id = m.n + math.max(1, Num(count) or 1), m.id or Num(rawID)
      end
    end
  end
  visit.cleared = true
  local dropped = ns.DropOldPaid(inbox)
  if dropped > 0 then
    say(string.format("Dropped %d old price%s kept for items you no longer have.", dropped, dropped == 1 and "" or "s"))
  end
end
local function Settle()
  settleN = settleN + 1
  local n = settleN
  C_Timer.After(SETTLE_SECS, ns.Safe(function() Settled(n) end, "mail prices"))
end

local function Summary(v)
  local parts = {}
  if v.b > 0 then parts[#parts + 1] = string.format("%d auction purchase%s (%s)", v.b, v.b == 1 and "" or "s", ns.Money(v.bs)) end
  if v.s > 0 then parts[#parts + 1] = string.format("%d sale%s (%s after the cut)", v.s, v.s == 1 and "" or "s", ns.Money(v.ss)) end
  return table.concat(parts, " and ")
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "MAIL_SHOW", "MAIL_CLOSED", "MAIL_SUCCESS", "MAIL_FAILED", "PLAYER_MONEY", "BAG_UPDATE_DELAYED",
  "MAIL_INBOX_UPDATE" }) do
  pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", ns.Safe(function(_, event, a1)
  if not ns.DB() then return end
  Expire()
  if event == "MAIL_SHOW" then
    Hook()
    visit, lastMoney = { b = 0, bs = 0, s = 0, ss = 0 }, GetMoney()
    if #takes == 0 then wipe(credit) end
    Settle()
  elseif event == "MAIL_CLOSED" then
    if visit and (visit.b > 0 or visit.s > 0) then say("Mailbox: recorded " .. Summary(visit) .. ".") end
    visit = nil                                   -- takes still waiting count when their answer comes
  elseif event == "MAIL_INBOX_UPDATE" then
    if visit and not visit.cleared then Settle() end
  elseif event == "PLAYER_MONEY" then
    if #takes == 0 then lastMoney = GetMoney() else MoneyArrived() end
  elseif #takes == 0 then
    return
  elseif event == "MAIL_SUCCESS" then
    if Num(a1) then ItemArrived(a1) end
  elseif event == "BAG_UPDATE_DELAYED" then
    CheckBags()
  elseif event == "MAIL_FAILED" then
    if Num(a1) then Failed(a1) end
  end
end, "mail"))

-- /ddealer mail: the last 24 hours from the mailbox record, in chat.
ns.commands.mail = function()
  local cut = time() - 86400
  local v, per = { b = 0, bs = 0, s = 0, ss = 0 }, {}
  for _, r in ipairs(Records()) do
    if r.t >= cut then
      local name = r.n or ("item " .. tostring(r.id))
      local p = per[name] or { b = 0, bs = 0, s = 0, ss = 0 }
      per[name] = p
      if r.k == "b" then v.b, v.bs, p.b, p.bs = v.b + 1, v.bs + (r.p or 0), p.b + 1, p.bs + (r.p or 0)
      else v.s, v.ss, p.s, p.ss = v.s + 1, v.ss + (r.net or 0), p.s + 1, p.ss + (r.net or 0) end
    end
  end
  if v.b == 0 and v.s == 0 then
    say("Mailbox record: nothing in the last 24 hours. Purchases and sales are recorded as you take their mail.")
    return
  end
  say("Mailbox record, last 24 hours: " .. Summary(v) .. ".")
  local names = {}
  for name in pairs(per) do names[#names + 1] = name end
  table.sort(names, function(a, b) return per[a].b + per[a].s > per[b].b + per[b].s end)
  for i = 1, math.min(#names, 8) do
    local p = per[names[i]]
    local bits = {}
    if p.b > 0 then bits[#bits + 1] = string.format("bought %d, avg %s", p.b, ns.Money(p.bs / p.b)) end
    if p.s > 0 then bits[#bits + 1] = string.format("sold %d for %s", p.s, ns.Money(p.ss)) end
    say("  " .. names[i] .. ": " .. table.concat(bits, ", "))
  end
end

ns.loaded = ns.loaded or {}
ns.loaded.Mail = true
