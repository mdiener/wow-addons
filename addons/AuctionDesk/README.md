# AuctionDesk

An auction house helper for **WoW Forever** (interface 16001, the retail-style
`C_AuctionHouse` API). It shows your own price data in the game, lists your
auctions with a cancel-next button, helps you post at the right price, buys several
of an item at a time, and opens a per-house shopping list.

Every buy, cancel and post is **one click → one action**: nothing runs from timers or
loops, searches go one at a time and wait whenever the game says to slow down, and
there are no full-AH scans. Addons can't reach the network, so market data comes in
through two Lua files that your own tool writes (see "Files your tool writes").

## What you need

AuctionDesk does **not** collect market history itself, and it can't download any:
WoW addons have no network access. Its market numbers (usual price, sales per day,
average sale price) come from `Data.lua`, a file that a program **outside the game**
writes into the addon folder. The zip ships an empty example.

So to get everything out of it you need a small collector of your own that:

1. downloads the auction house snapshots from Blizzard's Game Data API about once
   an hour (free; see "Getting market data" below),
2. keeps a few days of history and works out the numbers per item, and
3. writes them to `AddOns\AuctionDesk\Data.lua` in the format below.

The game reads that file only at login or `/reload`.

**Without `Data.lua`** AuctionDesk still works from live AH searches: My Auctions
(undercut checks, cancel-next), Post (live lowest price, break-even, one-click
posting) and Buy (quantity buys, buy-next). What you lose: the market lines in item
tooltips, the usual-price fallback when posting, the default price cap and
"% of usual" in Buy, and the bag list's sort by worth. What you paid and your
break-even come from AuctionDesk's own records and work either way.

`ShoppingList.lua` is optional too: write it if you want a "buy these here" list
to pop up at a given auction house.

## Install

1. Copy the `AuctionDesk` folder into `World of Warcraft\_forever_\Interface\AddOns\`.
2. Point your collector at `AddOns\AuctionDesk\Data.lua` (and, if you use it,
   `ShoppingList.lua`). The shipped ones are tiny examples; overwrite them.
3. Log in, or `/reload`. The game reads `Data.lua` and `ShoppingList.lua` **only at
   login or `/reload`**; rewrite them as often as you like, then reload.

Updating AuctionDesk: replace every file except `Data.lua` and `ShoppingList.lua`,
or your collector's next run will put them back anyway. Your purchase records live
in SavedVariables and aren't touched.

## In game

The panel opens next to the auction house (and closes with it). There's also a
minimap button: left-click opens the panel; right-click opens a menu with every page,
setting and "Price data info".

| Command | What it does |
|---|---|
| `/ad` or `/auctiondesk` | open or close the panel |
| `/ad auctions` · `/ad post` · `/ad buy` | open that page |
| `/ad shop` | open or close the shopping list |
| `/ad data` | which house you're at, and how old the price data is per house |
| `/ad tooltip` | prices in item tooltips on/off |
| `/ad spread` | the other house's usual price in tooltips on/off |
| `/ad auto` | open with the auction house on/off |
| `/ad dock` | dock the panel beside the auction house again (shift-drag undocks it) |
| `/ad shopauto` | open the shopping list with the auction house on/off |
| `/ad minimap` | show or hide the minimap button |

**My Auctions.** Each of your auctions against everyone else's live lowest price.
"Check prices" searches once per item. Statuses:

- **lowest**: you're the cheapest.
- **undercut**: someone is cheaper.
- **behind N**: you're at the lowest price, but N units at that price were listed
  *after* yours. At the same price the newest listing sells first, so they sell before
  you. AuctionDesk tells newer from older by auction ID: the server numbers auctions in
  the order they're posted.
- **newest**: you're at the lowest price and nobody listed there after you.
- **tied**: your units share a search row with other sellers' at the same price (the
  game can merge stackables per price), so the order inside it can't be read, and
  AuctionDesk didn't see you post either. If it did see you post, it compares how many
  others were at your price then and now instead.

Undercut and "behind" rows are ticked; "Tick undercut" redoes that and "Untick all" clears
every tick. "Cancel next" cancels one ticked auction per click. The row
reads "cancelling" until the game confirms, then just that row goes; the rest of the
list stays where it is.

**Post.** Your bags, sorted by worth. While you post an item the order holds, so rows
don't slide as its stack shrinks; it re-sorts once that item is all posted. A yellow "!"
marks items your shopping list planned to sell here at a price more than 3% off the lowest
listing; the item's detail shows that price and "List price" uses it. Pick an item: it searches the live price and
suggests one by this rule: match the lowest price (never undercut); if the lowest is
under your break-even, match the cheapest listing that pays; else the usual price;
else hold. The quantity starts at the most you can post. "Check price" searches again
and resets the suggestion. One click posts; if the game asks to confirm, click again.

**Buy.** Search, pick an item, set a price cap (starts at the usual price).
Stackables: "Get price for N", then "Buy N for X" (two clicks, the game's quote in
between). Gear: "Buy next for X" buys the cheapest auction under the cap, one per click.

**Shopping list.** When you open an AH that has a list in `ShoppingList.lua`, a window
shows what to buy there: names you can select and copy, how many you've bought of
how many, the price cap, and a Find button that opens it in Buy with the cap and the
quantity still to buy. "Text view" shows the names as one copyable text block.

**Tooltips.** Usual price, lowest price, average sale price, how fast it sells, what
you paid, postage, and your break-even at the house you're at. The lowest price is
**live** ("Lowest now", with how long ago it was checked) once you've searched the
item at this auction house in any tab; until then it's the one from the last snapshot.

**Live beats snapshot everywhere.** Every search (My Auctions' price check, Post,
Buy) is remembered per item for the auction house you're at, and every tab and
tooltip uses it instead of `Data.lua`'s `min`, unless a newer snapshot has arrived since.

**What it records** (account-wide SavedVariables, see below): every buyout you make
(through AuctionDesk or the default UI), every mail you send with attachments (for
postage), and how many other auctions were at your price when you posted.

## Break-even

Per unit, at the house you're selling at:

```
cost       = (sum paid for the units + postage on mail between your own characters)
             / units bought                       -- last 30 days, all houses pooled
