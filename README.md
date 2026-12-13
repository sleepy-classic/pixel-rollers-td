# Pixel Rollers TD

A complete Roblox tower-defense game with a pixel/gacha meta layer. Roll for towers, equip
five, place them on a map, survive 40 waves, earn Coins and Gems, roll again.

Everything is code: no uploaded images, no Studio-authored GUI, no placeholder content.
Rojo 7.7.1 builds the place from `src/` with `default.project.json`. `build.py` is a thin
wrapper that calls Rojo, then checks the result. It writes `PixelRollersTD.rbxlx` (XML place)
and `PixelRollersTD.rbxl` (binary place).

---

## 1. Build and run

The Rojo binary is in the repo at `tools/rojo` (version **7.7.1**, Linux x86_64, from
`github.com/rojo-rbx/rojo/releases`). To get it on a new machine:

```bash
curl -L -o /tmp/rojo.zip \
  https://github.com/rojo-rbx/rojo/releases/download/v7.7.1/rojo-7.7.1-linux-x86_64.zip
unzip -o /tmp/rojo.zip -d tools && chmod +x tools/rojo
```

Then build:

```bash
python3 build.py            # rojo build -> PixelRollersTD.rbxlx (~563 KB) + PixelRollersTD.rbxl
tools/rojo build default.project.json -o PixelRollersTD.rbxlx   # the raw command
python3 build.py --check    # build to a temp file and verify only
```

`build.py` also fails if the place is not what the game needs: 51 scripts, all inside a service,
all with a non-empty `Source`, and all seven services present.

1. Open Roblox Studio.
2. `File -> Open from File...` and pick `PixelRollersTD.rbxlx`.
3. In **Game Settings -> Security**, turn on **Enable Studio Access to API Services** if you want
   the local test to save. Without it the game still runs: it warns once and uses a temporary
   profile for that session.
4. Press **Play**. The server output prints `[Pixel Rollers TD] v1.0.0 server ready: ...` and then
   `[PRTD SelfCheck] PASS: ... paths checked on the server`. About 3 seconds after join, the
   client prints `[PRTD SelfCheck] PASS: ... paths checked on the client`. If a path is missing, the
   line says `FAIL` and each missing instance is listed below it.

Run the check again at any time (Studio command bar):

```lua
require(game.ServerScriptService.PixelRollersTD.SelfCheck).run()
require(game.Players.LocalPlayer.PlayerScripts.PixelRollersTD.SelfCheck).run()
```

On the first join you get 500 Coins and 25 Gems, one map board for map "neon", and the HUD.
Press **START WAVE** to begin. Towers are equipped in the LOADOUT panel before you can place
them; ROLL spends Coins on new towers.

---

## 2. Explorer / folder structure (after build)

```
Workspace
├── Baseplate                       (from good.rbxlx)
├── SpawnLocation                   (moved away from every map slot)
└── PixelRollersTD_Maps             (created at runtime: one board per player)
    └── Map_<mapId>_<userId>        (textured ground, road, pads, clutter, gate and base)

ReplicatedStorage
└── PixelRollersTD                  (Folder, shared modules)
    ├── Config        tunables, remote names, game pass / product ids
    ├── Rarities      rarity table, odds, pity rule, shiny rule
    ├── Towers        31 tower definitions + stat helpers + max-level specials
    ├── Enemies       14 enemy types + 5 bosses
    ├── Waves         40 authored waves + endless scaling + Waves.Build(n) + Waves.preview(n)
    ├── Maps          3 maps: grid, waypoints, theme, decor
    ├── Profile       profile shape, defaults, repair, XP curve
    ├── Schema        shared validators for the client/server boundary
    ├── Util          pure helpers (format, cell keys, weighted pick)
    ├── Net           RemoteEvent / RemoteFunction accessor
    └── Remotes       (created by the server: 18 remotes + 1 RemoteFunction)

ServerScriptService
└── PixelRollersTD
    ├── Server              (Script)  boot order
    ├── DataService         profiles, session lock, autosave, BindToClose
    ├── EconomyService      coins, gems, XP, levels
    ├── RollService         server RNG, pity, shiny, duplicates, auto-roll
    ├── PlacementService    placement validation, tower models, occupancy
    ├── CombatService       targeting, abilities, projectiles, range rings
    ├── WaveService         wave state machine, enemies, movement, base HP
    ├── PoolService         model / projectile / ring pools
    ├── MapService          builds a board per player from Maps data
    ├── ProgressService     daily streak, 3 daily quests, 13 achievements
    ├── LeaderboardService  OrderedDataStore top 50 best wave
    ├── MonetizationService game passes, ProcessReceipt (idempotent)
    ├── RemoteService       rate limits, handlers, State snapshots
    └── (Modules only; Server is the only Script)

StarterPlayer
└── StarterPlayerScripts
    └── PixelRollersTD
        ├── Main         (LocalScript) entry point, camera, module start-up
        ├── State        client-side snapshot store
        ├── Effects      shake, damage numbers, hit flashes, ripples, coin pops, wave banner
        ├── SelfCheck    path + layout check, prints PASS or the missing list
        └── UI
            ├── Kit, Sheet            phone-first widgets and the sheet host
            ├── Theme, Screens        legacy helpers: gui, tower art, screen list
            ├── Hud, HudLayout, Notify  top strip, bottom bar, board band, toasts
            ├── MapSheet, MenuSheet, Tutorial
            ├── Placement, TowerPanel
            ├── RollScreen, Collection, Loadout
            ├── Shop, Quests, Achievements, Leaderboard, Daily, Settings
            └── LayoutCheck           4-size overlap, clipping and board audit
```

