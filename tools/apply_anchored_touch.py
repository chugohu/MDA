#!/usr/bin/env python3
"""Patch MDA assets or an installed MDA directory to use native Win32 AnchoredTouch.

Replaces the Interception kernel-driver mouse method on the default ``AAA``
controller with MaaFramework's native Win32 ``AnchoredTouch``
(``InjectSyntheticPointerInput``), adds an ``AAA-Background`` (``PrintWindow`` +
``AnchoredTouch``) option, updates controller filters in task manifests, updates
locales/welcome notices, and optionally validates against MaaFramework JSON
schemas.

This script is strictly idempotent: running it multiple times produces
byte-for-byte identical output.
"""

from __future__ import annotations

import argparse
import copy
import datetime as dt
import json
import shutil
import sys
from pathlib import Path
from typing import Any

FORK_GITHUB_URL = "https://github.com/chugohu/MDA"
DEFAULT_CLASS_REGEX = "UnityWndClass"
DEFAULT_WINDOW_REGEX = "(NIKKE|勝利女神：妮姬)"

AAA_CONTROLLER_NAME = "AAA"
AAA_BG_CONTROLLER_NAME = "AAA-Background"

WELCOME_MARKER = "<!-- mda-anchored-touch-fork -->"

LOCALE_UPDATES: dict[str, dict[str, str]] = {
    "zh_cn": {
        "controller.AAA.label": "AAA (AnchoredTouch)",
        "controller.AAA.description": (
            "PC 端默认控制器（AnchoredTouch 原生触控注入，免安装 Interception 驱动，"
            "不与 EA Javelin / EAC / Apex 等反作弊冲突）"
        ),
        "controller.AAA-Background.label": "AAA-后台 (PrintWindow + AnchoredTouch)",
        "controller.AAA-Background.description": (
            "PC 端后台截图控制器（PrintWindow 截图 + AnchoredTouch 触控注入，"
            "免安装 Interception 驱动，窗口被遮挡时也可截图）"
        ),
    },
    "en_us": {
        "controller.AAA.label": "AAA (AnchoredTouch)",
        "controller.AAA.description": (
            "Default PC controller using native Win32 AnchoredTouch "
            "(no Interception driver required; compatible with EA Javelin / EAC / Apex)."
        ),
        "controller.AAA-Background.label": "AAA-Background (PrintWindow + AnchoredTouch)",
        "controller.AAA-Background.description": (
            "Background-capable PC controller using PrintWindow + AnchoredTouch "
            "(no Interception driver required)."
        ),
    },
    "zh_tw": {
        "controller.AAA.label": "AAA (AnchoredTouch)",
        "controller.AAA.description": (
            "PC 端預設控制器（AnchoredTouch 原生觸控注入，免安裝 Interception 驅動，"
            "不與 EA Javelin / EAC / Apex 等反作弊衝突）"
        ),
        "controller.AAA-Background.label": "AAA-背景 (PrintWindow + AnchoredTouch)",
        "controller.AAA-Background.description": (
            "PC 端背景截圖控制器（PrintWindow 截圖 + AnchoredTouch 觸控注入，"
            "免安裝 Interception 驅動，視窗被遮擋時也可截圖）"
        ),
    },
}

WELCOME_BANNERS: dict[str, str] = {
    "zh_cn": (
        f"{WELCOME_MARKER}\n"
        "> ✅ **AnchoredTouch 分支版（chugohu/MDA）**：默认 `AAA` 控制器已切换为 "
        "MaaFramework 原生 Win32 `AnchoredTouch`（`ScreenDC` + `AnchoredTouch` + `Seize`），"
        "另提供 `AAA-Background`（`PrintWindow` + `AnchoredTouch`）。"
        "**无需安装 Interception 驱动**，不与 EA Javelin / EAC / Apex 等反作弊冲突。"
        "其余任务、资源与上游 `1204244136/MDA` 保持一致。\n\n"
    ),
    "en_us": (
        f"{WELCOME_MARKER}\n"
        "> ✅ **AnchoredTouch Fork (`chugohu/MDA`)**: The default `AAA` controller uses "
        "MaaFramework's native Win32 `AnchoredTouch` (`ScreenDC` + `AnchoredTouch` + `Seize`), "
        "with `AAA-Background` (`PrintWindow` + `AnchoredTouch`) also available. "
        "**No Interception kernel driver is required**, avoiding conflicts with "
        "EA Javelin / EAC / Apex anti-cheat. All tasks and resources stay in parity with "
        "upstream `1204244136/MDA`.\n\n"
    ),
    "zh_tw": (
        f"{WELCOME_MARKER}\n"
        "> ✅ **AnchoredTouch 分支版（chugohu/MDA）**：預設 `AAA` 控制器已切換為 "
        "MaaFramework 原生 Win32 `AnchoredTouch`（`ScreenDC` + `AnchoredTouch` + `Seize`），"
        "另提供 `AAA-Background`（`PrintWindow` + `AnchoredTouch`）。"
        "**無需安裝 Interception 驅動**，不與 EA Javelin / EAC / Apex 等反作弊衝突。"
        "其餘任務、資源與上游 `1204244136/MDA` 保持一致。\n\n"
    ),
}


