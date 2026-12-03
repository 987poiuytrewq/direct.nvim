from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from scripts.check_coverage import (
    check_baseline_transition,
    evaluate,
    applicable_report_files,
    applicable_source_files,
    markdown_table,
    parse_summary,
    tracked_source_files,
)


def summary(*rows, total=88.0):
    lines = [
        "Summary",
        "",
        "File                              Hits  Missed Coverage",
        "--------------------------------------------------------",
    ]
    for path, hits, missed, coverage in rows:
        lines.append(f"{path:<34} {hits:<5} {missed:<6} {coverage:.2f}%")
    lines.append(f"{'Total':<34} 1000  120    {total:.2f}%")
    return "\n".join(lines) + "\n"


class CoveragePolicyTests(unittest.TestCase):
    def setUp(self):
        self.policy = {
            "file_floor": 90.0,
            "platforms": {
                "Linux": {
                    "measured_total": 88.0,
                    "total_floor": 87.5,
                    "allowlist": {},
                },
            },
        }

    def test_unlisted_file_below_floor_fails(self):
        text = summary(("lua/direct/new.lua", 60, 40, 60.0))
        _, errors, _ = evaluate(text, self.policy, "Linux")
        self.assertIn("lua/direct/new.lua: 60.00% is below the 90.00% floor", errors[0])

    def test_never_loaded_source_is_added_as_zero_and_fails_the_floor(self):
        text = summary(("lua/direct/covered.lua", 90, 10, 90.0))
        rows, errors, _ = evaluate(
            text,
            self.policy,
            "Linux",
            source_files=["lua/direct/covered.lua", "lua/direct/new-module.lua"],
        )
        self.assertEqual(rows[0][0], "lua/direct/new-module.lua")
        self.assertEqual(rows[0][1]["coverage"], 0.0)
        self.assertTrue(any("lua/direct/new-module.lua: 0.00%" in error for error in errors))

    def test_source_inventory_includes_only_tracked_lua_under_configured_roots(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "lua/direct").mkdir(parents=True)
            (root / "plugin").mkdir()
            (root / "ftplugin").mkdir()
            (root / "tests/plugin").mkdir(parents=True)
            tracked = [
                "lua/direct/covered.lua",
                "plugin/direct.lua",
                "ftplugin/direct.lua",
                "tests/plugin/not-source.lua",
            ]
            for relative in tracked:
                path = root / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("-- fixture\n", encoding="utf-8")
            (root / "lua/direct/untracked.lua").write_text("-- untracked\n", encoding="utf-8")
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            subprocess.run(["git", "add", "--", *tracked], cwd=root, check=True)

            self.assertEqual(
                tracked_source_files(root, ["lua/direct", "plugin", "ftplugin"]),
                ["ftplugin/direct.lua", "lua/direct/covered.lua", "plugin/direct.lua"],
            )

    def test_all_below_floor_files_fail_without_allowlist_exceptions(self):
        text = summary(("lua/direct/history/reverse.lua", 80, 20, 80.0))
        _, errors, _ = evaluate(text, self.policy, "Linux")
        self.assertTrue(any("lua/direct/history/reverse.lua: 80.00% is below the 90.00% floor" in error for error in errors))

    def test_total_floor_is_enforced(self):
        text = summary(("lua/direct/ok.lua", 90, 10, 90.0), total=87.4)
        _, errors, _ = evaluate(text, self.policy, "Linux")
        self.assertTrue(any("total coverage 87.40% is below the 87.50%" in error for error in errors))

    def test_total_floor_must_be_below_its_recorded_measurement(self):
        policy = {
            "file_floor": 90.0,
            "platforms": {
                "Linux": {
                    "measured_total": 87.5,
                    "total_floor": 87.5,
                    "allowlist": {},
                },
            },
        }
        text = summary(("lua/direct/ok.lua", 90, 10, 90.0), total=88.0)
        _, errors, _ = evaluate(text, policy, "Linux")
        self.assertTrue(any("must be just below the recorded measurement" in error for error in errors))

    def test_absolute_summary_paths_are_made_repo_relative(self):
        text = summary(("/checkout/lua/direct/ok.lua", 90, 10, 90.0))
        files, _ = parse_summary(text, Path("/checkout"))
        self.assertIn("lua/direct/ok.lua", files)

    def test_windows_summary_paths_are_made_repo_relative_off_windows(self):
        text = summary(
            (r"D:\a\direct.nvim\direct.nvim\lua\direct\ok.lua", 90, 10, 90.0)
        )
        files, _ = parse_summary(text, r"D:\a\direct.nvim\direct.nvim")
        self.assertIn("lua/direct/ok.lua", files)

    def test_baseline_transition_allows_raise_and_exception_removal(self):
        previous = {
            "file_floor": 70,
            "source_roots": ["lua/direct", "plugin", "ftplugin"],
            "platforms": {
                "Linux": {
                    "total_floor": 87.5,
                    "allowlist": {},
                },
            },
        }
        current = {
            "file_floor": 70,
            "source_roots": ["lua/direct", "plugin", "ftplugin"],
            "platforms": {
                "Linux": {
                    "total_floor": 87.6,
                    "allowlist": {},
                },
            },
        }
        self.assertEqual(check_baseline_transition(previous, current), [])

    def test_baseline_transition_rejects_allowlist_growth_and_lowered_figure(self):
        previous = {
            "file_floor": 70,
            "source_roots": ["lua/direct", "plugin"],
            "platforms": {
                "Linux": {
                    "total_floor": 87.5,
                    "allowlist": {},
                },
            },
        }
        current = {
            "file_floor": 70,
            "source_roots": ["lua/direct"],
            "platforms": {
                "Linux": {
                    "total_floor": 87.4,
                    "allowlist": {},
                },
            },
        }
        errors = check_baseline_transition(previous, current)
        self.assertTrue(any("total floor decreased" in error for error in errors))
        self.assertTrue(any("coverage source root was removed: plugin" in error for error in errors))

    def test_baseline_transition_allows_removing_a_profile_its_os_still_has(self):
        def baseline(*platforms):
            return {
                "file_floor": 90,
                "source_roots": ["lua/direct"],
                "platforms": {
                    platform: {"total_floor": 87.5, "allowlist": {}} for platform in platforms
                },
            }

        previous = baseline("Linux", "macOS", "macOS-stable", "Windows", "Windows-stable")
        current = baseline("Linux", "macOS-stable", "Windows-stable")
        self.assertEqual(check_baseline_transition(previous, current), [])

    def test_baseline_transition_rejects_removing_an_os_last_profile(self):
        def baseline(*platforms):
            return {
                "file_floor": 90,
                "source_roots": ["lua/direct"],
                "platforms": {
                    platform: {"total_floor": 87.5, "allowlist": {}} for platform in platforms
                },
            }

        previous = baseline("Linux", "macOS", "macOS-stable")
        current = baseline("Linux")
        errors = check_baseline_transition(previous, current)
        self.assertEqual(
            errors,
            [
                "coverage baseline removed platform profile 'macOS', the last profile for 'macOS'",
                "coverage baseline removed platform profile 'macOS-stable', "
                "the last profile for 'macOS'",
            ],
        )

    def test_platform_applicability_excludes_only_other_os_module(self):
        sources = [
            "lua/direct/platform/linux.lua",
            "lua/direct/platform/darwin.lua",
            "lua/direct/platform/posix.lua",
            "lua/direct/platform/windows.lua",
            "lua/direct/history/history.lua",
        ]
        self.assertEqual(
            applicable_source_files(sources, "Windows"),
            ["lua/direct/platform/windows.lua", "lua/direct/history/history.lua"],
        )
        self.assertEqual(
            applicable_source_files(sources, "macOS-stable"),
            [
                "lua/direct/platform/darwin.lua",
                "lua/direct/platform/posix.lua",
                "lua/direct/history/history.lua",
            ],
        )
        self.assertEqual(
            applicable_source_files(sources, "Linux-stable"),
            [
                "lua/direct/platform/linux.lua",
                "lua/direct/platform/posix.lua",
                "lua/direct/history/history.lua",
            ],
        )

    def test_platform_applicability_reuses_posix_adapter_without_duplicate_coverage(self):
        sources = [
            "lua/direct/platform/posix.lua",
            "lua/direct/platform/linux.lua",
            "lua/direct/platform/darwin.lua",
            "lua/direct/platform/windows.lua",
        ]
        self.assertEqual(
            applicable_source_files(sources, "Linux"),
            ["lua/direct/platform/posix.lua", "lua/direct/platform/linux.lua"],
        )
        self.assertEqual(
            applicable_source_files(sources, "macOS"),
            ["lua/direct/platform/posix.lua", "lua/direct/platform/darwin.lua"],
        )
        self.assertEqual(
            applicable_source_files(sources, "Windows"),
            ["lua/direct/platform/windows.lua"],
        )

    def test_platform_report_inventory_does_not_count_other_os_rows(self):
        rows = {
            "lua/direct/platform/posix.lua": {"hits": 95, "missed": 5, "coverage": 95.0},
            "lua/direct/platform/linux.lua": {"hits": 9, "missed": 1, "coverage": 90.0},
            "lua/direct/platform/darwin.lua": {"hits": 0, "missed": 10, "coverage": 0.0},
            "lua/direct/platform/windows.lua": {"hits": 0, "missed": 50, "coverage": 0.0},
        }
        sources = list(rows)
        linux = applicable_report_files(rows, sources, "Linux")
        macos = applicable_report_files(rows, sources, "macOS")
        windows = applicable_report_files(rows, sources, "Windows")
        self.assertEqual(set(linux), {"lua/direct/platform/posix.lua", "lua/direct/platform/linux.lua"})
        self.assertEqual(set(macos), {"lua/direct/platform/posix.lua", "lua/direct/platform/darwin.lua"})
        self.assertEqual(set(windows), {"lua/direct/platform/windows.lua"})

    def test_platform_evaluation_ignores_unapplicable_source_and_report_rows(self):
        policy = {
            "file_floor": 90.0,
            "platforms": {
                "Windows": {
                    "measured_total": 88.0,
                    "total_floor": 87.9,
                },
            },
        }
        text = summary(
            ("lua/direct/platform/posix.lua", 0, 10, 0.0),
            ("lua/direct/platform/darwin.lua", 0, 10, 0.0),
            ("lua/direct/platform/linux.lua", 0, 10, 0.0),
            ("lua/direct/platform/windows.lua", 9, 1, 90.0),
            ("lua/direct/ok.lua", 95, 5, 95.0),
        )
        rows, errors, _ = evaluate(
            text,
            policy,
            "Windows",
            source_files=[
                "lua/direct/platform/posix.lua",
                "lua/direct/platform/darwin.lua",
                "lua/direct/platform/linux.lua",
                "lua/direct/platform/windows.lua",
                "lua/direct/ok.lua",
            ],
        )
        self.assertNotIn("lua/direct/platform/posix.lua", [row[0] for row in rows])
        self.assertNotIn("lua/direct/platform/linux.lua", [row[0] for row in rows])
        self.assertNotIn("lua/direct/platform/darwin.lua", [row[0] for row in rows])
        self.assertEqual(errors, [])

    def test_summary_rows_are_sorted_lowest_first(self):
        text = summary(
            ("lua/direct/high.lua", 90, 10, 90.0),
            ("lua/direct/low.lua", 65, 35, 65.0),
        )
        rows, total = parse_summary(text)
        table = markdown_table(
            [(path, row, "at/above floor") for path, row in sorted(
                rows.items(), key=lambda item: (float(item[1]["coverage"]), item[0])
            )],
            "Linux",
            total,
        )
        self.assertLess(table.index("lua/direct/low.lua"), table.index("lua/direct/high.lua"))


if __name__ == "__main__":
    unittest.main()