break-even = max(cost, vendor sell price) / (1 - cut)
```

- **cut**: 5% at the Horde and Alliance houses, 15% at the neutral house (Blackwater:
  Booty Bay, Gadgetzan, Everlook). `Data.lua` may give it per house (`cut`).
- **postage**: 30c per filled attachment slot (the game's `GetSendMailPrice()` divided
  by the attachments), so a 20-stack adds 1.5c per unit. It counts only when the
  recipient is one of your characters (any character that has run AuctionDesk).
- **deposit**: not included. You get it back when the item sells and lose it only
  when the auction expires; the Post page shows it separately.
- **vendor price**: if a vendor pays more than your cost, the vendor price is the floor.

Example: 10 bought at 117 for 15c each, mailed in one stack (30c), sold at 111:
(150 + 30) / 10 / 0.95 = **19c**.

## Auction houses

| House | ID | Cut |
|---|---|---|
| Horde | 114 | 5% |
| Alliance | 111 | 5% |
| Neutral (Blackwater) | 117 | 15% |

These are the house IDs of Blizzard's Game Data API for WoW Forever, US, Normal
realms. 114 has been checked against in-game listings; 111 and 117 follow from how
the houses are grouped (see "Getting market data"). Your faction's house comes from
your character's faction. The neutral house is
detected by town (Booty Bay, Gadgetzan, Everlook, by name on English clients), with
the zones' map IDs as a fallback for other client languages. That fallback hasn't been
tested yet: on a non-English client, open a neutral AH and run `/ad data`; its first
line names the house AuctionDesk thinks you're at.

**If your IDs differ**, set them in `Data.lua` (no code change needed):
`houses = { [<id>] = { faction = "Horde" | "Alliance" | "Neutral", ... } }`.
Otherwise the defaults live in `ns.HOUSES` at the top of `Core.lua`.

## Getting market data

Everything here is Blizzard's public **Game Data API**. Blizzard hasn't documented
the Forever parts yet; what follows was worked out by players (US, late 2026), so
check it against your region.

### Access

1. Create a free API client at <https://develop.battle.net/access/clients>. No user
   login or account linking is needed.
2. Get a token (OAuth client credentials):
   `POST https://oauth.battle.net/token` with `grant_type=client_credentials` and
   HTTP Basic auth (client id : client secret). It lasts about 24 hours
   (`expires_in`); get a new one on a `401`.