def _read_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def _write_json(path: Path, data: Any) -> None:
    content = json.dumps(data, ensure_ascii=False, indent=4) + "\n"
    path.write_text(content, encoding="utf-8", newline="\n")


def patch_interface_dict(
    interface: dict[str, Any],
    *,
    github_url: str | None = FORK_GITHUB_URL,
    remove_mirrorchyan: bool = True,
) -> dict[str, Any]:
    """Return a patched copy of an interface.json dictionary."""
    result = copy.deepcopy(interface)

    if github_url:
        result["github"] = github_url
    if remove_mirrorchyan:
        result.pop("mirrorchyan_rid", None)
        result.pop("mirrorchyan_multiplatform", None)

    controllers = result.get("controller")
    if not isinstance(controllers, list):
        raise ValueError("interface.json missing 'controller' list")

    aaa_index: int | None = None
    for idx, ctrl in enumerate(controllers):
        if isinstance(ctrl, dict) and ctrl.get("name") == AAA_CONTROLLER_NAME:
            aaa_index = idx
            break

    if aaa_index is None:
        raise ValueError(f"Controller '{AAA_CONTROLLER_NAME}' not found in interface.json")

    aaa_ctrl = controllers[aaa_index]
    existing_win32 = aaa_ctrl.get("win32") if isinstance(aaa_ctrl.get("win32"), dict) else {}
    class_regex = existing_win32.get("class_regex", DEFAULT_CLASS_REGEX)
    window_regex = existing_win32.get("window_regex", DEFAULT_WINDOW_REGEX)

    aaa_ctrl["name"] = AAA_CONTROLLER_NAME
    aaa_ctrl["label"] = "$controller.AAA.label"
    aaa_ctrl["description"] = "$controller.AAA.description"
    aaa_ctrl["type"] = "Win32"
    aaa_ctrl["permission_required"] = True
    aaa_ctrl["win32"] = {
        "class_regex": class_regex,
        "window_regex": window_regex,
        "screencap": "ScreenDC",
        "mouse": "AnchoredTouch",
        "keyboard": "Seize",
    }

    aaa_bg_ctrl: dict[str, Any] = {
        "name": AAA_BG_CONTROLLER_NAME,
        "label": "$controller.AAA-Background.label",
        "description": "$controller.AAA-Background.description",
        "type": "Win32",
        "permission_required": True,
        "win32": {
            "class_regex": class_regex,
            "window_regex": window_regex,
            "screencap": "PrintWindow",
            "mouse": "AnchoredTouch",
            "keyboard": "Seize",
        },
    }

    # Remove any existing AAA-Background entry before inserting right after AAA
    # so the result is always identically ordered and idempotent.
    new_controllers: list[dict[str, Any]] = []
    for ctrl in controllers:
        if isinstance(ctrl, dict) and ctrl.get("name") == AAA_BG_CONTROLLER_NAME:
            continue
        new_controllers.append(ctrl)
        if isinstance(ctrl, dict) and ctrl.get("name") == AAA_CONTROLLER_NAME:
            new_controllers.append(aaa_bg_ctrl)

    result["controller"] = new_controllers
    return result


