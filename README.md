# JobGear (FFXI Windower 4 Addon)

A standalone Windower 4 addon for **Final Fantasy XI** that parses your GearSwap job `.lua` file and automatically stores/retrieves gear with the **Porter Moogle** (leaving all non-Porter items untouched).

## Features
- Parses your GearSwap job file (`GearSwap/data/<Char>_<JOB>.lua`, `<Char>-<JOB>.lua`, or `<JOB>.lua`), ignoring Lua comments and following local `include()` sidecar files.
- Handles both plain item names and augmented gear tables (`{ name="...", augments={...} }`).
- Stores unused slip-storable gear onto your owned Porter Moogle slips (batched safely with inventory-space checks).
- Retrieves all gear needed by the target job from your Porter Moogle slips and moves retrieved gear into unlocked Mog Wardrobes (1–8).
- Returns pulled slips back to their original bags automatically.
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
| `//jg <JOB>` | Store unused slip gear & retrieve `<JOB>` Lua gear from the Porter Moogle (omit `<JOB>` for current main job) |
| `//jg get <JOB>` | Retrieve **only** `<JOB>` Lua gear from the Porter Moogle |
| `//jg store <JOB>` | Store **only** unused slip-storable gear to the Porter Moogle |
| `//jg preview <JOB>` | Dry-run: prints counts to chat and writes the full breakdown to `data/last_preview.txt` |
| `//jg keep [item name]` | List or add an item to `always_keep` (never stored) |
| `//jg unkeep <item name>` | Remove an item from `always_keep` |
| `//jg file <JOB> <file.lua>` | Map a job to a custom GearSwap `.lua` filename |
| `//jg stop` | Cancel an in-progress run |
| `//jg help` | Show command reference |

## Configuration
Settings are saved to `data/settings.xml` (auto-generated on first load):
- `move_retrieved_to_wardrobe` (`true` by default): automatically moves newly retrieved gear from Inventory into unlocked Mog Wardrobes.
- `move_delay` (`0.25`s by default): pacing between item moves.
- `always_keep`: items that will never be stored on slips.
- `job_files`: optional per-job GearSwap filename overrides.