`default.project.json` maps the tree: `src/ReplicatedStorage/PixelRollersTD` ->
`ReplicatedStorage.PixelRollersTD`, `src/ServerScriptService/PixelRollersTD` ->
`ServerScriptService.PixelRollersTD`, `src/StarterPlayerScripts/PixelRollersTD` ->
`StarterPlayer.StarterPlayerScripts.PixelRollersTD`. It also defines Workspace (baseplate and
spawn), Lighting (sky, atmosphere, bloom, sun rays), ServerStorage and StarterGui. Rojo keeps the
exact instance names, so no `require` path changes. File suffixes set the class:
`Name.server.lua` -> `Script`, `Name.client.lua` -> `LocalScript`, `Name.lua` -> `ModuleScript`.

---

## 3. What the game does

| System | Behaviour |
|---|---|
| Rolls | Server RNG only. Common 55 / Uncommon 25 / Rare 12 / Epic 5 / Legendary 2 / Mythic 0.8 / Secret 0.2. Roll x1 (100 Coins), Roll x10 (900), Auto-Roll toggle. |
| Pity | Guaranteed Epic or better on the 50th roll without one. Counter is persisted and shown. |
| Shiny | 1% per roll, +25% stats, separate gold pixel model, separate badge in the index. |
| Duplicates | +1 star on that tower (max 5, +12% damage per star). Extra duplicates pay Coins. |
| Towers | 31 towers, 27 abilities, 3 upgrades each plus one named special at level 4, 4 targeting modes, sell for 60% back. |
| Enemies | 14 types (runner, tank, flyer, armored, healer, swarm, stealth, shielded, brute, splitter, wisp, juggernaut, warden, leech) + 5 bosses with enrage / summon / tower-stun / heal / jam. Each type names its counter. |
| Waves | 40 authored waves from data, boss waves at 10/20/30/40, endless after 40 with a boss every 10. Base has 20 hearts; a leak costs 1 (boss 5-10). |
| Maps | 3 maps (Neon Circuit, Candy Rush, Volcano Core) with different paths, themes and build pads. Each has a modifier shown on its card and applied on the server: Overclock (+12% enemy speed), Sugar Rush (+25% coins, -10% tower damage), Caldera (enemies burn 8 HP/s for 3 s). Each player gets a private board. |
| Match controls | 2x speed toggle, next-wave preview strip, AUTO NEXT (queues the next wave), START NOW during the build phase, sell and upgrade from the tower panel. |
| End screen | When the base falls the client shows the wave reached, the best wave and RETRY / CHANGE MAP. |
| Economy | One Coin balance used for rolls and placement, Gems for premium, XP + levels (each level pays Gems). |
| Meta | 7-day daily streak, 3 daily quests, 13 achievements, global top 50 best wave. |
| Saves | DataStore with 5 retries, session lock, 60 s autosave, save on leave, save on `BindToClose`. Coins, gems, owned towers, loadout, per-map bests and endless bests survive a rejoin. |
| Monetization | 4 game passes, 5 developer products, all ids in `Config.Monetization`; id `0` disables that path cleanly and shows "not for sale yet". |
| Input | Mouse, touch and gamepad. Buttons are 44 px high minimum and every button has a `SelectionImageObject`. |

---

## 4. Owner setup in the Roblox dashboard

All ids live in **one place**: `src/ReplicatedStorage/PixelRollersTD/Config.lua`,
table `Config.Monetization`. They are `0` now, which turns each purchase path off without
errors. After you create the items, paste the ids and rebuild.

**Game passes** (`Config.Monetization.GamePasses`, field `id`):

| key | What it does |
|---|---|
| `double_coins` | Doubles coins from every wave |
| `auto_roll` | Unlocks the Auto-Roll toggle (free while its id is 0) |
| `extra_slot` | 6th loadout slot |
| `vip` | VIP badge on the HUD + 10% coins |

