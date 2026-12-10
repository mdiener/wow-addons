# WoW Forever addons

Addons for World of Warcraft Forever (interface 16001). Each one lives in
`addons/<Name>/`, has its own README (linked below) and is released on its own.

| Addon | What it does |
|---|---|
| [AuctionDesk](addons/AuctionDesk/README.md) | Auction house helper: tooltip prices, your auctions with cancel-next, posting help, buying several at once, shopping list. Needs a market-data file from an outside collector for its price history; its README explains how to build one. |
| [BagExport](addons/BagExport/README.md) | Saves each character's bags, bank, gold and auctions to SavedVariables for outside tools. |
| [CastCoach](addons/CastCoach/README.md) | Combat coach: per-spell damage, healing, survival, cooldowns, leveling, and a rotation plan built from your own fights. |

## Install

Download the zip for an addon from [Releases](../../releases) and unzip it into
`World of Warcraft/_forever_/Interface/AddOns/`.

## Working on the addons

`main` only takes changes through pull requests, and every merge into `main` can
release.

1. Branch, change an addon (keep its `README.md` up to date), and raise `## Version:` in its `.toc`:
   patch (1.0.1) for fixes, minor (1.1.0) for features.
2. Open a PR. The `check` job runs a Lua 5.1 syntax check, makes sure every
   changed addon has a higher version than on `main`, and scans for private
   names (the repo is public).
3. Merge. The `release` workflow builds `<Addon>-<version>.zip` for every version
   that has no release yet and publishes it as release `<Addon>-v<version>`.

Locally (first copy `.env.example` to `.env` and set your game's AddOns folder,
and `LUAC` if `luac5.1` isn't on your PATH):

```
python scripts/addons.py check --base origin/main   # what the PR check runs
python scripts/addons.py build [Addon ...]          # zips into dist/
python deploy.py [Addon ...] [--dry-run]            # copy into the game's AddOns folder
```

`deploy.py` mirrors each addon folder into the game, but never touches
AuctionDesk's `Data.lua` and `ShoppingList.lua`, which a price tracker writes
there. Files in `scripts/release-extras/<Addon>/` are added to that addon's zip
(AuctionDesk ships empty example data files).
