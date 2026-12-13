# Pixel Rollers TD — internal build contract

Every module in this repo follows this contract. Do not change it without changing every
consumer. Paths below are repo paths; `build.py` maps them into the place tree.

```
src/ReplicatedStorage/PixelRollersTD/   -> ReplicatedStorage.PixelRollersTD   (Folder)
src/ServerScriptService/PixelRollersTD/ -> ServerScriptService.PixelRollersTD (Folder)
src/StarterPlayerScripts/PixelRollersTD-> StarterPlayer.StarterPlayerScripts.PixelRollersTD
```

File name suffixes: `Name.server.lua` = `Script`, `Name.client.lua` = `LocalScript`,
`Name.lua` = `ModuleScript`.

## Shared modules (ReplicatedStorage.PixelRollersTD)

| Module | Purpose |
|---|---|
| `Config` | Tunables, remote names, game pass / product ids, economy, limits |
| `Rarities` | Rarity table, odds, pity rule, shiny rule |
| `Towers` | 31 tower definitions (see schema), max-level specials |
| `Enemies` | 14 enemy types + 5 bosses, each with a named counter |
| `Waves` | Wave composition + scaling tables, `Waves.Build(waveNumber)`, `Waves.preview(waveNumber)` |
| `Maps` | 3 maps: waypoints, grid, theme colours, server modifier |
| `Util` | Pure helpers (format, lerp, weighted pick, deep copy, cframe math) |
| `Net` | RemoteEvent / RemoteFunction accessor (creates on server, waits on client) |
| `Profile` | `Profile.new()`, `Profile.repair(data)`, XP curve helpers |
| `Schema` | Validators shared by server and client (tower id, targeting mode, cell key) |

## Server modules (ServerScriptService.PixelRollersTD)

`Server.server.lua` is the only Script. It requires, in order:

1. `DataService` — DataStore load/save, session lock, autosave 60 s, BindToClose, retry.
2. `EconomyService` — coins/gems/XP, `addCoins`, `spendCoins`, `addGems`, `addXP`.
3. `RollService` — server RNG, pity, shiny, duplicate stars, auto-roll.
4. `PlacementService` — validate + place/upgrade/sell towers from loadout.
5. `CombatService` — tower targeting, damage, abilities, projectile + enemy pooling.
6. `WaveService` — wave state machine, spawning, rewards, endless mode.
7. `ProgressService` — daily streak, quests, achievements.
8. `LeaderboardService` — OrderedDataStore top 50.
9. `MonetizationService` — game passes, ProcessReceipt (idempotent), luck potion.
10. `MapService` — builds map geometry from `Maps` data at runtime.
11. `RemoteService` — creates remotes, rate limits, wires every handler.

### Server API used across modules

```lua
DataService.get(player)          --> profile table or nil (only after load)
DataService.markDirty(player)
DataService.save(player, force)  --> boolean
EconomyService.addCoins(player, amount)
EconomyService.spendCoins(player, amount) --> boolean (false + no change when poor)
EconomyService.addGems(player, amount)
EconomyService.addXP(player, amount)
RollService.roll(player, count)  --> {RollResult}, errorString?
CombatService.towers             -- [towerUid] = tower record (server-owned)
CombatService.setTargeting(player, towerUid, mode) --> boolean
CombatService.upgrade(player, towerUid)
CombatService.sell(player, towerUid)
CombatService.clearMatch(player)
WaveService.start(player)        -- begin wave 1
WaveService.onWaveCleared      -- BindableEvent (player, wave)
WaveService.stateOf(player)      --> {wave, running, intermission, alive, mapId}
ProgressService.addProgress(player, kind, amount) -- kills/waves/rolls/place/upgrade
ProgressService.claimDaily(player) / claimQuest(player, id) / claimAchievement(player, id)
ProgressService.dailyState(profile) -- {streak, canClaim, nextStreak, nextCoins, nextGems}
RollService.setAuto(player, enabled) / RollService.isAuto(player)
PlacementService.place(player, towerId, cellKey) / upgrade / sell / clear
RemoteService.pushState(player)  -- sends full State snapshot
```

`RemoteService.pushState(player)` is the only way the client learns about server state.

## Profile shape (persisted)