**Developer products** (`Config.Monetization.Products`, field `id`):

| key | What it does |
|---|---|
| `gems_small` / `gems_medium` / `gems_large` / `gems_mega` | Gem packs (100 / 550 / 1200 / 3000) |
| `luck_potion` | 2x luck for 10 minutes |

Other owner tasks:

1. **Publish the place** (`File -> Publish to Roblox`). DataStores and `ProcessReceipt` only run
   for a published experience.
2. **Enable API services** for live saving (on by default in published games).
3. **Configure the DataStores** if you use a restricted scope: `PixelRollersTD_Profile_v1`,
   `PixelRollersTD_SessionLock_v1`, `PixelRollersTD_BestWave_v1`.
4. **Optional:** set `Config.Event.enabled = true` and `Config.Event.towerId = "comet"` for the
   limited-time banner that boosts one tower's roll weight. Set `endsAt` to a Unix time for a
   countdown.
5. **Tune** balance in `Towers.lua`, `Waves.lua`, `Enemies.lua` and `Config.Economy` — no code
   changes needed elsewhere.

---

## 5. Testing checklist

Automated (run here, no Roblox needed):

- [x] `python3 build.py` — Rojo 7.7.1 exits 0 and writes `PixelRollersTD.rbxlx` (639,390 bytes)
      and `PixelRollersTD.rbxl` (261,341 bytes).
- [x] Built place check — 52 scripts, every one inside a service, and every built `Source` matches
      its `.lua` file byte for byte (620,396 bytes of Luau). Workspace, Lighting, ReplicatedStorage,
      ServerScriptService, ServerStorage, StarterPlayer and StarterGui are all present.
- [x] `luau-compile` passes on all 51 source files.
- [x] `tools/maptest.lua` (headless, stubbed engine): all three maps build 2,061 / 2,047 /
      2,461 parts (limit 6,000) and 8 / 7 / 15 lights (limit 20), with a textured floor
      (454 / 436 / 366 tiles), 332-592 road cobbles, 20+ clutter props (80+ pieces, 5 kinds),
      a `BaseArchTop`, two `BaseBanner`s and a `BaseCore`, a `PadMarker` on every build pad,
      10-12 material kinds and no SmoothPlastic part. Exit 0. Run it with
      `lune run tools/maptest.lua`.
- [x] `tools/layouttest.lua` (headless): the real `UI/HudLayout` maths at 360x640, 392x739,
      430x932 and 800x1280. Top strip 56 px, bottom bar 166 px, five equal cards with 8 px gaps,
      no sibling overlap, no HUD rectangle on the board. Board bands: 360x404, 392x503, 430x696,
      800x1044. Exit 0. Run it with `lune run tools/layouttest.lua`.
- [x] `tools/juicetest.lua` (headless): 31 unique 8x8 card icons, effect pool cap 252 parts
      (limit 300), no `Instance.new` inside a `Heartbeat` / `RenderStepped` /
      `BindToRenderStep` body. Exit 0. Run it with `lune run tools/juicetest.lua`.
- [x] `tools/balancesim.lua` (headless): 31 towers, 27 abilities, three upgrades and a special
      each, 19 enemies (14 normal + 5 bosses) each with a counter, waves 1-60 with boss waves at
      10/20/30/40/50/60, three map modifiers, no 3x health spike in waves 1-40. Exit 0.
      Run it with `lune run tools/balancesim.lua`.
- [x] Data test harness (stubbed engine): 31 towers with 3 upgrades, a special and all 27
      abilities, rarity spread, odds sum to 100, 19 enemies with 5 bosses, `Waves.Build(1..60)`
      valid with boss waves at 10/20/30/40 and every 10th endless wave, 3 maps with equal-width
      grids, axis-aligned waypoints and a modifier, profile repair on junk data, shared validators.
- [x] Config key audit: every `Config.*` field used by any module exists.
- [x] Require-path audit: every `script.Parent...` module reference resolves in the built tree.

In Studio, please check (I could not run Studio here, so these are unverified):

- [ ] The place opens without "Place Content Corrupted". (The file is now Rojo output, not
      hand-written XML, but I could not open Studio here to confirm.)
- [ ] Server output shows the ready line; no red errors on join.
- [ ] The map picker sheet shows three big cards, and PLAY builds that map before the wave.
- [ ] HUD shows only: coins, gems, wave, hearts on top; five tower cards, START WAVE and the
      round MENU button below. Nothing else during a wave.
