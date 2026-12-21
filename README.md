# About

This is a customized version of `dota2bot`, primarily developed for personal use.

Enabling Buff Mode boosts the bots' GPM to approximately 1,000 and allows them to reach level 30 in around 35 minutes, depending on the selected game mode.

The script also introduces OMG game modes, randomized extra abilities, customizable hotkeys, manual ability selection, and ability re-rolls.

- Original bot scripts: https://github.com/ryndrb/dota2bot
- Buff Mode is based on Fretbots: https://github.com/fretmute/fretbots

# Setup Instructions

1. Download the script and extract the contents of `vscripts` into your Dota 2 `vscripts` directory:

   `<SteamDir>\steamapps\common\dota 2 beta\game\dota\scripts\vscripts`

2. Copy `cfg/autoexec.cfg` to your Dota 2 `cfg` directory:

   `<SteamDir>\steamapps\common\dota 2 beta\game\dota\cfg`

   If an `autoexec.cfg` already exists, do not overwrite it. Append the alias and binding commands from the provided file instead.

   This file adds the short console commands (`OMG80`, `OMG`, `OMGRA80`, `OMGRA60`, `OMGRA`, `OMGULT`, `OMG200`, `Normal`, `Random`, and `OMGRefresh`). Restart Dota 2 after updating the configuration.

