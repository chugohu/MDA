# MDA AnchoredTouch Fork (`chugohu/MDA`)

This fork tracks upstream [`1204244136/MDA`](https://github.com/1204244136/MDA) with 100% functional parity (tasks, resources, OCR models, Go agent, and membership/licensing untouched), while replacing the third-party **Interception** kernel driver on Windows PC with MaaFramework's native Win32 **`AnchoredTouch`** (`InjectSyntheticPointerInput`).

## Why?

- **Zero kernel driver**: No Interception driver installation required.
- **Anti-cheat coexistence**: Interception conflicts with EA Javelin Anticheat / EAC (e.g., Apex Legends, Battlefield). `AnchoredTouch` uses native Windows pointer injection and works cleanly alongside NIKKE's `ACE-ADVT` and EA/EAC games.
- **Zero config migration**: Keeps the default controller name `"AAA"`, so existing MDA user configurations and task filters work out of the box.

## Controllers Provided

| Controller | Screencap | Mouse | Keyboard | Notes |
| --- | --- | --- | --- | --- |
| `AAA` (default) | `ScreenDC` | `AnchoredTouch` | `Seize` | Foreground default, empirically verified on NIKKE PC with `ACE-ADVT` active |
| `AAA-Background` | `PrintWindow` | `AnchoredTouch` | `Seize` | Background-capable screencap alternative (also enabled for `LaunchGamePC`) |
| `ADB` / legacy Win32 | Unchanged | Unchanged | Unchanged | Preserved from upstream |

## Architecture (Zero Merge-Conflict Design)

All upstream files remain unmodified in git. Fork additions live in dedicated files:

- [`tools/apply_anchored_touch.py`](tools/apply_anchored_touch.py) — Idempotent patcher with MaaFramework JSON Schema validation (`--validate-schema`), usable both at CI build time (`--repo-root`) and on an existing local install (`--install-dir --backup`).
- [`tools/verify/test_apply_anchored_touch.py`](tools/verify/test_apply_anchored_touch.py) — Unit, schema, idempotency, and `zh_tw` generation tests.
- [`.github/workflows/fork-release.yml`](.github/workflows/fork-release.yml) — Builds Windows `x86_64` releases directly from exact upstream tags (`1204244136/MDA@v*`) using unmodified `tools/install.py` after running `apply_anchored_touch.py`.
- [`.github/workflows/upstream-sync.yml`](.github/workflows/upstream-sync.yml) — Runs every 6 hours to sync upstream `main` and automatically trigger `fork-release.yml` whenever upstream publishes a new release tag.
- [`tools/sync-fork-release.ps1`](tools/sync-fork-release.ps1) — Windows helper script to update a local MDA installation (`E:\Macro\MDA`) while preserving `config/`, `history/`, and `debug/`.

## Local Update Helper

```powershell
# Preview latest release without modifying files
powershell -ExecutionPolicy Bypass -File tools\sync-fork-release.ps1 -InstallDir E:\Macro\MDA -DryRun

# Update E:\Macro\MDA (preserves config/, history/, debug/)
powershell -ExecutionPolicy Bypass -File tools\sync-fork-release.ps1 -InstallDir E:\Macro\MDA
```
