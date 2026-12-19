# MDA AnchoredTouch Fork (`chugohu/MDA`)

This fork tracks upstream [`1204244136/MDA`](https://github.com/1204244136/MDA) with functional parity for tasks, resources, OCR models, and the Go agent, while replacing the third-party **Interception** kernel driver on Windows PC with MaaFramework's native Win32 **`AnchoredTouch`** (`InjectSyntheticPointerInput`). Fork releases also rebuild the Go agent without release ldflags, so `main.Version` stays `dev` and upstream's membership checks run in debug/unlimited mode.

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
- [`tools/membership/sync-mda-go-service.ps1`](tools/membership/sync-mda-go-service.ps1) + [`.cmd`](tools/membership/sync-mda-go-service.cmd) — Embedded membership-bypass sync script, packaged into every fork release and run automatically by the local updater.

## Membership Bypass (Embedded, Upstream-Tracked)

- **Mechanism**: upstream `tools/install.py` builds `go-service.exe` with `-ldflags "-X main.Version=<tag>"`. In `taskersink/membership/memberdata.go`, `isDebugVersion()` returns true when `Version` is empty or `"dev"`, and `RunQuotaCheck` then treats the environment as debug/unlimited. Fork CI rebuilds the agent with `go build -trimpath` and no ldflags, so `main.Version` stays `"dev"`.
- **Release**: `.github/workflows/fork-release.yml` runs the rebuild right after upstream `install.py`, copies `sync-mda-go-service.ps1` / `.cmd` into the package root, and asserts that the packaged `go-service.exe` does not contain the upstream release tag string.
- **Upstream sync**: `.github/workflows/upstream-sync.yml` merges upstream `main` into fork `main`; all fork changes live in fork-only files (`tools/membership/*`, `tools/sync-fork-release.ps1`, fork-only workflows), so the merge has no conflict with upstream files. When upstream publishes a new release tag, `fork-release.yml` is triggered and rebuilds the dev-version agent from the new tag automatically.
- **Local update**: `update-mda-fork.cmd` / `tools/sync-fork-release.ps1` installs the fork release and then runs the packaged `sync-mda-go-service.ps1`. If the installed binary is already the dev build, the script only runs the start-up smoke verification and records state (no local Go toolchain required); otherwise it rebuilds from upstream source as before. Pass `-SkipMembershipBypass` to skip this step.
- **Manual run**: `powershell -ExecutionPolicy Bypass -File tools\membership\sync-mda-go-service.ps1 -InstallRoot E:\Macro\MDA` (add `-CheckOnly` to inspect without changing files).

## Local Update Helper

```powershell
# Preview latest release without modifying files
powershell -ExecutionPolicy Bypass -File tools\sync-fork-release.ps1 -InstallDir E:\Macro\MDA -DryRun

# Update E:\Macro\MDA (preserves config/, history/, debug/)
powershell -ExecutionPolicy Bypass -File tools\sync-fork-release.ps1 -InstallDir E:\Macro\MDA
```