3. Send it on every call: `Authorization: Bearer <token>`.

Host: `https://us.api.blizzard.com` (other regions: `https://{region}.api.blizzard.com`).
Limits: 100 requests a second and 36,000 an hour per client. Auctions need only a
few calls an hour; throttle bulk item lookups and back off on `429`.

### Auction houses

Auction calls take `namespace=dynamic-forever-us` and no locale (they contain no names).

| Call | Returns |
|---|---|
| `GET /data/wow/ruleset/index` | the rulesets |
| `GET /data/wow/ruleset/{ruleset}/auctions/` | the houses (the trailing `/` is required) |
| `GET /data/wow/ruleset/{ruleset}/auctions/{house}` | gear and other non-stackable items |
| `GET /data/wow/ruleset/{ruleset}/auctions/{house}/commodities` | stackable goods |

Every ruleset ID returns the same list of houses, so any valid one works (1 does).
On US the houses come in groups of three (Alliance, Horde, Blackwater):
110/113/116, **111/114/117**, 112/115/118 (empty), 119/120/121, 123/124/125.
Normal realms are 111 / 114 / 117. The other groups aren't mapped yet (PvP is
probably 110/113/116). If yours differ, see "Auction houses" above.

### What a snapshot holds

All prices are copper. Every auction has `id`, `item.id`, `quantity` and `time_left`
(`SHORT`, `MEDIUM`, `LONG`, `VERY_LONG`).

- **Commodities:** `unit_price` is **per unit**. No `buyout`, no variants.
- **Items:** `buyout` is for the **whole auction**, so the unit price is
  `buyout / quantity`. `bid` is optional; skip auctions without a buyout for pricing.
  `item.bonus_lists` (sometimes `item.modifiers`) tell random-suffix variants
  ("of the Bear") apart. `Data.lua` is keyed by item ID only, so merge them or
  leave noisy gear out.
- An item ID is in one feed or the other. If one ever appears in both, use the
  commodity row.

### Polling

Each house is one shared snapshot that changes about **once an hour**; polling
faster returns the same data. The minute it changes drifts after restarts. The
`Last-Modified` header is the snapshot time: send it back as `If-Modified-Since`
and you get `304 Not Modified` with no body (snapshots are several MB). A pattern
that works: wake shortly before last `Last-Modified` + 1 hour, check every 30
seconds until it changes, then wait again.

### Working out the numbers

Keep at least 7 days of hourly snapshots per house, then per item ID:

- **Per snapshot:** listed units, auction count, lowest unit price, and the
  **p10**: the unit price that 10% of the listed units are cheaper than (sort the
  units by price, take the one at 10%).
- **`usual`:** the median of the hourly p10 values over 7 days.
- **`min`, `qty`, `listings`:** from the newest snapshot.
- **Sales (`spd`, `avg`):** compare each snapshot with the one before. Auction IDs
  stay the same between snapshots; a partial commodity buy just lowers `quantity`.
  An auction that's gone (or shrank) while its last `time_left` couldn't have run
  out was bought or cancelled. Roughly the least time left per band: `SHORT` 0 h,
  `MEDIUM` 0.5 h, `LONG` 2 h, `VERY_LONG` 12 h. Count it as a sale when it was at
  the cheap end of the book (about at or below `usual`): sellers rarely cancel those.
  `spd` = sold units ÷ hours covered × 24; `avg` = sold value ÷ sold units.
- **`book`:** units listed now at or under `usual` ÷ (`spd` × 0.5).

Then write `Data.lua` (next section) after each new snapshot.

### Item names and vendor prices (optional)

`GET /data/wow/item/{itemId}?namespace=static-forever-us&locale=en_US` gives `name`,
`quality`, `item_class`, `level` and `sell_price` (vendor price, copper). Without
`locale`, `name` is an object with every language. Many Forever item IDs return
`404` here (about two thirds of those seen on the AH in late 2026); cache the misses.
If every static call fails, the namespace may need the current build, e.g.
`static-1.60.1_70399-forever-us`. AuctionDesk doesn't need names in `Data.lua`; the
game knows them. They're only useful for your own tool and for `ShoppingList.lua`.