```lua
{
  version = 1,
  coins = 500, gems = 25, xp = 0, level = 1,
  inventory = { ember = { stars = 0, shiny = false, count = 1 } },
  loadout = { "ember", "", "", "", "" },       -- 5 slots, tower ids or ""
  pity = 0,
  bestWave = 0,
  totalRolls = 0,
  totalKills = 0,
  luckUntil = 0,                                -- os.time() seconds
  luckMult = 1,
  daily = { streak = 0, lastClaim = 0 },
  quests = { day = "1970-01-01", list = { { id = "kills", target = 20, progress = 0, claimed = false } } },
  achievements = { first_roll = true },
  settings = { music = true, sfx = true, effects = true },
  ownedPasses = { double_coins = false, auto_roll = false, extra_slot = false, vip = false },
  mapBests = { neon = 0, candy = 0, volcano = 0 },   -- designed-match best per map
  endlessBests = { neon = 0, candy = 0, volcano = 0 }, -- highest endless wave per map
}
```

## State snapshot sent to the client (`State` event)

```lua
{
  coins, gems, xp, level, xpNeeded,
  inventory,          -- profile.inventory
  loadout,            -- profile.loadout
  loadoutSlots,       -- 5 or 6 (extra slot pass)
  pity, bestWave, totalRolls, totalKills,
  luckMult, luckSecondsLeft,
  daily = { streak, canClaim, nextStreak },
  quests = profile.quests,
  achievements = profile.achievements,
  settings = profile.settings,
  ownedPasses = profile.ownedPasses,
  mapBests, endlessBests,
  match = {           -- nil when the player is in the lobby
    mapId, wave, phase, running, intermission, alive, bossActive, endless,
    speed,            -- 1 or 2, server-owned
    autoNext,         -- true when the next wave is queued
    preview,          -- Waves.preview(nextWave), for the HUD strip
    modifier,         -- { id, name, short } of the map
    towers = { {uid, towerId, stars, shiny, level, cellKey, position, kills, targeting} },
                        -- position = Vector3, read-only, used for the sell puff
    waveReward, nextWave,
  },
  rollCost = 100, roll10Cost = 900,
}
```

## Remotes (`ReplicatedStorage.Remotes`)

Client -> server (RemoteEvent): `Roll` (count), `AutoRoll` (bool), `Place` (towerId, cellKey),
`Upgrade` (uid), `Sell` (uid), `Targeting` (uid, mode), `SetLoadout` (slotsTable),
`StartWave` (), `SetMap` (mapId), `SetSpeed` (1|2), `AutoNext` (bool),
`ClaimDaily` (), `ClaimQuest` (id), `ClaimAchievement` (id),
`BuyProduct` (productKey), `SetSetting` (key, value), `RequestState` ().

RemoteFunction: `GetLeaderboard` () -> array of `{name, wave, rank}`.

Server -> client (RemoteEvent): `State` (snapshot), `RollResult` (array), `Notify`
({text, kind}), `WaveEvent` ({kind = "started"|"cleared"|"boss"|"lost"|"endless", wave,
reward, coins}), `Damage` ({pos = Vector3, amount, crit}), `Shake` (power), `Leaderboard` (array).

`WaveEvent` `death` carries `coins` (the amount just paid), so the client can fly a coin pop
to the counter. `state.match.towers[i].position` is sent for the same reason.

## Effects

`Effects` (client) owns every screen effect: pooled damage numbers, particles, hit flashes,
ring ripples and coin pops, plus the wave banner, the base flash and the camera shake.
`CombatService` owns the world effects: pooled bolts, trails, muzzle flashes, beams, shock
rings and minions. Two rules are checked: every pool stays under its cap, and no
`Instance.new` sits inside a `Heartbeat` / `RenderStepped` / `BindToRenderStep` body.
`SelfCheck.effects()` prints `[PRTD Effects] ...` at boot; `tools/juicetest.lua` re-checks
the caps and the loop rule without Roblox.

Every client->server handler is wrapped by `RemoteService.limit(player, key, cost)`; a rejected
call returns silently.

## Data schemas

### Tower (`Towers.lua`)

```lua
{
  id = "ember", name = "Ember Brick", rarity = "Common",
  cost = 60,                    -- placement cost in coins
  damage = 8, range = 15, fireRate = 1.1,   -- shots per second
  ability = "splash",           -- one of the ability keys below
  params = { radius = 6, mult = 0.5 },
  upgrades = { { cost = 70, damage = 12, range = 16, fireRate = 1.2 },
               { cost = 140, damage = 18, range = 17, fireRate = 1.35 },
               { cost = 280, damage = 26, range = 18, fireRate = 1.5 } },
  special = { name = "Overcharge", desc = "...", params = {...},
              damageMult = 1.15, rateMult = 1, rangeBonus = 2 }, -- level 4 only, optional
  colors = { base = Color3.fromRGB(...), accent = Color3.fromRGB(...) },
  shape = "cube",               -- cube | tall | twin | ring | spike | orb | dome | wide
  targeting = "First",          -- default targeting mode
  desc = "Short one-line description.",
}
```

