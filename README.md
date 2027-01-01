# Disenchant Dealer

Called Disenchant Tally up to 1.1.6. The folder and the saved data keep the old name.

An addon for WoW Forever (1.60.1) that logs every disenchant and shows what gear is worth to disenchant.

- **Log and statistics:** each item, what came out, whether an Arcane Salvager was down, what you paid and the profit.
- **Tooltips:** what a piece of gear disenchants for, after the auction house cut, with and without the Salvager.
- **Disenchant bar:** one button for the next item worth disenchanting. One click, one disenchant.
- **Buy panel:** opens at the auction house, searches your list and offers the cheapest listings under your limits, one
  purchase at a time.

Nothing is bought or disenchanted without your press.

## Install

1. Copy the `DisenchantTally` folder into `World of Warcraft\_forever_\Interface\AddOns`.
2. Restart the game and type `/ddealer` (the old `/dtally` still works).

For prices you need Auctionator or TradeSkillMaster (TSM). It is made for the English client.

The limits count on an Arcane Salvager and are estimates, not a promise of profit. The full guide is in
[DisenchantTally/README.txt](DisenchantTally/README.txt).

## License and credits

Free software under the GNU General Public License, version 3 ([LICENSE](LICENSE)). Written with Claude, Anthropic's AI.

It includes work by others:

- [Pint's Disenchant](https://github.com/Pints-Addons/PintsDisenchant) by Jake (Pint's Add-ons), GPL v3: the list of items
  that can't be disenchanted, with data from [CMaNGOS classic-db](https://github.com/cmangos/classic-db) (GPL v3), and part
  of the disenchant bar's code, adapted.
- Disenchantry by x_Raven_x and Rakuga, MIT ([license](DisenchantTally/LICENSE-Disenchantry.txt)): the standard odds, the
  Salvager buff's spell ID, a list of wands, and the code that fills the materials table, adapted.
- ["Disenchanting tables" on Warcraft Wiki](https://warcraft.wiki.gg/wiki/Disenchanting_tables), by its contributors,
  [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/): where Disenchantry's odds come from.

All credits, with what was changed, are in the [guide](DisenchantTally/README.txt).

World of Warcraft and its item names and data belong to Blizzard Entertainment. This addon is not made or endorsed by Blizzard.
