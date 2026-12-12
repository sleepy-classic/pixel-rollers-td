# Pixel Rollers TD — balance notes

Numbers live in data, not code:

| File | Holds |
|---|---|
| `src/ReplicatedStorage/PixelRollersTD/Towers.lua` | tower stats, costs, upgrades, max-level specials |
| `src/ReplicatedStorage/PixelRollersTD/Enemies.lua` | enemy HP, speed, armour, shield, ability |
| `src/ReplicatedStorage/PixelRollersTD/Waves.lua` | wave rows, scaling tables, endless mix |
| `src/ReplicatedStorage/PixelRollersTD/Maps.lua` | map modifier multipliers |
| `src/ReplicatedStorage/PixelRollersTD/Config.lua` | economy, limits, speed options |

## 1. Tower rules

- `cost` is the placement cost in coins. Refund on sell is `Config.Economy.SellRefund` (60%).
- Three upgrades per tower. Upgrade cost ≈ 1.9× the previous step. Stats ≈ 1.65×.
- `damage` is one shot. `fireRate` is shots per second. `range` is studs.
- Max level (level 4 = base + 3 upgrades) runs the tower's `special`. A tower
  without its own `special` gets the default **Overcharge**: +15% damage.
- Damage per coin at level 1 is the yardstick: `damage * fireRate / cost`.
  Support towers (damage 0) are judged by the aura they give, not by DPS.

### New towers (7)

| id | name | rarity | cost | job | attack | special at max |
|---|---|---|---|---|---|---|
| `glacier` | Glacier Field | Uncommon | 190 | area slow, no aiming | 0 damage, 0 rate, radius aura | **Deep Freeze**: slow 45% → 55%, +2 studs |
| `flak` | Flak Nest | Rare | 230 | anti-air | 14 dmg, 1.4/s, 18 range, 2.2× vs flying, 0.6× vs ground | **Skyfall**: 3× vs flying, +2 range |
| `till` | Toll Booth | Rare | 210 | money per kill in range | 6 dmg, 1.0/s, 14 range, +3 coins per kill in range | **Tollgate**: +6 coins, +4 range |
| `metronome` | Tempo Post | Epic | 360 | fire-rate support | 0 damage, +20% fire rate aura, radius 11 | **Downbeat**: +32% fire rate, +2 radius |
| `lance` | Lance Array | Epic | 400 | ramping beam, single target | 22 dmg, 1.6/s, 17 range, beam ignores 25% armour, +6% damage per second on the same target (cap +60%) | **Overcharge**: cap +90%, +2 range |
| `mortar` | Mortar Pit | Rare | 260 | long range, minimum range | 55 dmg, 0.45/s, 30 range, splash radius 8, cannot hit inside 8 studs | **Siege**: splash 11, +4 range |
| `beacon` | Mark Beacon | Legendary | 620 | damage amp | 0 damage, 16 range, enemies in range take +30% damage from every tower | **Beacon Lock**: +45%, +4 range |

Cost curve rule for the new towers: common-tier jobs (slow, anti-air, money)
stay under 250 coins so they arrive by wave 6-10. Support and legendary jobs
cost 360-620 because they multiply the rest of the board.

### Ability keys added

`slowField`, `antiair`, `bounty`, `haste`, `beam`, `mortar`, `mark`.
They are implemented in `CombatService` next to the existing 20 keys. Every new
ability reads its numbers from `tower.params` only.

## 2. Enemy rules

HP in `Enemies.lua` is the wave-1 baseline; `Waves.Build` scales it.
`leak` is base damage on reaching the crystal (boss 5-8).

| id | name | job | counter |
|---|---|---|---|
| `splitter` | Splitter | breaks into 2 Swarmlings on death | splash / aura |
| `wisp` | Wisp | fast flying swarm | anti-air (`flak`) |
| `juggernaut` | Juggernaut | armour 14 + shield 140 | shred / true damage |
| `warden` | Warden | jams towers within 20 studs for 2 s every 7 s | long range sniper |
| `leech` | Leech | heals itself and nearby enemies | burst damage / execute |

`boss5` **Rift Warden** joins the endless mix: boss wave every 10 waves after 40.

New ability keys: `split`, `jam`, `regen`. They are handled in `WaveService`
next to the four boss abilities.

Balance rule: each new type has one answer and one weakness, so a board of one
tower type cannot clear wave 25+. Armour 14 needs shred or true damage; flying
needs `flak`; splitters need splash; jams need range 24+.

## 3. Map modifiers

| map | modifier | effect |
|---|---|---|
| Neon Circuit | `overclock` | enemy speed ×1.12 |
| Candy Rush | `sugarrush` | wave coins ×1.25, tower damage ×0.9 |
| Volcano Core | `caldera` | every enemy spawns with burn: 8 HP/s for 3 s |

Applied on the server only: `WaveService` reads `Maps.modifierOf(mapId)` for
speed, wave coins and the spawn burn. `CombatService` reads it for tower
damage. The client only shows the text from `Maps.lua`.

## 4. Endless

- Waves 1-40 are the designed match. Wave 40 clear sets `endless = true`.
- Wave 41+ uses `Waves.EndlessMix` with `endlessHpGrowth` 1.32 per wave and
  `endlessBossGrowth` 1.25. Boss waves land every 10th wave.
- Personal bests are saved per map: `mapBests[mapId]` for the designed match
  and `endlessBests[mapId]` for the highest endless wave reached.

## 5. Sim

`tools/balancesim.lua` (run with `lune run tools/balancesim.lua`) checks:
- every tower has 3 upgrades, a cost curve inside 1.7-2.1×, and a special;
- damage per coin for the new towers against the closest existing tower;
- every wave 1-60 builds with a positive reward and a known enemy id;
- every enemy has a counter tower with the matching ability;
- every map has a modifier with the fields the server reads.

The sim prints `RESULT: PASS` or a list of failures. It does not touch Roblox.