## Files your tool writes

Both are plain Lua files in the addon folder. Write them **atomically**: write to a
temp file in the same folder, then rename it over the old one, so the game never reads a
half-written file. Use UTF-8, and escape `\` and `"` in strings.

### Data.lua: `AuctionDeskData` (version 1)

```lua
AuctionDeskData = {
  version = 1,
  generated = 1796938290,            -- unix seconds when the file was written
  houses = {
    [114] = {
      name = "Horde",                -- shown in the panel and tooltips
      faction = "Horde",             -- optional: "Horde" | "Alliance" | "Neutral" (sets the house ID)
      snapshot = 1796938196,         -- unix seconds of the newest AH snapshot behind this data
      cut = 0.05,                    -- the AH cut as a fraction (optional; default 0.05, neutral 0.15)
      items = {
        -- [itemID] = "usual,min,qty,listings,spd,avg,book"
        [2589] = "27,20,18078,492,533.5,27,0.2",
        [2073] = "11000,9000,3,3,0.8,10500,2.5",
        [12037] = ",,0,0,,,",        -- known item, nothing known yet: every field may be empty
      },
    },
    [117] = { name = "Blackwater", faction = "Neutral", snapshot = 1796938196, cut = 0.15, items = {} },
  },
}
```

Items are keyed by **item ID only** (gear suffix variants merged). Each value is
one string of seven comma-separated fields. **Prices are copper per unit.** Write a
field empty (`""` between the commas) when it's unknown; never write `nil` or `NaN`.

| # | Field | Type | Meaning | How we compute it | Empty when |
|---|---|---|---|---|---|
| 1 | `usual` | integer copper | the normal asking price | median, over the last 7 days, of each hourly snapshot's **10th-percentile listed unit price** (p10: 10% of the listed units are cheaper) | never seen listed in the window |
| 2 | `min` | integer copper | cheapest listing right now | lowest unit price in the newest snapshot | not listed in the newest snapshot |
| 3 | `qty` | integer | units listed now | sum of quantities in the newest snapshot | never empty; `0` |
| 4 | `listings` | integer | auctions listed now | auction count in the newest snapshot | never empty; `0` |
| 5 | `spd` | number, 1 decimal | units sold per day | units that disappeared between snapshots and were probably bought (cancellations filtered out), over the 7-day window, ÷ hours covered × 24 | no snapshot coverage |
| 6 | `avg` | integer copper | average price buyers paid | sold value ÷ sold units over the window | nothing sold |
| 7 | `book` | number, 1 decimal | days of stock at the usual price | units listed now at or under `usual` ÷ (`spd` × 0.5); the 0.5 is a haircut so it doesn't overstate how fast things sell | no `usual` or nothing sold |