Level 4 = base + all three upgrades. At that level `special.params` is merged
into `tower.params`, and `damageMult` / `rateMult` / `rangeBonus` are applied.
A tower without `special` gets Overcharge: +15% damage at level 4.

Ability keys (implemented in `CombatService`): `splash`, `slow`, `poison`, `chain`, `buff`,
`sniper`, `income`, `burn`, `stun`, `shred`, `crit`, `summon`, `knockback`, `trueDamage`,
`multishot`, `auraDamage`, `rangeBuff`, `freeze`, `execute`, `none`, `slowField`, `antiair`,
`bounty`, `haste`, `beam`, `mortar`, `mark`.

### Enemy (`Enemies.lua`)

```lua
{
  id = "runner", name = "Runner", hp = 40, speed = 9, reward = 3,
  armor = 0, flying = false, stealth = false, shield = 0, heal = 0,
  size = Vector3.new(1.6, 1.6, 1.6),
  colors = { base = ..., accent = ... },
  ability = "none",             -- none | burst | summon | stunTowers | heal
  shape = "cube",
}
```

Each enemy may carry `counter = "shred" | "antiair" | "execute" | ...` naming the tower it
asks for. New abilities: `split` (breaks into `splitId` x `splitCount`), `jam` (disables towers
within `jamRadius` for `jamTime`), `regen` (heals itself and nearby enemies).

Bosses: `boss1..boss5` with `ability = "burst"|"summon"|"stunTowers"|"heal"|"jam"`.
`boss5` is the endless boss (`Enemies.endlessBossId`), spawned every 10th wave after 40.

### Wave (`Waves.lua`)

```lua
Waves.MAX = 40
Waves.Build(n) --> { number = n, groups = { {enemy = "runner", count = 6, delay = 0.6,
                    bonusHp = 0, bonusSpeed = 0} }, reward = 52, boss = false, bossId = nil }
Waves.preview(n) --> { { id = "runner", name = "Runner", count = 4, boss = false }, ... }
```

Scaling lives in `Waves.Scaling` (hpBase, hpGrowth, speedGrowth, armorGrowth, countGrowth,
rewardBase, rewardPerWave, endlessHpGrowth = 1.35, ...). `Waves.Build` reads those tables only.

### Map (`Maps.lua`)

```lua
{
  id = "neon", name = "Neon Circuit", order = 1,
  theme = { ground = Color3, path = Color3, accent = Color3, sky = Color3, fog = Color3,
            mood = { key, fill, rim, clock, fogStart, fogEnd, atmosphereColor,
                     atmosphereDensity, atmosphereHaze, bloomThreshold, bloomIntensity,
                     saturation, contrast, exposure } },
  modifier = { id, name, short, desc, enemySpeed = 1, waveCoins = 1, towerDamage = 1,
               burn = { dps, duration } | nil },   -- applied by WaveService / CombatService
  origin = Vector3.new(-120, 0, -120),   -- world position of grid cell (1,1)
  cellSize = 8,
  -- '#' blocked, '.' buildable, '=' path (visual only, not buildable)
  grid = { "............", ... },
  waypoints = { Vector3.new(...), ... }, -- world space, ordered spawn -> base
  decor = { {kind = "pillar", pos = Vector3, size = Vector3, color = Color3} },
}
```

`MapService.cellWorld(map, x, z)` returns the world position of a cell, `MapService.isBuildable(map, key)`
returns boolean. Cell key is `"x:z"` with 1-based grid indices.

### Map look (build rules)

`MapService` builds every board from one shape kit, so the three maps look like levels, not plates:

- **Floor.** Real materials only. Map 1 is grass with clover and dirt patches, map 2 sandstone
  slabs with cracks, map 3 basalt with glowing seams. One tile per open cell, a joint gap between
  tiles, no SmoothPlastic anywhere.
- **Road.** Stone bed, four cobbles per cell, low edge stones on both sides and a neon centre
  dash every fifth cell. The lane must read from the phone camera at a glance.
- **Base.** Stone platform and contact shadow, gate pillars, arch and keystone, brick walls with
  a cap course, two banners, two gate lamps, and the glowing core behind the gate (the hero
  light, 4 brightness, 42 range).