- [ ] Every panel opens as a full-height sheet and closes with the big X.
- [ ] `[PRTD Layout] PASS: 4 sizes and the live screen, no overlaps, no clipping, board clear`.
      Four lines above it print `board=<x,y,w,h> free=top:... bottom:...` at 360x640, 392x739,
      430x932 and 800x1280. Nothing should cover the board except the short wave banner.
- [ ] On a phone the top strip is one thin row, the five tower cards are small and inside the
      bottom bar, and START WAVE / SPEED sit in the same bar. The board fills the middle band.
- [ ] `[PRTD Art] Map_... parts=.../6000 lights=.../20 clutter=... kinds=... texture=100% PASS`
      prints a few seconds after the first join (one line per built board).
- [ ] The spawn-to-base frame looks like a store page: lit gate arch, banners, glowing core,
      a textured floor and a readable road. (I could not see the game here, so this is unverified.)
- [ ] ROLL: x1 and x10 spend coins, the reels spin, cards show rarity glow, NEW and star tags
      are right, Legendary+ shakes the screen and plays a sound.
- [ ] Pity: after 49 non-Epic rolls the next roll is Epic or better.
- [ ] Collection shows owned towers in colour and unowned ones silhouetted.
- [ ] LOADOUT: equip up to 5 towers, save, and the bottom bar shows their cards.
- [ ] Placement: tap a tower card, tap a green tile, tower appears, coins are spent.
- [ ] Tower panel: tap a placed tower, upgrade, change targeting, sell for a refund.
- [ ] START WAVE: enemies walk the path, towers fire, damage numbers appear, leaks cost hearts.
- [ ] Wave 10 boss appears with the boss banner and a mechanic (speed burst / summons / stuns).
- [ ] Wave clear pays coins and opens the 15 s intermission; START WAVE skips it.
- [ ] Base reaching 0 shows the lost message and returns you to the build phase.
- [ ] Wave 40 clear shows the victory message and wave 41 starts in endless mode.
- [ ] `[PRTD Content] towers=31 enemyTypes=19 maps=3` prints at server boot.
- [ ] Map cards show their modifier before PLAY; the modifier is applied on the server.
- [ ] 2x speed doubles enemy movement and tower fire; the preview strip names the next wave.
- [ ] AUTO NEXT queues the next wave; the end screen shows when the base falls, RETRY works.
- [ ] Rejoin keeps map bests and endless bests.
- [ ] Shop: gem packs and passes show "SOON" with id 0 and do not error when clicked.
- [ ] Quests: progress advances from kills/waves/rolls/placements/upgrades; claim pays once.
- [ ] Achievements: complete + claim pays once and shows a tick.
- [ ] Daily: claim once per UTC day, streak advances, day 7 pays 1000 coins + 10 gems.
- [ ] Leaderboard: top 50 loads (empty on a fresh game), your best wave is highlighted.
- [ ] Rejoin: coins, gems, inventory, stars, shiny flags, pity, loadout, best wave are kept.
- [ ] Two players: each has a private board, no shared towers or enemies.
- [ ] Mobile: tap placement, large buttons, 0.8 UI scale below 640 px width.
- [ ] Gamepad: D-pad/stick moves the placement cursor, A places, B cancels, all buttons reachable.
- [ ] Performance: 60+ enemies plus 16 towers stays smooth on a phone.

---

## 6. Notes and limits

- Enemies, projectiles, range rings and damage numbers are pooled. There is one `Heartbeat`
  loop per service, never a loop per enemy or per tower.
- Stealth enemies render semi-transparent and are targetable by every tower (no detector tower);
  the behaviour is documented in `WaveService.lua`.
- Sound effects use Roblox's built-in `rbxasset://sounds/*` files, so nothing must be uploaded.
  Swap them for your own ids in `src/StarterPlayerScripts/PixelRollersTD/Effects.lua` and
  `UI/RollScreen.lua` when you have them.
- The client UI is phone-first: one screen at a time, text 18 px and up, buttons 56 px and up,
  safe areas from the ScreenGui inset, and `Kit.mosaic` pixel art instead of uploaded images.
- The board for a player is built when their save loads, so ground, path, spawn and base exist
  before the first wave and before any menu opens.
- The leaderboard starts empty; it fills from real waves cleared.
- `SelfCheck` is read only. It lists a path as missing when an instance or a `require` target does
  not exist, which is the class of bug that leaves a game looking broken on first join.
- `PixelRollersTD.rbxlx` and `PixelRollersTD.rbxl` are generated by Rojo. Edit `src/` or
  `default.project.json` and rebuild; changes made in Studio are lost on the next build.
- `good.rbxlx` is kept as reference only. The build no longer edits it.
- `tools/rojo` is a 21 MB binary. Delete it if your host blocks binaries; `build.py` then looks for
  `rojo` on `PATH` or at `~/.local/bin/rojo`.
