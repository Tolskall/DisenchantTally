Disenchant Dealer 1.1.12, for WoW Forever (1.60.1)
(Called Disenchant Tally up to 1.1.6. The folder, your saved data and your keys keep the old name, and the old command /dtally still works.)
by Tolskall

Logs every disenchant (the item, what came out, whether an Arcane Salvager was down), shows what gear is worth to
disenchant on its tooltip, gives you a one-button disenchant bar, and a buy panel at the auction house that offers the
cheapest listings under your limits, one click for each purchase.

INSTALL
  Put the DisenchantTally folder in World of Warcraft\_forever_\Interface\AddOns and restart the game.
  For prices you need Auctionator or TradeSkillMaster (TSM). Without one, tooltips show materials only and the buy panel
  has little to go on. Made for the English client; not tried on others.

START HERE
  Type /ddealer, or middle-click the minimap icon: a board with a button or tick box for everything, each with a line
  saying what it does. Minimap icon: left-click opens the disenchant bar, right-click the statistics.
  Keys: Esc > Options > Key Bindings > AddOns > Disenchant Dealer.

THE DISENCHANT BAR
  Shows the next item worth disenchanting, its value and how many are queued. Left-click disenchants it, right-click
  blocks it (it stays in your bags). One click, one disenchant: the game requires a press for each cast. Hold Shift for
  the item's full tooltip. Paused in combat. The arrow in the bar's top left corner opens this session's statistics under it,
  live. Drag the bar by its left side or its edges.
  Kept back: items that sell for more than their materials, epics (and blues, if you choose), anything above an item
  level you set, items you block, and items that can't be disenchanted. /ddealer protect list says what and why.

TOOLTIPS
  What a piece of gear disenchants for after the 5% auction house cut, with and without the Salvager. It uses your own
  logs once there are 10 for that kind of item, else Disenchantry's samples if you have that addon, else the standard
  odds. With the Salvager the standard odds get one more dust or essence at the top of the roll.

ARCANE SALVAGER
  Noticed from its buff. You are warned when the buff goes while you are disenchanting. The bar and the board show the
  minutes left on the one you placed and the camp cooldown, and the bar can place the next one with a click.