- **Pads.** Stone plate, second step, neon trim ring and a centre marker, so an empty pad still
  looks built. Only the plate is tagged `TDBuildCell` and carries `CellKey`.
- **Clutter.** Five prop kinds per map (crates, barrels, fence, bush, rocks, ruins, sign), built
  from boxes, cylinders and balls. 20+ props, 80+ parts, all on blocked cells, never on the road.
- **Light rig.** Warm key from the low sun plus the gate and core lights; cool fill from the sky
  ambient; one coloured rim per map (gold / teal / red-orange) on the base pillars. Atmosphere
  density 0.3, haze 1.6, glare 0.4; bloom threshold 0.9 intensity 0.5 only on light sources;
  ColorCorrection saturation 1.1 contrast 1.06. Lighting is applied per client in `Main`.
- **Budget.** Under 6,000 parts and under 20 lights per board (`PointLight` / `SpotLight` /
  `SurfaceLight`), StreamingEnabled on, effects still pooled.

`SelfCheck.art()` prints `[PRTD Art] <board> parts=... lights=... clutter=... kinds=...
 texture=... PASS|FAIL` for every built board (after the first join). `tools/maptest.lua`
asserts the same numbers, plus the floor, road, base and pad pieces, without Roblox.

## UI rules

### HUD layout (match screen)

`UI/HudLayout.lua` owns the rectangle maths; `Hud` draws to it and `LayoutCheck` audits it.

- **Board band.** The screen is split into a top strip (56 px), the board band (everything
  between), and one bottom bar (166 px). Nothing is drawn on the board except the wave banner
  (under a second) and the end card. The camera fits the whole path into the band and lifts the
  view so the board is centred in it.
- **Top strip.** One panel, at most 56 px tall: a 44 px menu button and four equal chips
  (coins, gems, wave, hearts). Numbers only under 620 px; the chip word returns on a tablet.
- **Bottom bar.** Status line, five equal tower cards with 8 px gaps, then one action row.
  SPEED is 96 px; START WAVE / AUTO NEXT / NEW RUN fills the rest. Every rect is inside the
  safe width, so no button can run off screen.
- **Text.** Every HUD label is `TextScaled` and the check fails if it would shrink below 10 px,
  clip its box, or lose the 4 px margin in the top strip. Long card names are hidden below
  620 px; the icon and the cost carry the slot.
- **Proof.** `LayoutCheck.run()` lays the real HUD out at 360x640, 392x739, 430x932 and 800x1280,
  and on the live screen. It fails on any sibling overlap, any rectangle outside the safe area,
  any clipped text and any HUD rect over the board. It prints the board rect and the free space
  per size. `tools/layouttest.lua` runs the same rectangle maths headlessly.

- Gold on ink palette, `Enum.Font.Arcade`, rounded panels (UICorner 8 px), large buttons (min 44 px
  high, 140 px wide on touch).
- Every interactive element must work with a tap, a mouse click and a gamepad `ButtonA`
  (`Activated`), and must show a visible `SelectionImageObject`.
- All panels are built by code on the client; no uploaded images and no Studio-authored GUI.
- All UI code uses `UI.make(className, props, children)` from `UI/Theme.lua`; no raw `Instance.new`
  sprinkled through feature modules.
- No `while true` loops: use `RunService.Heartbeat` connections owned by a controller and
  disconnected on destroy.

## Client module API

`UI/Theme.lua` exports `Theme` with palette, `Theme.make(class, props, children)`,
`Theme.button(props)`, `Theme.panel(props)`, `Theme.label(props)`, `Theme.towerIcon(tower, size)`.
`UI/HudLayout.lua` exports `HudLayout.layout(width, height)` (board band, strip, bar, chips,
cards, actions), `HudLayout.cardInner(card)` and `HudLayout.overlap(a, b, tolerance)`.
`UI/Hud.lua` exports `Hud.layoutFor(width, height)` (or nil for the live screen) and
`Hud.boardRect()` -> x, y, w, h for the camera fit.
`UI/Notify.lua` exports `Notify.show(text, kind)`.
`State.lua` exports `State.get()`, `State.on(fn) -> disconnect`, `State.set(snapshot)`.
Controllers are modules with `start()` (called once by the main LocalScript) and return a table.

Main LocalScript order: State -> HUD -> Placement -> TowerPanel -> RollScreen -> Collection ->
Loadout -> Shop -> Quests -> Achievements -> Leaderboard -> Daily -> Settings -> Effects.