What AuctionDesk uses them for: `usual` (tooltips, Buy's default price cap, Post's
fallback price, the bag list's worth); `min` (the lowest price until you've searched the item live);
`qty` (tooltips); `spd` (Sold/day, tooltips); `avg` (tooltips, Post's fallback when
there's no `usual`); `book` (tooltips). `listings` is carried but not shown yet.
Live searches always win over the file once the AH answers.

Keep it to items that matter if size is a concern: three houses × ~7,600 items is
about 1.1 MB and loads in well under a second.

### ShoppingList.lua: `AuctionDeskShopping` (version 1)

```lua
AuctionDeskShopping = {
  version = 1,
  generated = 1796921002,            -- unix seconds; a NEW value resets the "bought" counts
  houses = {
    [117] = {
      note = "Round for 111: mail everything to your seller.",   -- optional, shown at the top
      items = {
        { itemID = 2589, name = "Linen Cloth", qty = 200, maxPrice = 25,
          postHouse = 111, postPrice = 40, note = "Post 111 at 40c" },
        { itemID = 2073, name = "Dwarven Hatchet", qty = 1, maxPrice = 9500 },
        { itemID = 12037, name = "Mystery Meat" },               -- qty and maxPrice optional
      },
    },
  },
}
```

| Field | Required | Meaning |
|---|---|---|
| `version` | yes | `1` |
| `generated` | yes | unix seconds. AuctionDesk counts purchases toward `qty` until this changes; a new value starts a fresh count |
| `houses[id]` | | one list per house ID; a house with no list (or no items) opens no window |
| `houses[id].note` | no | text shown under the title |
| `items[i].itemID` | yes | item ID (Find matches on it) |
| `items[i].name` | yes | the exact name as the AH search should get it (copyable) |
| `items[i].qty` | no | how many to buy; the row shows "bought/qty" and greys out when done |
| `items[i].maxPrice` | no | highest price to pay, **copper per unit**; becomes Find's price cap |
| `items[i].postHouse` | no | house ID where you plan to sell it |
| `items[i].postPrice` | no | planned selling price there, **copper per unit**. Post shows it and flags the item when it's more than 3% off the lowest listing |
| `items[i].note` | no | shown in the row's tooltip. Without `postHouse`/`postPrice`, a note containing "Post <house> at <price>" (e.g. `Post 114 at 61s87`, `1g24` = 1g 24s) counts as the plan |

Rows appear in file order (bought-out rows grey out); the text view lists still-to-buy names first.

## Files the addon writes

`WTF\Account\<ACCOUNT>\SavedVariables\AuctionDesk.lua` holds the global
`AuctionDeskDB`. It is account-wide and written at logout or `/reload`. Fields:

```lua
AuctionDeskDB = {
  purchases = {
    version = 2,
    lots = {   -- one per buyout (AuctionDesk or the default UI)
      { item = 2589, qty = 35, total = 735, unit = 21,     -- total copper for qty; unit = total / qty
        house = 117,            -- AH it was bought at; nil if unknown
        char = "First Last",    -- buyer; Forever names have a first and a last name
        realm = nil,            -- nil when the game reports no realm name
        time = 1796938290 },    -- unix seconds
    },
    mail = {   -- one per attachment of every mail sent (to anyone)
      { item = 2589, qty = 35, postage = 30,               -- copper charged for this attachment
        from = "First Last", to = "Name as typed", realm = nil, time = 1796938300 },
    },
  },
  chars = { ["First Last"] = true },   -- characters that ran AuctionDesk ("First Last-Realm" if the game has a realm)
  posts = {  -- what you posted, for "newest at this price"
    ["2589:27"] = { at = 1796938400, others = 50 },  -- "itemID:unit copper": other units at that price when you posted
  },
  shopping = { generated = 1796921002,               -- the shopping list this progress belongs to
               bought = { [117] = { [2589] = 35 } } },  -- units bought per house and item
  settings = { tooltip, spread, autoOpen, dock, shopping, shopText, duration, tab },  -- booleans; duration 1..3; tab name
  pos = { point, rel, x, y }, shopPos = { point, rel, x, y },   -- window positions when undocked
  minimap = { hide = false, minimapPos = 220 },                 -- LibDBIcon
}
```

- **Cost per unit** for an item = (Σ `lots.total` + Σ `mail.postage` where `to` is
  one of `chars`) ÷ Σ `lots.qty`, over the last 30 days. A mail's `to` matches a
  character when the first names match, and the last name/realm too where both have
  one, case-insensitively.
- One buyout from a grouped row (several identical auctions shown as one) is `qty = 1`.
- Records are kept 90 days. `posts` entries are kept 3 days.
- `purchases.version` goes up when this layout changes.

## Rules it keeps

- One protected call (`PlaceBid`, `CancelAuction`, `StartCommoditiesPurchase`,
  `ConfirmCommoditiesPurchase`, `PostItem`, `PostCommodity`, `ConfirmPost*`) per click.
- No `ReplicateItems`, no scans of the whole AH; searches go one at a time and wait for
  `IsThrottledMessageSystemReady`.
- Hooks on purchases, posts and mail only watch; they never call anything.
- Free and readable: no obfuscation, no ads.

Libraries: LibStub, CallbackHandler-1.0, LibDataBroker-1.1, LibDBIcon-1.0 (unchanged, in `Libs\`).