THE BUY PANEL
  Opens beside the auction house and searches your buy list once. The big button names the cheapest listing under its limit: left-click buys
  it, right-click skips it. Nothing is ever bought without your press, and one press buys one item.
  The button works as soon as the cheapest listing of all is known, usually before the search is done: the rest is looked up while
  you aren't buying, so the button greys for about half a second now and then. It waits for the answer to each purchase before the next one. After a purchase
  the auction house itself is busy for about a second and a half, half of it with a refresh of its own. The button comes back
  as soon as your purchase is confirmed (answered, and "purchased" or your gold gone by exactly its price), for a moment: a
  click then goes before that refresh. While you buy, other addons' question for your own auctions waits: it goes out once, 2
  seconds after your last purchase or at your next mouse click off the panel, so their list of your auctions is that much later. If you miss the moment, the button comes
  back once the refresh is through. The auction house drops such an early click now and then: nothing is bought, and the
  panel says to click again. If the game ignores a click, the panel notices at once and looks the item up again.
  If a listing was found over a minute ago, the first click looks it up again and the next one buys it.
  The list: each item's cheapest price, and how far that is under or over its limit. The row with the gold bar is the one on
  the big button; grey rows are over their limit. The mouse on a row shows its whole line. With nothing to buy the big button is grey, and a click on it looks again.
  Over the list: how the most to pay for green armor comes about, a line for each step; the weapons' limit is in grey under it. "Marked item" beside that is the limit of the item on the big button, when it is neither of the two.
  Level brackets: five buttons (26-30 to 46-50) pick what to buy, on the panel and on the board's Buy panel tab. Each has
  its own list, limits and "any green" box.
  "No search", beside the levels: the panel stays open and searches nothing until you click a level. The auction house
  opens on the button you left it on. Items of that level's list that you look up in the auction house window
  yourself still show up on the panel when they are under your limits; an offer over a minute old is looked up once
  more when you click it.
  Under the big button: each dust, essence and shard the chosen level's items can disenchant into: how much of
  it one green armor gives on average, times its price now, and what that adds. Their total is the first line over the list. The mouse
  on one says its 3-day average and where the amount comes from: your own log once it has 100 of that kind, else
  Disenchantry's samples if you have 100 of those, else the standard odds; always with a Salvager down. "Not in this sum": armor doesn't
  give it, or your log has none from armor yet. One without a price says "no price yet".
  Each search looks these prices up at the auction house first. If none is for sale, Auctionator's price is used,
  then TSM's; the mouse on it says which. If one gets no answer, what needs it isn't offered. Click one to open it in the auction house's own window, ready to buy.
  "Pause search while I shop" (the board's Buy panel tab, off at the start): the search stops as soon as you search or open
  something in the auction house yourself. One click on the big button carries on, and so does turning the box off.
  YOUR OWN VALUES. These are only starting points; change them on the board:
    - Buy panel tab: the most to pay for armor (starts at 70s) and weapons (2g), for each bracket
    - Items tab: add or remove items, each with its own limit if you like
    - "Also any green": also looks for other greens of the bracket: the first pages of results, then the 30 that look
      furthest under their limit; no wands
  The starting lists come from the prices of one realm, so check them against yours. At 46-50 the 70s limit is under most
  of the starting list: raise "Most for armor" there if you want to buy in that bracket.
  When an update adds items to a starting list, they join yours once: your own items and limits stay, and one you remove
  stays off.
  If an addon called DisenchantLog is on too, this panel stays closed and leaves the auction house to that one.
  LIMITS COUNT ON AN ARCANE SALVAGER. Without one you get less from each item, so set lower limits or you can lose money.
  The most it pays is the lower of two sums for what an item gives with a Salvager down: its reagents at today's prices, less the 5%
  cut and then 10% for your profit; and its reagents at their 3-day average prices, less the cut only. It is never more than your own maximum. They are estimates, not a promise of profit.
  With no price addon, or no prices yet, 41-45 falls back to 45s for armor and 1g 20s for weapons; the other brackets
  offer nothing until there are prices.
  If another addon, or you in the auction house window, searches at the same moment, the panel lets that search finish
  first and asks again when an answer may not be its own: some seconds longer, up to about a minute if the other one
  never stops. A row then says "no answer": search again once it's done.
  Buying in the auction house's own window during a search: the search waits while that window asks "Buyout auction for".
  Its Accept button can be grey for a moment while the item is loaded again. If the auction is gone, or no answer comes
  within about 10 seconds, the question closes and a chat line says so.
  The search goes on while your mouse is on the auction list; click the list to use it during a search.

RECORDS
  Statistics: this session, today, all time and by level, with what you paid and the profit. By level also shows what the
  last 7 days' disenchants made, for each level from 26-30 to 46-50.
  Mailbox record (/ddealer mail): auction purchases and sales, read from the receipts when you take the mail;
  the last 10,000 (50,000 up to 1.1.1; older ones are dropped).
  What you sell a day: from your sold mails over 7 days, how many disenchants' worth you sell. A material carrying a
  fifth or more of a disenchant's value counts; the slowest seller sets the pace.
  Gold record: every gold change with its reason, the last 10,000 (50,000 up to 1.1.1). The gold line on the board's Main tab shows your gold
  and the last 24 hours; click it for where it came from and where it went (/ddealer gold puts it in chat).

YOUR DATA
  Everything stays on your computer, in WTF\Account\<account>\SavedVariables\DisenchantTally.lua. The addon sends nothing
  to anyone. That file holds your characters' names, purchases and gold, so look through it before you share it.

IF SOMETHING GOES WRONG
  /ddealer errors lists errors the addon has hit; /ddealer selftest checks that everything it uses is there. Put both in a
  bug report, with the version above.

COMMANDS (the board has a button for nearly all of them)
  /ddealer bar, stats, session, session new, undo, minimap, tooltip, quiet, bartip short|off|full
  /ddealer block, blocked, unblock [item|all], protect [list|price|blues|epics|ilvl <number>]
  /ddealer placed, salvager, salvwarn, salvplace, buffs, barprofit, barmail
  /ddealer buy, buy list, buy add <item> [price], buy remove <item>, buy limit [weapons] <price>, buy auto, buy wide,
         buy pause, buy reset
  /ddealer mail, market, gold, selftest, new, errors, errors clear

LICENSE AND CREDITS
  Disenchant Dealer is free software under the GNU General Public License, version 3 (LICENSE.txt). You may use, change and
  share it under that license; it comes with no warranty. It was written with Claude, Anthropic's AI.

  Code and data from others:
    - NoDE.lua, the list of items that can't be disenchanted, is from Pint's Disenchant by Jake (Pint's Add-ons), GPL v3:
      https://github.com/Pints-Addons/PintsDisenchant . Its data is from CMaNGOS classic-db, GPL v3:
      https://github.com/cmangos/classic-db . Changed: see the top of the file.
    - Part of the disenchant bar's code (Queue.lua) is adapted from Pint's Disenchant by Jake (Pint's Add-ons), GPL v3,
      same address: the checks whether an item is still in its slot, whether it was just disenchanted and whether you are
      still casting or looting, what a click does with those checks, and the block after two refusals.
      Changed by Tolskall in December 2026.
    - The standard odds table, the Salvager buff's spell ID and the list of Forever wands that can't be disenchanted are
      from Disenchantry by x_Raven_x and Rakuga, MIT (LICENSE-Disenchantry.txt).
    - The code that fills the materials table in the statistics window (FillRows in StatsWindow.lua) is adapted from
      Disenchantry too, same license. Changed in December 2026.
    - Disenchantry's odds come from "Disenchanting tables" on Warcraft Wiki, by its contributors, CC BY-SA 4.0:
      https://warcraft.wiki.gg/wiki/Disenchanting_tables (license: https://creativecommons.org/licenses/by-sa/4.0/).
      Changed: rearranged for this addon, with Forever's essence for weapons of item level 21-30 added.
  Ideas and findings, no code: more of the bar's ways of working are from Pint's Disenchant; the windows' look and the
  statistics layout follow Disenchantry; the essence that weapons of item level 21-30 give was noted by KorwinEconomy
  (handmade0octopus, MIT); one click for each purchase was seen in Blackthornes Tradeskills; locking the buy button
  while a click waits is HouseLedger's idea (j1d2, Apache 2.0). Numbers like 0.24.2 in the code's comments are
  versions of the addon this one was made from.

  World of Warcraft and its item names and data belong to Blizzard Entertainment. This addon is not made or endorsed by
  Blizzard.
