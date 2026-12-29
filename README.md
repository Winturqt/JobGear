# JobGear (FFXI Windower 4 Addon)

A standalone Windower 4 addon for **Final Fantasy XI** that parses your GearSwap job `.lua` file and automatically stores/retrieves gear with the **Porter Moogle** (leaving all non-Porter items untouched).

## Features
- Parses your GearSwap job file (`GearSwap/data/<Char>_<JOB>.lua`, `<Char>-<JOB>.lua`, or `<JOB>.lua`), ignoring Lua comments and following local `include()` sidecar files.
- Handles both plain item names and augmented gear tables (`{ name="...", augments={...} }`).
- **Retrieved-gear log (`data/retrieved_<Char>.txt`):** Records every item retrieved from the Porter Moogle and uses that log as the store template when you invoke a new job—so it only puts back what it pulled out, keeps shared pieces out, and warns you if any logged piece is still equipped.
- Moves newly retrieved gear into unlocked Mog Wardrobes (1–8) and returns pulled slips back to their original bags automatically.
- Works cleanly alongside Alexandria and GearSwap.

## Installation
1. Copy the `JobGear` folder into your `Windower4/addons/` directory.
2. In-game, run:
   ```
   //lua load JobGear
   ```

## Commands
| Command | Description |
| --- | --- |
| `//jg <JOB>` | Store previously retrieved gear not needed by `<JOB>.lua` & retrieve `<JOB>` gear from the Porter Moogle (omit `<JOB>` for current main job) |
| `//jg get <JOB>` | Retrieve **only** `<JOB>` Lua gear from the Porter Moogle (and add it to your retrieved log) |
| `//jg return` | Store **all** items currently in your retrieved-gear log back to the Porter Moogle |
| `//jg storeall <JOB>` | Sweep & store **all** unused slip-storable gear in bags/wardrobes (not just logged items) |
| `//jg log` | Show items currently tracked in your retrieved-gear log |
| `//jg clearlog` | Clear your retrieved-gear log |
| `//jg preview <JOB>` | Dry-run: prints counts to chat and writes the full breakdown to `data/last_preview.txt` |
| `//jg keep [item name]` | List or add an item to `always_keep` (never stored) |
| `//jg unkeep <item name>` | Remove an item from `always_keep` |
| `//jg file <JOB> <file.lua>` | Map a job to a custom GearSwap `.lua` filename |
| `//jg stop` | Cancel an in-progress run |
| `//jg help` | Show command reference |

## Configuration
Settings are saved to `data/settings.xml` (auto-generated on first load):
- `move_retrieved_to_wardrobe` (`true` by default): automatically moves newly retrieved gear from Inventory into unlocked Mog Wardrobes.
- `unequip_before_run` (`true` by default): runs `//gs equip naked` before scanning/storing/retrieving so equipped pieces can be stored cleanly.
- `unequip_delay` (`1.2`s by default): wait time after `//gs equip naked` before scanning bags.
- `move_delay` (`0.25`s by default): pacing between item moves.
- `porter_delay` (`1.0`s by default): pacing between consecutive Porter Moogle trades.
- `always_keep`: items that will never be stored on slips.
- `job_files`: optional per-job GearSwap filename overrides.