3. Launch Dota 2 with the developer console enabled under **Advanced Options**.

   ![](https://github.com/fretmute/fretbots/blob/master/images/EnableConsole.png)

4. Create a lobby and select **Local Dev Script** as the bot script. Make sure **Enable Cheats** is checked. Cheats must be enabled because the scripts use functions that grant additional gold, items, stats, and experience to bots. The scripts also monitor player chat and announce when players enter cheat commands.

   ![](https://github.com/fretmute/fretbots/blob/master/images/EnableCheats.png)

5. During the hero selection phase, open the console and enter one of the game mode commands listed below.
6. Once the messages `Buff mode enabled!` and `Game Mode: ...` appear in chat, the script is running.
7. The script supports manual hero selection for the enemy team. For example, typing `/all puck` in chat will select Puck for the enemy team.

# Game Modes

| Console Command | Description |
|---|---|
| `OMG80` | OMG 4+2 with 80% of the bot XP bonus. |
| `OMG` | OMG 4+2 with the full bot XP bonus. |
| `OMGRA80` | Same as OMG80, but every hero's extra abilities are re-rolled upon death. |
| `OMGRA60` | Same as OMGRA80, but with 60% of the bot XP bonus. |
| `OMGRA` | Same as OMG, but every hero's extra abilities are re-rolled upon death. |
| `OMGULT` | OMG 4+2 with two extra ultimates per bot and 80% of the bot XP bonus. |
| `OMG200` | OMG 4+2 with 200% of the bot XP bonus. |
| `Normal` | Normal gameplay without extra abilities. |
| `Random` | Randomly selects one of the available game modes. |

**Notes:**

- The baseline bot XP rate is approximately 1,000 XPM, including natural experience gain.
- The game mode can be changed during hero selection and is locked once pre-game begins.
- In OMG modes, extra abilities are automatically leveled according to each hero's current level.

## Numpad Quick Bindings

The provided `autoexec.cfg` also binds numpad keys for quick game mode selection during the hero selection phase.

| Key | Game Mode |
|---|---|
| Numpad 1 | OMG80 |
| Numpad 2 | OMG |
| Numpad 3 | Normal |
| Numpad 4 | OMGULT |
| Numpad 5 | OMG200 |

# OMG Chat Commands

The following commands are available in all OMG game modes. Enter them in the **in-game chat**, not the developer console.

## 1. Re-roll Your Extra Abilities

`-omgrefresh`

Re-rolls only the extra abilities of the player who enters the command.

- **Normal OMG modes (`OMG`, `OMG80`, `OMGULT`, `OMG200`):**
  - Unlimited refreshes while you have **not yet spent any skill point** and are **below level 4**.
  - Once you spend your first skill point (or reach level 4), your extra abilities are **locked** and precached asynchronously; `-omgrefresh` and `-spell` are disabled for your hero for the rest of the match.
  - The legacy 10-minute deadline and shared refresh cap do not apply in normal OMG modes.
- **OMGRA modes (`OMGRA`, `OMGRA80`, `OMGRA60`):**
  - Manual `-omgrefresh` uses a shared cap across all players (default **15 refreshes** per match) and a time window (default first **10 minutes**), configurable by the host via console commands below.
  - Disconnecting, reconnecting, or reloading the script does not reset the used count.

## 2. Re-roll Bot Abilities

`-omgrefreshbot`

Re-rolls the extra abilities of all unlocked bots.

- Any player can use this command.
- **Normal OMG modes:** Available before the **`0:00` horn** (and while bots are below level 4). At `0:00` (or level 4), bots lock in their finalized abilities and precache them asynchronously.
- **OMGRA modes:** Available throughout the match.
- Bot refreshes do not consume the shared `-omgrefresh` quota.

## 3. Customize Ability Hotkeys

`-key <slot1> <slot2>`

Swaps two ability slots, allowing players to customize their ability hotkeys.

| Command | Description |
|---|---|
| `-key d f` | Swaps the abilities assigned to D and F. |
| `-key f 2` | Swaps the ability assigned to F with the second extra ability. |
| `-keys` | Displays the available extra abilities and their corresponding indices. |

## 4. Manually Select an Extra Ability

`-spell <number> <ability name>`

Replaces a selected extra ability with an ability of the player's choice.

For example, `-spell 1 poison attack` replaces the first extra ability with Viper's Poison Attack (`viper_poison_attack`).

- `number` corresponds to the extra ability index displayed by `-keys`.
- `ability name` can be a partial match of the full internal ability name.
- The requested ability must exist in `aba_spell_list.lua` and must not be banned.
- In normal OMG modes, `-spell` follows the same lock rule as `-omgrefresh` (unlimited before spending your first skill point and below level 4; locked afterwards).

# OMG Console Settings

The following settings can be changed by the host through the developer console. In normal OMG modes, manual refreshes are governed by the skill-point / level-4 lock instead, so these settings only apply to **OMGRA** modes.

| Console Command | Default | Description |
|---|---:|---|
| `omg_refresh_limit <number>` | 15 | Maximum number of manual player refreshes shared by all players in a single match (OMGRA modes). |
| `omg_refresh_deadline <minutes>` | 10 | Number of minutes after the game starts during which manual player refreshes are allowed (OMGRA modes). |
| `OMGRefresh` | — | Re-rolls extra abilities for all unlocked heroes in normal OMG modes, or all heroes in OMGRA modes. |

## Examples

- `omg_refresh_limit 50`: Allows all players to collectively refresh their extra abilities up to 50 times per match (OMGRA).
- `omg_refresh_limit 0`: Disables manual player refreshes (OMGRA).
- `omg_refresh_deadline 20`: Allows manual refreshes during the first 20 minutes of the game (OMGRA).
- `omg_refresh_limit 50; omg_refresh_deadline 20`: Allows 50 shared manual refreshes within the first 20 minutes (OMGRA).

**Note:** Automatic ability re-rolls upon death in OMGRA modes and bot refreshes are not counted toward the shared manual refresh limit.

# Known Issues and Limitations

## Player Reconnection Issues

Excessive dynamic hero precaching (`PrecacheUnitByNameAsync`) can bloat Source 2 string tables and cause oversized network initialization messages when disconnected players attempt to reconnect.

SteamNetworkingSockets imposes a maximum outgoing message size of 524,288 bytes (512 KiB). When a message exceeds this limit, the server may report:

```text
[SteamNetSockets] Message size XXXXX is too big. Max is 524288
[Networking] SendMessages reliable failed with EResult 8
```

This may prevent disconnected players from reconnecting even when other players can continue playing normally.

- **Normal OMG modes (`OMG`, `OMG80`, `OMGULT`, `OMG200`):** Hero precaching is deferred until each hero locks in its final abilities (first skill point spent or level 4 for humans; `0:00` or level 4 for bots), matched precisely by `spell.owner` and executed serially. Unlimited refreshes before lock-in do not precache discarded abilities.
- **OMGRA modes (`OMGRA`, `OMGRA80`, `OMGRA60`):** Automatic re-rolls upon death still precache newly rolled heroes over the course of a long match, which may increase network snapshot size. Keep `omg_refresh_limit` conservative in OMGRA if reconnection stability is a concern.

## Ability Compatibility

Some abilities may not function correctly when assigned to a different hero due to hero-specific mechanics, innate abilities, associated sub-abilities, or Aghanim's Scepter and Shard interactions.

Problematic abilities can be disabled in `vscripts/bots/FunLib/aba_spell_list.lua`. Set the corresponding ability's `banned` property to `true` to exclude it from the eligible ability pool.

# Credits

- [ryndrb/dota2bot](https://github.com/ryndrb/dota2bot) — Original Dota 2 bot scripts.
- [fretmute/fretbots](https://github.com/fretmute/fretbots) — Original Buff Mode implementation.
- Valve — Dota 2 and the Source 2 Engine.
