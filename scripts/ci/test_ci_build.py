#!/usr/bin/env python3
"""Pure-logic tests for ci_build.py: python3 scripts/ci/test_ci_build.py"""
import os
import re
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ci_build as cb  # noqa: E402

WORKFLOW = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", ".github", "workflows", "build-ipa.yml")


class Limits(unittest.TestCase):
    def test_numbers_from_the_decision_note(self):
        # Intel runs of 2026-12: Install tools and Build release IPA; ARM had two builds.
        self.assertEqual(cb.step_limit([23, 29, 25, 28, 25], [], 600), (180, "mean of 5 runs"))
        self.assertEqual(cb.step_limit([214, 218, 112, 224, 228], [], 1800)[0], 600)
        self.assertEqual(cb.step_limit([159, 130], [], 1800), (660, "2 run(s) only"))

    def test_slow_success_is_left_out(self):
        # A 25-minute success among 3-4 minute builds must not lift the limit for the next five builds.
        limit, how = cb.step_limit([1500, 200, 210, 190, 205], [], 1800)
        self.assertEqual(how, "mean of 4 runs")
        self.assertEqual(limit, 660)

    def test_three_or_four_runs_use_the_mean(self):
        self.assertEqual(cb.step_limit([100, 100, 100], [], 1800)[0], 300)

    def test_other_runner_times_one_and_a_half(self):
        limit, how = cb.step_limit([], [200, 200, 200, 200, 200], 1800)
        self.assertEqual(how, "other runner x1.5")
        self.assertEqual(limit, 900)

    def test_no_history_falls_back_to_the_ceiling(self):
        self.assertEqual(cb.step_limit([], [100, 100], 600), (600, "no norm: first build, ceilings"))
        self.assertEqual(cb.step_limit([], [], 1800)[0], 1800)

    def test_limit_never_exceeds_the_ceiling(self):
        self.assertEqual(cb.step_limit([500, 500, 500], [], 600)[0], 600)

    def test_short_steps_get_two_minutes_of_slack(self):
        self.assertEqual(cb.step_limit([3, 3, 3, 3, 3], [], 3600)[0], 180)

    def test_only_five_newest_samples_count(self):
        self.assertEqual(cb.step_limit([60, 60, 60, 60, 60, 900, 900], [], 3600)[0], 180)

    def test_ceilings_match_the_workflow(self):
        text = open(WORKFLOW, encoding="utf-8").read()
        found = {}
        for block in re.split(r"\n      - ", text)[1:]:  # [0]: header and job
            name = re.search(r"^(?:name: (.+)|uses: .*\n\s+name: (.+))", block)
            tm = re.search(r"^\s+timeout-minutes: (\d+)", block, re.M)
            if name and tm:
                found[(name.group(1) or name.group(2)).strip()] = int(tm.group(1))
        self.assertEqual(found, cb.CEILINGS_MIN)
        self.assertIn(f"timeout-minutes: {cb.JOB_CEILING_MIN}\n", text)

    def test_ceiling_for_repeated_step_names(self):
        self.assertEqual(cb.ceiling_for("Build release IPA"), 1800)
        self.assertEqual(cb.ceiling_for("Run actions/checkout@v5 #3"), 3600)


class Steps(unittest.TestCase):
    def test_step_keys_are_unique(self):
        self.assertEqual(cb.step_keys(["a", "b", "a", "a"]), ["a", "b", "a #2", "a #3"])

    def test_classify(self):
        self.assertEqual(cb.classify("Install tools", "x\n::error::Homebrew has no sonoma bottle for: llvm", "failure"),
                         "nobottle")
        self.assertEqual(cb.classify("Download IPA", "curl: (28) Operation timed out", "failure"), "transient")
        self.assertEqual(cb.classify("Set up job", "", "failure"), "transient")
        self.assertEqual(cb.classify("Build release IPA", "error: use of undeclared identifier", "failure"), "failed")
        self.assertEqual(cb.classify("Download IPA", "::error::The IPA link returned HTML", "failure"), "failed")
        self.assertEqual(cb.classify("x", "", "success"), "success")

    def test_head_tail(self):
        lines = [f"l{i}" for i in range(100)]
        out = cb.head_tail(lines, 3)
        self.assertEqual(out[:3], ["l0", "l1", "l2"])
        self.assertEqual(out[-3:], ["l97", "l98", "l99"])
        self.assertIn("94 lines left out", out[3])
        self.assertEqual(cb.head_tail(["\x1b[36;1mhi\x1b[0m"]), ["hi"])


class Notes(unittest.TestCase):
    SUBJECTS = [
        "Merge branch 'fix/liked-poll' into dev",
        "Merge remote-tracking branch 'origin/main' into dev",
        "Merge branch 'feat/share-full-log' into dev",
        "Merge branch 'diag/perf' into dev",
        "Merge branch 'fix/la-repeat' into dev",
        "Merge branch 'fix/liked-poll' into dev",
        "fix: something",
    ]

    def test_merged_branches(self):
        self.assertEqual(cb.merged_branches(self.SUBJECTS),
                         ["fix/liked-poll", "feat/share-full-log", "diag/perf", "fix/la-repeat"])

    def test_dev_notes(self):
        notes = cb.dev_notes("Live Activity: звонок и повтор", cb.merged_branches(self.SUBJECTS))
        self.assertEqual(notes.splitlines(), [
            "Live Activity: звонок и повтор",
            "В dev сверх main — 4 ветки.",
            "fix: liked-poll, la-repeat",
            "feat: share-full-log",
            "diag: perf",
        ])

    def test_dev_notes_word_forms(self):
        self.assertIn("1 ветка.", cb.dev_notes("x", ["fix/a"]))
        self.assertIn("5 веток.", cb.dev_notes("x", [f"fix/{i}" for i in range(5)]))
        self.assertIn("24 ветки.", cb.dev_notes("x", [f"fix/{i}" for i in range(24)]))
        self.assertEqual(cb.dev_notes("x", []), "x")


if __name__ == "__main__":
    unittest.main(verbosity=1)