def _patch_controller_lists_recursive(obj: Any) -> bool:
    """Ensure any 'controller' list containing 'AAA' also includes 'AAA-Background'."""
    changed = False
    if isinstance(obj, dict):
        ctrl_val = obj.get("controller")
        if isinstance(ctrl_val, list) and AAA_CONTROLLER_NAME in ctrl_val:
            if AAA_BG_CONTROLLER_NAME not in ctrl_val:
                insert_pos = ctrl_val.index(AAA_CONTROLLER_NAME) + 1
                ctrl_val.insert(insert_pos, AAA_BG_CONTROLLER_NAME)
                changed = True
        for v in obj.values():
            if _patch_controller_lists_recursive(v):
                changed = True
    elif isinstance(obj, list):
        for item in obj:
            if _patch_controller_lists_recursive(item):
                changed = True
    return changed


def patch_locale_dict(locale_data: dict[str, str], lang: str) -> dict[str, str]:
    updates = LOCALE_UPDATES.get(lang)
    if not updates:
        return copy.deepcopy(locale_data)
    merged = copy.deepcopy(locale_data)
    merged.update(updates)
    return dict(sorted(merged.items()))


def patch_welcome_text(text: str, lang: str) -> str:
    banner = WELCOME_BANNERS.get(lang)
    if not banner or WELCOME_MARKER in text:
        return text
    return banner + text


def validate_against_schema(
    data_path: Path,
    schema_path: Path,
) -> list[str]:
    """Validate a JSON file against a JSON Schema file; return error messages."""
    try:
        from jsonschema import Draft7Validator, Draft202012Validator
    except ImportError as exc:
        raise RuntimeError(
            "jsonschema is required for --validate-schema. "
            "Run via 'uv run --frozen --only-group install python ...' or install jsonschema."
        ) from exc

    schema = _read_json(schema_path)
    data = _read_json(data_path)
    schema_uri = str(schema.get("$schema", ""))
    validator_cls = Draft7Validator if "draft-07" in schema_uri or "draft/07" in schema_uri else Draft202012Validator
    validator = validator_cls(schema)
    errors = sorted(validator.iter_errors(data), key=lambda e: list(e.path))
    return [
        f"{'/'.join(str(p) for p in err.path) or '<root>'}: {err.message}"
        for err in errors
    ]


def _backup_files(base_dir: Path, files: list[Path]) -> Path:
    stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    backup_root = base_dir / f".anchored_touch_backup_{stamp}"
    for path in files:
        if not path.exists():
            continue
        rel = path.relative_to(base_dir)
        dest = backup_root / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, dest)
    return backup_root


