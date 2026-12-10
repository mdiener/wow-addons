# BagExport

Saves what each of your characters owns (bags, bank, gold and the auctions they
have up) into the game's SavedVariables, so an outside tool can read it. Use it
to feed a price tracker, an inventory sheet or a profit calculator with what you
actually hold, without typing it in.

It only reads. It never moves items, never calls a protected function, and has no
window. Addons can't reach the network, so the data leaves the game only through
the SavedVariables file the game writes when you log out or `/reload`.

For WoW Forever (interface 16001). It also falls back to the old (pre-retail)
auction functions where the retail ones are missing.

## Install

Unzip into `World of Warcraft\_forever_\Interface\AddOns\`, so you have
`AddOns\BagExport\BagExport.toc`. Log in with each character once.

## In game

`/bagexport` refreshes the bags and prints a summary for the current character:
items in your bags, when the bank and the auctions were last seen, and your gold.

What is refreshed when:

| Data | Refreshed |
|---|---|
| Bags, gold, level | at login, whenever your bags or gold change |
| Bank | while the bank is open (open it once per character, and again after changes) |
| Your auctions | when you open the auction house, and when your auction list changes there |

Anything not refreshed keeps its last value, with a timestamp, so a character you
haven't logged into for a week still shows what it had then.

## The file it writes

`WTF\Account\<ACCOUNT>\SavedVariables\BagExport.lua`, one file for the whole
account, written by the game at logout or `/reload` (not while you play). It is
plain Lua: tables, strings, numbers and booleans only, so any Lua parser (or a
small hand-written one) can read it.

```lua
BagExportDB = {
  version = 1,                       -- goes up when this layout changes
  chars = {
    ["First Last"] = {               -- Forever names have a first and a last name;
                                     -- just "First" where there's no last name
      name = "First", surname = "Last",
      realm = "...", faction = "Horde", class = "PRIEST", level = 24,
      money = 1234567,               -- copper
      updated = 1796938290,          -- unix seconds of the last bags/gold update
      bagCount = 212,                -- items in bags, all stacks added up
      bags = {
        [2589] = { count = 40, boundCount = 0, bound = false,
                   name = "Linen Cloth", link = "|cffffffff|Hitem:2589::...|h[Linen Cloth]|h|r",
                   quality = 1 },
      },
      bank = { ... }, bankCount = 90, bankUpdated = 1796930000,   -- same shape as bags
      auctions = {
        { itemID = 2589, name = "Linen Cloth", link = "...", count = 20,
          buyout = 25, bid = nil, timeLeftSeconds = 86000, sold = false },
      },
      auctionsUpdated = 1796938000,
      auctionsZone = "Orgrimmar", auctionsSubZone = "",   -- where that AH is
    },
  },
}
```

**Items** (`bags`, `bank`) are keyed by item ID, with every stack of the same item
added together:

| Field | Meaning |
|---|---|
| `count` | how many you have |
| `boundCount` | how many of them are soulbound (can't be sold or mailed) |
| `bound` | `true` when every copy is bound |
| `name`, `link`, `quality` | from the first stack seen; `quality` is 0 (poor) to 5 (legendary) |

What you can sell is `count - boundCount`.

**Auctions** are your own listings, one entry per auction:

| Field | Meaning |
|---|---|
| `itemID`, `name`, `link` | the item |
| `count` | items in that auction |
| `buyout` | copper. **Per unit** for commodities (stackable goods the AH sells by quantity), **for the whole auction** for everything else |
| `bid` | current bid in copper, if any |
| `timeLeftSeconds` | seconds left (retail-style AH); older clients give `timeLeft` = `"short"` … `"very long"` instead |
| `sold` | `true` for an auction that has sold and is waiting for its money |

`auctionsZone` / `auctionsSubZone` tell you which auction house the list was read at.
Booty Bay, Gadgetzan and Everlook are the neutral (Blackwater) house; anywhere
else it's your faction's house.

## Notes

- Bank data covers the character bank and its bags. An account-wide bank, where a
  client has one, is left out.
- Values the game hides from addons (some are "secret" on this client) are left
  out rather than guessed.
- A tool that reads the file should check `version` and stop if it's higher than
  the one it was written for.
