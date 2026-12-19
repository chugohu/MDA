"""Unit and JSON Schema tests for tools/apply_anchored_touch.py."""

from __future__ import annotations

import importlib.util
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from tools.apply_anchored_touch import (  # noqa: E402
    AAA_BG_CONTROLLER_NAME,
    AAA_CONTROLLER_NAME,
    FORK_GITHUB_URL,
    WELCOME_MARKER,
    apply_patch,
)

HAS_JSONSCHEMA = importlib.util.find_spec("jsonschema") is not None
HAS_OPENCC = importlib.util.find_spec("opencc") is not None


class TestApplyAnchoredTouch(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp_dir = Path(self._tmp.name)
        self.staged_assets = self.tmp_dir / "assets"
        # Copy only files touched or validated by the patcher to keep tests fast.
        self.staged_assets.mkdir(parents=True, exist_ok=True)
        shutil.copy2(REPO_ROOT / "assets" / "interface.json", self.staged_assets / "interface.json")
        shutil.copytree(REPO_ROOT / "assets" / "locales", self.staged_assets / "locales")
        shutil.copytree(REPO_ROOT / "assets" / "tasks", self.staged_assets / "tasks")
        self.schema_dir = REPO_ROOT / "tools" / "schema"

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_patch_and_schema_validation(self) -> None:
        summary = apply_patch(
            self.staged_assets,
            schema_dir=self.schema_dir,
            validate_schema=HAS_JSONSCHEMA,
        )
        if HAS_JSONSCHEMA:
            self.assertTrue(summary["validated_schemas"])

        interface = json.loads((self.staged_assets / "interface.json").read_text(encoding="utf-8"))
        self.assertEqual(interface["github"], FORK_GITHUB_URL)
        self.assertNotIn("mirrorchyan_rid", interface)
        self.assertNotIn("mirrorchyan_multiplatform", interface)

        controllers = interface["controller"]
        names = [c["name"] for c in controllers]
        self.assertEqual(names[0], AAA_CONTROLLER_NAME)
        self.assertEqual(names[1], AAA_BG_CONTROLLER_NAME)
        self.assertIn("ADB", names)

        aaa = controllers[0]
        self.assertTrue(aaa["permission_required"])
        self.assertEqual(aaa["type"], "Win32")
        self.assertEqual(aaa["win32"]["screencap"], "ScreenDC")
        self.assertEqual(aaa["win32"]["mouse"], "AnchoredTouch")
        self.assertEqual(aaa["win32"]["keyboard"], "Seize")
        self.assertEqual(aaa["win32"]["class_regex"], "UnityWndClass")
        self.assertIn("NIKKE", aaa["win32"]["window_regex"])

        aaa_bg = controllers[1]
        self.assertTrue(aaa_bg["permission_required"])
        self.assertEqual(aaa_bg["type"], "Win32")
        self.assertEqual(aaa_bg["win32"]["screencap"], "PrintWindow")
        self.assertEqual(aaa_bg["win32"]["mouse"], "AnchoredTouch")
        self.assertEqual(aaa_bg["win32"]["keyboard"], "Seize")
        self.assertEqual(aaa_bg["win32"]["class_regex"], aaa["win32"]["class_regex"])
        self.assertEqual(aaa_bg["win32"]["window_regex"], aaa["win32"]["window_regex"])

        # LaunchGamePC pretask must allow both AAA and AAA-Background.
        launch_pc = json.loads(
            (self.staged_assets / "tasks" / "pretasks" / "LaunchGamePC.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(
            launch_pc["pretask"]["controller"],
            [AAA_CONTROLLER_NAME, AAA_BG_CONTROLLER_NAME],
        )

        # Locale keys updated.
        for lang in ("zh_cn", "en_us"):
            loc = json.loads(
                (self.staged_assets / "locales" / "interface" / f"{lang}.json").read_text(
                    encoding="utf-8"
                )
            )
            self.assertIn("AnchoredTouch", loc["controller.AAA.label"])
            self.assertIn("AnchoredTouch", loc["controller.AAA.description"])
            self.assertIn("controller.AAA-Background.label", loc)
            self.assertIn("controller.AAA-Background.description", loc)

            welcome = (self.staged_assets / "locales" / f"WELCOME.{lang}.md").read_text(
                encoding="utf-8"
            )
            self.assertIn(WELCOME_MARKER, welcome)

    def test_idempotency(self) -> None:
        apply_patch(
            self.staged_assets,
            schema_dir=self.schema_dir,
            validate_schema=HAS_JSONSCHEMA,
        )
        snapshot_1 = {
            p.relative_to(self.staged_assets): p.read_bytes()
            for p in sorted(self.staged_assets.rglob("*"))
            if p.is_file()
        }

        apply_patch(
            self.staged_assets,
            schema_dir=self.schema_dir,
            validate_schema=HAS_JSONSCHEMA,
        )
        snapshot_2 = {
            p.relative_to(self.staged_assets): p.read_bytes()
            for p in sorted(self.staged_assets.rglob("*"))
            if p.is_file()
        }

        self.assertEqual(snapshot_1, snapshot_2)

    @unittest.skipUnless(HAS_OPENCC, "opencc not installed in current Python environment")
    def test_compatible_with_generate_zh_tw(self) -> None:
        from tools.generate_zh_tw import generate_zh_tw

        apply_patch(
            self.staged_assets,
            schema_dir=self.schema_dir,
            validate_schema=HAS_JSONSCHEMA,
        )
        generate_zh_tw(self.staged_assets)

        zh_tw_path = self.staged_assets / "locales" / "interface" / "zh_tw.json"
        self.assertTrue(zh_tw_path.is_file())
        zh_tw = json.loads(zh_tw_path.read_text(encoding="utf-8"))
        self.assertIn("AnchoredTouch", zh_tw["controller.AAA.description"])
        self.assertIn("controller.AAA-Background.label", zh_tw)

        welcome_tw = (self.staged_assets / "locales" / "WELCOME.zh_tw.md").read_text(
            encoding="utf-8"
        )
        self.assertIn(WELCOME_MARKER, welcome_tw)

    def test_install_dir_backup_and_zh_tw_patch(self) -> None:
        # Simulate an already-installed directory that already has zh_tw.json
        zh_tw_path = self.staged_assets / "locales" / "interface" / "zh_tw.json"
        zh_tw_path.write_text(
            json.dumps(
                {
                    "controller.AAA.label": "AAA",
                    "controller.AAA.description": "old",
                },
                ensure_ascii=False,
                indent=4,
            ),
            encoding="utf-8",
        )
        welcome_tw = self.staged_assets / "locales" / "WELCOME.zh_tw.md"
        welcome_tw.write_text("# MDA\n", encoding="utf-8")

        summary = apply_patch(
            self.staged_assets,
            schema_dir=self.schema_dir,
            validate_schema=HAS_JSONSCHEMA,
            backup=True,
        )
        self.assertIsNotNone(summary["backup_dir"])
        backup_dir = Path(summary["backup_dir"])
        self.assertTrue((backup_dir / "interface.json").is_file())
        self.assertTrue((backup_dir / "locales" / "interface" / "zh_tw.json").is_file())

        patched_tw = json.loads(zh_tw_path.read_text(encoding="utf-8"))
        self.assertIn("AnchoredTouch", patched_tw["controller.AAA.description"])
        self.assertIn("controller.AAA-Background.label", patched_tw)
        self.assertIn(WELCOME_MARKER, welcome_tw.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
