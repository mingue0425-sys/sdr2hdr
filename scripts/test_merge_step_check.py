"""merge_step_check.py: normalising Tune JSON, comparing hash lists, the off-by-default switch check.

Run: python3 -I scripts/test_merge_step_check.py
"""
import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import merge_step_check as msc  # noqa: E402


def run(func, args):
    buffer = io.StringIO()
    with redirect_stdout(buffer):
        status = func(args)
    return status, buffer.getvalue()


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


CONFIG = """public struct HDRConfiguration {
    public var sdrDequantizeStrength: Float
    public var sceneStatisticsGridWidth: Int
    public var highlightRecovery: Float
    public init(
        highlightRecovery: Float = 0,
        sdrDequantizeStrength: Float = 0,
        sceneStatisticsGridWidth: Int = 16
    ) {}
}
"""


class NormalizeTests(unittest.TestCase):
    def normalize(self, files, strips=()):
        with tempfile.TemporaryDirectory() as src, tempfile.TemporaryDirectory() as dest:
            for name, text in files.items():
                write(os.path.join(src, name), text)
            args = [src, dest]
            for text in strips:
                args += ["--strip", text]
            buffer = io.StringIO()
            with redirect_stdout(buffer):
                msc.cmd_normalize(args)
            lines = dict(line.split("  ", 1)[::-1] for line in buffer.getvalue().splitlines())
            contents = {name: open(os.path.join(dest, name), encoding="utf-8").read() for name in lines}
            return lines, contents

    def test_volatile_fields_and_paths_do_not_change_the_hash(self):
        a = {"generatedAt": "2026-01-01", "manifest": "/out/a/m.json", "rows": [{"objective": 0.25, "gitCommit": "x"}]}
        b = {"rows": [{"gitCommit": "y", "objective": 0.25}], "manifest": "/out/b/m.json", "generatedAt": "2027-02-02"}
        first, _ = self.normalize({"s.json": json.dumps(a)}, ["/out/a"])
        second, _ = self.normalize({"s.json": json.dumps(b)}, ["/out/b"])
        self.assertEqual(first["s.json"], second["s.json"])

    def test_last_bit_of_a_score_changes_the_hash(self):
        first, _ = self.normalize({"s.json": '{"objective": 0.123456789012345}'})
        second, _ = self.normalize({"s.json": '{"objective": 0.1234567890123451}'})
        self.assertNotEqual(first["s.json"], second["s.json"])

    def test_jsonl_lines_are_normalised_one_by_one(self):
        _, contents = self.normalize({"p.jsonl": '{"key":"h","value":{"generatedAt":"t","v":1}}\n\n{"key":"r","value":2}\n'})
        self.assertEqual(contents["p.jsonl"], '{"key": "h", "value": {"v": 1}}\n{"key": "r", "value": 2}\n')

    def test_other_files_are_ignored(self):
        lines, _ = self.normalize({"run.log": "x", "sub/s.json": "{}"})
        self.assertEqual(list(lines), [os.path.join("sub", "s.json")])


class CompareListTests(unittest.TestCase):
    def compare(self, base, new):
        with tempfile.TemporaryDirectory() as directory:
            write(os.path.join(directory, "a"), base)
            write(os.path.join(directory, "b"), new)
            return run(msc.cmd_compare_lists, [os.path.join(directory, "a"), os.path.join(directory, "b")])

    def test_same(self):
        status, out = self.compare("1  x.png\n2  y.png\n", "2  y.png\n1  x.png\n")
        self.assertEqual(status, 0)
        self.assertEqual(out.splitlines()[-1], "same 2/2")

    def test_changed_missing_and_new_fail(self):
        status, out = self.compare("1  x.png\n2  y.png\n", "9  x.png\n3  z.png\n")
        self.assertEqual(status, 1)
        self.assertIn("CHANGED  x.png", out)
        self.assertIn("MISSING  y.png", out)
        self.assertIn("NEW      z.png", out)
        self.assertEqual(out.splitlines()[-1], "same 0/2")


class JsonDiffTests(unittest.TestCase):
    def test_shows_the_path_of_a_changed_score(self):
        with tempfile.TemporaryDirectory() as directory:
            write(os.path.join(directory, "a.json"), '{"rows": [{"objective": 0.5}]}')
            write(os.path.join(directory, "b.json"), '{"rows": [{"objective": 0.5000001}]}')
            status, out = run(msc.cmd_json_diff, [os.path.join(directory, "a.json"), os.path.join(directory, "b.json")])
        self.assertEqual(status, 1)
        self.assertIn("$.rows[0].objective: 0.5 -> 0.5000001", out)


class DefaultsTests(unittest.TestCase):
    def check(self, config, extra=None):
        with tempfile.TemporaryDirectory() as repo:
            write(os.path.join(repo, "Sources/HDRCore/HDRConfiguration.swift"), config)
            for path, text in (extra or {}).items():
                write(os.path.join(repo, path), text)
            return run(msc.cmd_defaults, [repo])

    def test_off_defaults_pass_and_absent_switches_are_skipped(self):
        status, out = self.check(CONFIG)
        self.assertEqual(status, 0)
        self.assertIn("sdrDeblockStrength: not in this tree", out)
        self.assertEqual(out.splitlines()[-1], "defaults ok 3")

    def test_a_default_turned_on_fails(self):
        status, out = self.check(CONFIG.replace("highlightRecovery: Float = 0", "highlightRecovery: Float = 0.5"))
        self.assertEqual(status, 1)
        self.assertIn("highlightRecovery: default 0.5", out.splitlines()[-1])

    def test_a_preset_setting_a_switch_fails_but_a_study_tool_does_not(self):
        status, out = self.check(CONFIG, {
            "Sources/HDRCore/HDRPresetResolver.swift": "config.highlightRecovery = 0.25\nconfig.highlightRecovery = 0\n",
            "Sources/HDRSample/SourceStudy.swift": "configuration.highlightRecovery = 1\n",
        })
        self.assertEqual(status, 1)
        self.assertIn("Sources/HDRCore/HDRPresetResolver.swift:1", out)
        self.assertNotIn("HDRSample", out)

    def test_comments_and_comparisons_are_not_setters(self):
        status, _ = self.check(CONFIG, {
            "Sources/HDRCore/HDRProcessor.swift": "// highlightRecovery = 1 turns it on\nif c.highlightRecovery == 1 {}\n",
        })
        self.assertEqual(status, 0)

    def test_grid_width_default_is_16(self):
        status, out = self.check(CONFIG.replace("sceneStatisticsGridWidth: Int = 16", "sceneStatisticsGridWidth: Int = 64"))
        self.assertEqual(status, 1)
        self.assertIn("sceneStatisticsGridWidth", out)


if __name__ == "__main__":
    unittest.main()