def apply_patch(
    target_dir: Path,
    *,
    schema_dir: Path | None = None,
    validate_schema: bool = False,
    github_url: str | None = FORK_GITHUB_URL,
    remove_mirrorchyan: bool = True,
    backup: bool = False,
) -> dict[str, Any]:
    """Apply AnchoredTouch patches to an assets/ or install/ directory."""
    target_dir = target_dir.resolve()
    interface_path = target_dir / "interface.json"
    if not interface_path.is_file():
        raise FileNotFoundError(f"interface.json not found at {interface_path}")

    locale_files = {
        lang: target_dir / "locales" / "interface" / f"{lang}.json"
        for lang in ("zh_cn", "en_us", "zh_tw")
    }
    welcome_files = {
        lang: target_dir / "locales" / f"WELCOME.{lang}.md"
        for lang in ("zh_cn", "en_us", "zh_tw")
    }
    tasks_dir = target_dir / "tasks"
    task_files = sorted(tasks_dir.rglob("*.json")) if tasks_dir.is_dir() else []

    candidate_backup_files: list[Path] = [interface_path]
    candidate_backup_files.extend(p for p in locale_files.values() if p.is_file())
    candidate_backup_files.extend(p for p in welcome_files.values() if p.is_file())
    candidate_backup_files.extend(task_files)

    backup_dir: Path | None = None
    if backup:
        backup_dir = _backup_files(target_dir, candidate_backup_files)

    modified_files: list[Path] = []

    # 1. Patch interface.json
    interface_data = _read_json(interface_path)
    patched_interface = patch_interface_dict(
        interface_data,
        github_url=github_url,
        remove_mirrorchyan=remove_mirrorchyan,
    )
    _write_json(interface_path, patched_interface)
    modified_files.append(interface_path)

    # 2. Patch locales/interface/*.json
    for lang, loc_path in locale_files.items():
        if not loc_path.is_file():
            continue
        loc_data = _read_json(loc_path)
        patched_loc = patch_locale_dict(loc_data, lang)
        _write_json(loc_path, patched_loc)
        modified_files.append(loc_path)

    # 3. Patch locales/WELCOME.*.md
    for lang, welcome_path in welcome_files.items():
        if not welcome_path.is_file():
            continue
        original_text = welcome_path.read_text(encoding="utf-8")
        patched_text = patch_welcome_text(original_text, lang)
        if patched_text != original_text:
            welcome_path.write_text(patched_text, encoding="utf-8", newline="\n")
            modified_files.append(welcome_path)

    # 4. Patch task manifests that filter by controller ["AAA"]
    modified_task_files: list[Path] = []
    for task_path in task_files:
        task_data = _read_json(task_path)
        if _patch_controller_lists_recursive(task_data):
            _write_json(task_path, task_data)
            modified_files.append(task_path)
            modified_task_files.append(task_path)

    # 5. Optional JSON Schema validation
    validated_schemas: list[str] = []
    if validate_schema:
        if schema_dir is None:
            raise ValueError("schema_dir must be provided when validate_schema=True")
        interface_schema = schema_dir / "interface.schema.json"
        if not interface_schema.is_file():
            raise FileNotFoundError(f"Schema not found: {interface_schema}")
        errors = validate_against_schema(interface_path, interface_schema)
        if errors:
            raise ValueError(
                f"interface.json failed schema validation:\n" + "\n".join(f"  - {e}" for e in errors)
            )
        validated_schemas.append(str(interface_schema))

        import_schema = schema_dir / "interface_import.schema.json"
        if import_schema.is_file():
            for task_path in modified_task_files:
                task_errors = validate_against_schema(task_path, import_schema)
                if task_errors:
                    raise ValueError(
                        f"{task_path} failed schema validation:\n"
                        + "\n".join(f"  - {e}" for e in task_errors)
                    )
            if modified_task_files:
                validated_schemas.append(str(import_schema))

    return {
        "target_dir": str(target_dir),
        "modified_files": [str(p) for p in modified_files],
        "modified_task_files": [str(p) for p in modified_task_files],
        "validated_schemas": validated_schemas,
        "backup_dir": str(backup_dir) if backup_dir else None,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--repo-root",
        type=Path,
        default=None,
        help="Path to MDA repository root (patches <repo-root>/assets).",
    )
    mode.add_argument(
        "--install-dir",
        type=Path,
        default=None,
        help="Path to an installed/packaged MDA directory (patches <install-dir>/interface.json directly).",
    )
    parser.add_argument(
        "--schema-dir",
        type=Path,
        default=None,
        help="Directory containing interface.schema.json (defaults to <repo-root>/tools/schema or script sibling).",
    )
    parser.add_argument(
        "--validate-schema",
        action="store_true",
        help="Validate patched JSON files against MaaFramework JSON schemas.",
    )
    parser.add_argument(
        "--github-url",
        default=FORK_GITHUB_URL,
        help=f"GitHub repository URL to write into interface.json (default: {FORK_GITHUB_URL}).",
    )
    parser.add_argument(
        "--keep-mirrorchyan",
        action="store_true",
        help="Keep mirrorchyan_rid / mirrorchyan_multiplatform fields instead of removing them.",
    )
    parser.add_argument(
        "--backup",
        action="store_true",
        help="Create a timestamped backup directory before modifying files.",
    )
    args = parser.parse_args(argv)

    script_repo_root = Path(__file__).resolve().parent.parent
    if args.install_dir is not None:
        target_dir = args.install_dir.resolve()
        default_schema_dir = script_repo_root / "tools" / "schema"
    else:
        repo_root = (args.repo_root or script_repo_root).resolve()
        target_dir = repo_root / "assets"
        default_schema_dir = repo_root / "tools" / "schema"

    schema_dir = args.schema_dir.resolve() if args.schema_dir else default_schema_dir

    summary = apply_patch(
        target_dir,
        schema_dir=schema_dir,
        validate_schema=args.validate_schema,
        github_url=args.github_url,
        remove_mirrorchyan=not args.keep_mirrorchyan,
        backup=args.backup,
    )
    print(f"Applied AnchoredTouch patch to: {summary['target_dir']}")
    if summary["backup_dir"]:
        print(f"Backup created at: {summary['backup_dir']}")
    print(f"Modified {len(summary['modified_files'])} file(s).")
    if summary["validated_schemas"]:
        print("Schema validation PASSED.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
