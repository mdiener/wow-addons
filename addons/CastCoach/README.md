# CastCoach

A combat coach that learns from your own fights. After every fight it shows what
each of your spells did (damage, healing, how much per cast and per point of
mana), what hit you, how well you used your cooldowns and how fast you're
leveling. Its Rotation tab works out the best mix of spells for *your* numbers
and tells you what to cast more, less or not at all.

Every number comes from your own play, not from tooltips or guides: mana costs,
cast times and real damage change with level, ranks and gear, and on WoW Forever
listed values and real ones often differ.

For WoW Forever (interface 16001). Works for every class; the Rotation tab has
extra class knowledge for some specs (see "Specs").

## Install

Unzip into `World of Warcraft\_forever_\Interface\AddOns\`, so you have
`AddOns\CastCoach\CastCoach.toc`. Log in and fight something; the window fills in
after the first fight. Data is saved per character.

## How it gets its numbers

On this client the combat log is closed to addons and live health, mana and damage
values are hidden. So CastCoach:

- counts your own casts live (those are readable);
- reads Blizzard's built-in damage meter once each fight ends, when its per-spell
  totals become readable;
- rebuilds your mana use from each spell's cost and the regen rates the game
  reports out of combat, and measures how long you spend drinking.

If the client has no damage meter, only cast counts are tracked, and CastCoach says so.

## The window

`/cc` (or `/castcoach`, or the addon compartment button) opens it. Six tabs:

| Tab | What it shows |
|---|---|
| **Damage** | per spell: casts, total, share, per cast, per mana (or rage/energy) |
| **Healing** | the same for healing, with shield absorbs in their own column |
| **Survival** | damage you took by ability and mob, flagged avoidable or deadly; deaths, interrupts, dispels. In a group, what each member took |
| **Cooldowns** | long-cooldown spells: how often you used them, how long they sat ready while you were fighting, how many uses you missed |
| **Leveling** | XP per hour, time to level, kills, and where your time goes (fighting, eating and drinking, everything else) |
| **Rotation** | your casts per minute against the plan's, per spell, with a role for each (keep up, on cooldown, filler, skip), a summary line and tips |

Filters along the top:

- **Last fight / This session / All time.** A session runs until you press
  *New session* (or `/cc new`); entering a dungeon starts one on its own.
- **Everywhere / Solo / Group (outdoors) / Dungeons**, so solo and group numbers don't mix.
- **Form** (druids, warriors, Shadowform): only fights spent at least 80% in one form.
- **Spec**: which class profile the Rotation tab uses (see below). It's a switch,
  not a filter: every fight counts for every spec.

### Rotation plans

*Plan: Damage / Healing* picks what to optimize. *Mode* sets how mana counts:

- **Sustained**: mana has to come back later (drinking or regen between pulls), so
  the plan maximizes damage per second *including* that recovery time. For healing,
  the cheapest mix that still heals as much as you did.
- **Balanced** (damage): a mana budget halfway between Sustained and Burst, spent on
  the spells that do the most per mana first. Faster kills for a little extra
  drinking; the plan says how much.
- **Burst**: mana is ignored; the most damage or healing per second.

The plan is a small optimization over your own per-cast numbers, cooldowns, how
long DoTs and HoTs last, rage/energy and combo points, including your wand or
auto attacks. It plans for one target.

### Dungeon run reports

When you walk out of a dungeon, a report sums up the run and compares it with your
previous run and your best runs there. *Dungeon runs* (or `/cc runs`) opens them later.

## Specs

Some things a tooltip can't say (a spell that hurts you too, a finisher that only
makes sense as the killing blow, a form that blocks some spells). Class profiles add
those rules and a short guide whose numbers come from your fights:

- Priest: **Shadow**, **Discipline**
- Rogue: **Rogue** (one profile until talents matter)

Every other class uses the general coach, which still plans from your numbers.

## Commands

| Command | What it does |
|---|---|
| `/cc` | show or hide the window |
| `/cc new` | start a new session |
| `/cc runs` | open your dungeon run reports |
| `/cc popup` | the run report when leaving a dungeon on/off |
| `/cc chat` | the one-line summary in chat after each fight on/off |
| `/cc reset` | delete all CastCoach data for this character (asks you to confirm with `/cc reset confirm`) |

## Saved data

`WTF\Account\<ACCOUNT>\<Realm>\<Character>\SavedVariables\CastCoach.lua`
(`CastCoachDB`, per character). It holds fights, sessions, runs and settings.
It also holds a small `probe` section: read-only diagnostics of which game values
this client lets addons read, used while building new features.

## Limitations

- One target: AoE, cleaves and procs aren't modeled.
- Spirit regen during fights isn't modeled; mana recovery is measured between pulls.
- Group numbers (Survival per member, deaths) come from the same meter but have had
  less testing than solo play.
