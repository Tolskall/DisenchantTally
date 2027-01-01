-- Part of Disenchant Dealer, free software under the GNU GPL v3 (LICENSE.txt); credits in README.txt.
-- Disenchant Dealer: what you sell a day
-- How many disenchants' worth of materials you sell a day, how many minutes of disenchanting that is at your
-- pace, and how many days of it you're holding, so you know when you'd be making more than sells.
--
-- It counts what you really sold, from your sold mails over the last 7 days, and what you hold (bags, bank, mail and
-- listings from TSM; bags and bank without it). What a disenchant gives is counted on the buy panel's chosen bracket
-- only: averaged over several, it would be a disenchant nobody makes.

local _, ns = ...

local DAY = 86400
local WEEK = 7 * DAY
local RECENT_MIN, LOGS_MAX = 50, 300        -- the last 7 days of logs if there are 50, else the last 300
local GAP_MAX, GAPS_MIN = 30, 10            -- seconds between disenchants that count as your pace; how many needed
local CACHE_SECS = 60

----------------------------------------------------------------------------------------------
-- What a disenchant gives, your pace, your own sales of materials
----------------------------------------------------------------------------------------------
local function Bracket()
  local _, def = ns.BuyBracket()
  return def
end
local function Yield(now, def)
  local list = ns.DB().entries or {}
  local function mine(e) return e.ilvl and e.ilvl >= def.lo and e.ilvl <= def.hi end
  local recent = 0
  for i = #list, 1, -1 do
    local t = list[i].t
    if type(t) ~= "number" or t <= now - WEEK then break end
    if mine(list[i]) then recent = recent + 1 end
  end
  local take = recent >= RECENT_MIN and recent or LOGS_MAX
  local sum, n, gaps, newer = {}, 0, {}, nil
  for i = #list, 1, -1 do
    local e = list[i]
    if not mine(e) then newer = nil               -- the pace is the time between two of the bracket in a row
    elseif take == 0 then break
    else
    take = take - 1
    local got = ns.Got(e)
    if next(got) then
      n = n + 1
      for id, c in pairs(got) do sum[id] = (sum[id] or 0) + c end
    end
    if newer and type(e.t) == "number" and type(newer.t) == "number" and e.char == newer.char then
      local g = newer.t - e.t
      if g > 0 and g <= GAP_MAX then gaps[#gaps + 1] = g end
    end
    newer = e
    end
  end
  for id, c in pairs(sum) do sum[id] = n > 0 and c / n or 0 end
  local secs
  if #gaps >= GAPS_MIN then
    table.sort(gaps)
    secs = gaps[math.floor((#gaps + 1) / 2)]
  end
  return sum, n, secs
end

-- Sold mails carry the item's name, not its ID. A name the game hasn't loaded yet comes back empty, and matching
-- "item 11174" against the mails found no sales at all. So: the three usual
-- materials have their names here; any other is asked for and left out until the game has it.
local KNOWN_NAMES = { [11137] = "Vision Dust", [11174] = "Lesser Nether Essence", [11177] = "Small Radiant Shard" }
local function MatName(id)
  local ok, n = pcall(C_Item.GetItemInfo, id)
  if ok and type(n) == "string" and n ~= "" then return n, true end
  if KNOWN_NAMES[id] then return KNOWN_NAMES[id], true end
  if C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
  return ns.ItemName(id), false
end
-- A small material sets a false pace: few shards are sold because few are made, and a shard can sit right at 10% of
-- the value. Only materials carrying a fifth or more of it count.
local OWN_SHARE_MIN = 0.20

-- How many of a material you hold: bags, bank, mail and your listings from TSM; bags and bank without it.
local function TSMCount(fn, s)
  if type(fn) ~= "function" then return nil end
  local ok, n = pcall(fn, s)
  return ok and type(n) == "number" and n or nil
end
local function Held(id)
  local api, s = TSM_API, "i:" .. id
  if type(api) == "table" then
    local bag = TSMCount(api.GetBagQuantity, s)
    local bank = TSMCount(api.GetBankQuantity, s)
    local mail = TSMCount(api.GetMailQuantity, s)
    local ah = TSMCount(api.GetAuctionQuantity, s)
    if bag and bank and mail and ah then return bag + bank + mail + ah, "tsm" end
  end
  local ok, n = pcall(C_Item.GetItemCount, id, true)
  return ok and type(n) == "number" and n or 0, "bags"
end

-- Your own sales by name, over the last 7 days.
local function OwnMail(now)
  local sold, oldest, mails = {}, nil, 0
  -- Newest last: only the last 7 days are read (the record can be long), and one older entry, so `days` is 7.
  local mail = ns.DB().mail or {}
  local from = #mail
  while from > 1 and not (type(mail[from].t) == "number" and mail[from].t <= now - WEEK) do from = from - 1 end
  for i = math.max(from, 1), #mail do
    local r = mail[i]
    if type(r.t) == "number" then
      oldest = oldest and math.min(oldest, r.t) or r.t
      if r.t > now - WEEK then
        local q = tonumber(r.q) or 1
        if r.k == "s" and r.n then
          sold[r.n] = (sold[r.n] or 0) + q
          mails = mails + 1
        end
      end
    end
  end
  local days = oldest and math.max(1, math.min(7, (now - oldest) / DAY)) or nil
  return sold, days, mails
end

----------------------------------------------------------------------------------------------
-- The figure
----------------------------------------------------------------------------------------------
local cache

local function Compute(now)
  local def = Bracket()
  local r = { t = now, mats = {}, br = def.lo, label = def.label }
  local yield, logs, secs = Yield(now, def)
  r.logs, r.secs = logs, secs
  if logs < 10 then r.why = "logs" return r end
  local total = 0
  for id, per in pairs(yield) do
    local p = per > 0 and ns.UnitPrice(id)
    if p then
      r.mats[#r.mats + 1] = { id = id, per = per, v = p * per }
      total = total + p * per
    end
  end
  if total <= 0 then r.why = "prices" return r end
  table.sort(r.mats, function(a, b) return a.v > b.v end)
  local ownSold, ownDays, ownMails = OwnMail(now)
  r.ownDays, r.ownMails = ownDays, ownMails
  for _, m in ipairs(r.mats) do
    m.share = m.v / total
    m.countsOwn = m.share >= OWN_SHARE_MIN
    if ownDays and m.countsOwn then
      local named
      m.name, named = MatName(m.id)
      if not named then
        r.unnamed = r.unnamed or m.id                               -- left out until the game has its name
      else
        m.own = (ownSold[m.name] or 0) / ownDays
        m.held, m.from = Held(m.id)
        local own = m.own / m.per
        if not r.own or own < r.own then r.own, r.ownSlow = own, m.id end
        if m.held > 0 and m.own > 0 then
          local days = m.held / m.own
          if not r.heldDays or days > r.heldDays then r.heldDays, r.heldSlow, r.heldFrom = days, m.id, m.from end
        elseif m.held > 0 then
          r.heldStuck = r.heldStuck or m.id                          -- held but none sold this week
        end
      end
    end
  end
  if r.own and secs then r.ownMinutes = r.own * secs / 60 end
  return r
end

local function Get()
  local now = time()
  if cache and cache.br == Bracket().lo and now - cache.t < (cache.unnamed and 5 or CACHE_SECS) then return cache end  -- a name on its way: soon
  local started = debugprofilestop()
  cache = Compute(now)
  cache.ms = debugprofilestop() - started
  local db = ns.DB()
  db.market = { t = now, br = cache.br, own = cache.own, secs = cache.secs, logs = cache.logs, ms = cache.ms,
                ownSlow = cache.ownSlow, ownDays = cache.ownDays, ownMinutes = cache.ownMinutes,
                heldDays = cache.heldDays, heldSlow = cache.heldSlow, heldFrom = cache.heldFrom,
                ownMails = cache.ownMails, unnamed = cache.unnamed }
  return cache
end

-- The lines for the board and chat.
local function Lines()
  local r = Get()
  local out = {}
  local function add(s) out[#out + 1] = s end
  if r.why == "logs" then
    add("Not enough " .. r.label .. " disenchants logged yet to know what one gives (" .. r.logs .. " of 10).")
    return out
  elseif r.why == "prices" then
    add("No material prices yet (Auctionator or TSM).")
    return out
  end
  if not r.ownDays then
    add("No sold mails recorded yet. Take your auction mail at the mailbox and this shows how many "
      .. "disenchants' worth you sell a day.")
    return out
  end
  local function mat(id) for _, x in ipairs(r.mats) do if x.id == id then return x end end end
  local function from(x) return x.from == "tsm" and "bags, bank, mail and listings" or "bags and bank" end
  local days = r.ownDays
  local span = days < 1.5 and "the last day" or string.format("the last %d days", math.floor(days + 0.5))
  local loading = r.unnamed and ("Waiting for the game to load " .. ns.ItemName(r.unnamed) .. "; it's left out until then.")
  if r.ownMails == 0 then
    add(string.format("No sold mails in %s, so this can't say what you sell a day. Take your auction mail at the "
      .. "mailbox.", span))
    if loading then add(loading) end
    return out
  end
  if not r.own then                                            -- every material that counts is still loading
    add(loading or "Nothing from your disenchants carries enough of their value to set a pace.")
    return out
  end
  local m = mat(r.ownSlow)
  local noneSold = r.own <= 0 and r.ownSlow
  if noneSold then
    add(string.format("No %s sold in %s (sold mails), so this can't say yet what you sell a day.", m.name, span))
    if m.held > 0 then add(string.format("You hold %d of it (%s).", m.held, from(m))) end
  else
    add(string.format("You sell about |cffffffff%d|r disenchants' worth a day: %s sets the pace (about %d sold "
      .. "a day, %.2f from each disenchant; sold mails, %s).", math.floor(r.own + 0.5), m.name,
      math.floor(m.own + 0.5), m.per, span))
    if r.ownMinutes then
      add(string.format("That's about |cffffffff%d minutes|r of disenchanting a day at your pace (%d seconds each).",
        math.floor(r.ownMinutes + 0.5), r.secs))
    end
    if r.heldDays then
      local h = mat(r.heldSlow)
      add(string.format("You hold about |cffffffff%.1f days|r of that: %d %s (%s).", r.heldDays, h.held, h.name, from(h)))
    end
  end
  if r.heldStuck and r.heldStuck ~= noneSold then
    local h = mat(r.heldStuck)
    add(string.format("%d %s held (%s), none sold in %s.", h.held, h.name, from(h), span))
  end
  if loading then add(loading) end
  add(string.format("How sure: %s, %s of sold mails. It's what you sold at your prices, counted when you "
    .. "took the mail; days with nothing listed count as none sold.",
    days < 3 and "rough" or (days < 7 and "fair" or "good"), days < 1.5 and "1 day" or
    string.format("%d days", math.floor(days + 0.5))))
  return out
end

function ns.MarketText() return table.concat(Lines(), "\n") end
function ns.MarketClear() cache = nil end
ns.MarketParts = { Get = Get }

ns.commands = ns.commands or {}
ns.commands.market = function()
  cache = nil
  for _, line in ipairs(Lines()) do ns.say(line) end
end

ns.loaded = ns.loaded or {}
ns.loaded.Market = true
