# AutoFeed

<img src="Autofeed.png" alt="AutoFeed logo" width="160" align="right">

**One button to eat, drink, pot, and buff.** AutoFeed keeps a small set of self-updating macros pointed at the best consumables in your bags, so you never have to drag food, water, potions, or scrolls onto your action bars again. Built for **WoW: Forever**.

When a stack runs out, you level up, or you loot something better, the macros rewrite themselves. You place each button once and forget it.

## Features

- **Food & water** — picks the best item for your level (conjured first, optional), drains partial stacks, and can eat + drink on a single click.
- **Well Fed XP** — on Forever, Well Fed also gives +5% experience from kills. While you're leveling without the buff, the food macro eats buff food until it's up, then goes back to plain food, and eats buff food whenever it's all you have (optional).
- **Buff-food filter** — otherwise ignores Well Fed / stat food, so you save it for raids and dungeons.
- **Raw fish** — counts as food. A fish you know how to cook is saved for cooking: the food macro eats it raw only when it has nothing else to eat.
- **Healing & mana potions** — combat-safe macros that list your top 3 tiers, so if your best potion runs out mid-fight the next one fires (they share the cooldown, so only one is used). Choose **strongest-first** or **weakest-first** (drain the small ones, save the big).
- **Healthstone first** (optional, off by default) — with a Healthstone ready, the healing macro uses it before any potion, and a second press right after it is not a potion. In a fight, leave the button alone for a pause (3 seconds, or 2, 5, 8 or 10) and from the next press it is your potions for the rest of that fight. Every press during the pause starts it again, so hammering the button stays on the stone. The game can only count the pause roughly: changing target or pressing Shift, Ctrl or Alt makes it run out sooner. Right-click is a potion straight away. The pause can be switched off; then the potion is on right-click only until just after the fight, so a key press has no potion until then.
- **Scroll buffs** — cycles through your Scrolls of Stamina / Strength / Agility / Intellect / Spirit / Protection, showing the next buff you're missing and going blank once you're fully buffed. Always self-targeted, so you never buff a passerby.
- **Bandages** — a macro pointed at your best bandage (with the next tier as a fallback).
- **Exclude list** — a checklist of the potions and scrolls in your bags, and Healthstones while that setting is on; uncheck any and the macros never touch it (remembered by item).
- **Self-updating** — reacts to bag changes, level-ups, and buff changes; updates made during combat wait until the fight ends.

## The macros

AutoFeed can manage up to six per-character macros. They are **not** created automatically: each one costs a character macro slot, so you create only the ones you want. On a character with no AutoFeed macros yet, the welcome window opens once after login with a **Create** button for each; the settings page has the same buttons. Then drag them from **Esc → Macros** onto your action bars (one time):

| Macro | Does |
|---|---|
| `AutoFeed` | eat the best food |
| `AutoDrink` | drink the best water |
| `AutoHealPot` | use the best healing potion, or a ready Healthstone first if you turn that on (combat-safe) |
| `AutoManaPot` | use the best mana potion (combat-safe) |
| `AutoScroll` | use the next scroll buff you're missing |
| `AutoBandage` | use your best bandage |

## Getting around

- **The AutoFeed icon on the minimap** (behind the YippYapp button if you use several YippYapp addons): click it to open AutoFeed's settings, where the Create-macro buttons are. The addon compartment does the same.
- `/autofeed` (or `/af`) — open the settings
- `/autofeed welcome` — open AutoFeed's page in the YippYapp welcome window
- `/autofeed status` — show what each macro currently points at, and whether you're Well Fed
- `/autofeed update` — rescan your bags and rewrite the macros now

## Settings

Click the AutoFeed icon, or use `/af`, to open AutoFeed's settings in the YippYapp window (Blizzard's **Options → AddOns → YippYapp** has a button for it too). There you can turn each macro on or off, save or eat buff food, put conjured items first, combine eat + drink into one button, choose the potion order, put Healthstones first with or without the pause, hide the macro names under AutoFeed's buttons on Blizzard's action bars, and exclude specific potions and scrolls.

## Part of YippYapp

AutoFeed works fully on its own. It is also part of **YippYapp**, a family of addons for WoW: Forever that work even better together:

- **BuffWarden** shows the class buffs you and your group are missing. Together they cover your buffs: BuffWarden the class buffs, AutoFeed the food and scroll buffs from your bags.
- **Guildhall** is your guild's crafting directory: see which guildie can cook the buff food or brew the potions your macros use.
- **Skillwright** plans the cheapest route to max profession skill, from the game's own recipe data.
- **Campfire** shows which guildies are nearby: how far away, in which direction, and a one-click whisper.

Installed together, they share one minimap button and one window (`/yippyapp`) that holds the welcome pages and every addon's settings.

## Installation

1. Download and unzip into the Forever client's `Interface/AddOns/` folder.
2. Make sure the folder is named `AutoFeed` and contains the `.toc`.
3. Restart the game. On a character without AutoFeed macros, the welcome window opens so you can create the ones you want.

## Notes

- Item detection (food vs. potion, scroll buffs) is tuned for an **English (enUS)** client. Other locales may need pattern adjustments — open an issue.
- Each managed macro uses one per-character macro slot. Turn off the ones you don't use.
- The Classic Era version of AutoFeed lives in its own repository: https://github.com/vBaustad/AutoFeed-Classic

## License

MIT — see [LICENSE](LICENSE).
