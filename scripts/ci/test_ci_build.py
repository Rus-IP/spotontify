#!/usr/bin/env python3
"""Pure-logic and Codemagic-fallback unit tests for ci_build.py: python3 scripts/ci/test_ci_build.py"""
from __future__ import annotations

import json
import os
import re
import signal
import sys
import tempfile
import types
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ci_build as cb  # noqa: E402

WORKFLOW = os.environ.get(
    "VITRINE_WORKFLOW_PATH",
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", ".github", "workflows", "build-ipa.yml"),
)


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
        with open(WORKFLOW, encoding="utf-8") as f:
            text = f.read()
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
        self.assertEqual(
            cb.classify("Set up job", "The job was not acquired by Runner of type hosted", "failure"),
            "capacity",
        )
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

    def test_parse_ts_python39_safe(self):
        self.assertEqual(cb.parse_ts("2026-12-23T08:00:00.5z").microsecond, 500000)
        self.assertEqual(cb.parse_ts("2026-12-23T08:00:00.123456789Z").microsecond, 123456)
        self.assertIsNone(cb.parse_ts(None))

    def test_matches_published_line_requires_exact_app_and_sha(self):
        self.assertTrue(
            cb.matches_published_line(
                "PUBLISHED app=vitrine track=dev version='beta.20 · #1 · 4ca3fdd'", "vitrine", "4ca3fdd"
            )
        )
        self.assertFalse(
            cb.matches_published_line("PUBLISHED app=swiftgram track=dev sha=4ca3fdd", "vitrine", "4ca3fdd")
        )
        self.assertFalse(
            cb.matches_published_line("PUBLISHED app=vitrine2 track=dev sha=4ca3fdd", "vitrine", "4ca3fdd")
        )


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


def _fake_cm_module(build_status="finished"):
    mod = types.SimpleNamespace()

    class CodemagicBuildError(RuntimeError):
        def __init__(self, msg, status="failed"):
            super().__init__(msg)
            self.status = status

    class CodemagicSignalError(RuntimeError):
        pass

    mod.CodemagicBuildError = CodemagicBuildError
    mod.CodemagicSignalError = CodemagicSignalError
    mod.get_api_token = mock.Mock(return_value="fake-cm-token")
    mod.trigger_build = mock.Mock(return_value="cm-vitrine-7")
    mod.cancel_build = mock.Mock(return_value=True)
    if build_status == "finished":
        mod.poll_build = mock.Mock(
            return_value={
                "status": "finished",
                "commit": {"hash": "777666555444333"},
                "artefacts": [{"name": "vitrine-1.0.0-beta.20.ipa", "url": "/artifacts/sec/vitrine.ipa"}],
            }
        )
    else:
        mod.poll_build = mock.Mock(side_effect=CodemagicBuildError("failed", status=build_status))
    mod.create_artifact_public_url = mock.Mock(
        return_value=("vitrine-1.0.0-beta.20.ipa", "https://api.codemagic.io/signed-vitrine")
    )
    mod.publish_to_feather = mock.Mock(return_value="PUBLISHED app=vitrine track=dev version='beta.20 · 7776665'")
    return mod


class CodemagicIntegrationTests(unittest.TestCase):
    def setUp(self):
        self._orig_cwd = os.getcwd()
        self.tmp = tempfile.TemporaryDirectory()
        self.sdir = self.tmp.name

    def tearDown(self):
        os.chdir(self._orig_cwd)
        self.tmp.cleanup()
        cb.ACTIVE.update(backend=None, repo=None, run=None, cm=None, cm_token=None)

    def test_vitrine_version_tag_normalization(self):
        self.assertEqual(cb.vitrine_version_tag("1.0.0-beta.20\n"), "beta20")
        self.assertEqual(cb.vitrine_version_tag("1.1.0"), "1.1.0")
        self.assertEqual(cb.vitrine_version_tag(""), "")

    def test_gh_and_git_bot_required_unless_override(self):
        with mock.patch("shutil.which", return_value=None), mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("ALLOW_PERSONAL_GH", None)
            with self.assertRaises(RuntimeError):
                cb.resolve_gh_bin()
            with self.assertRaises(RuntimeError):
                cb.resolve_git_net_bin()
        with mock.patch("shutil.which", return_value=None), mock.patch.dict(
            os.environ, {"ALLOW_PERSONAL_GH": "1"}, clear=False
        ):
            self.assertEqual(cb.resolve_gh_bin(), "gh")
            self.assertEqual(cb.resolve_git_net_bin(), "git")

    def test_resolve_codemagic_app_id_from_env_and_local_ci_json(self):
        self.assertEqual(cb.resolve_codemagic_app_id(env={"CODEMAGIC_APP_ID": "env-v-id"}), "env-v-id")
        with tempfile.TemporaryDirectory() as tmp:
            rules = os.path.join(tmp, ".agents", "rules")
            os.makedirs(rules)
            with open(os.path.join(rules, "ci.json"), "w", encoding="utf-8") as f:
                json.dump({"codemagic_app_id": "file-v-id"}, f)
            with mock.patch.object(cb, "_git_main_repo_dir", return_value=tmp):
                self.assertEqual(cb.resolve_codemagic_app_id(env={}), "file-v-id")

    def test_auto_falls_back_to_codemagic_on_both_gh_queue_timeouts(self):
        fake_cm = _fake_cm_module("finished")
        env = {"CI_BACKEND": "auto", "PUBLISH": "true", "QUEUE_LIMIT": "1", "CODEMAGIC_APP_ID": "vitrine-app-id"}
        with mock.patch.dict(os.environ, env, clear=False), \
             mock.patch.object(cb, "sh", side_effect=[self.tmp.name, "wfsha1234567890"]), \
             mock.patch.object(cb, "resolve_gh_bin", return_value="gh-bot"), \
             mock.patch.object(cb, "preflight", return_value="1234567890abcdef"), \
             mock.patch.object(cb, "read_version_tag", return_value="beta20"), \
             mock.patch.object(cb, "state_dir", return_value=self.sdir), \
             mock.patch.object(cb, "history", return_value=[]), \
             mock.patch.object(cb, "dispatch", side_effect=["3001", "3002"]), \
             mock.patch.object(cb, "wait_for_runner", return_value=False), \
             mock.patch.object(cb, "branch_has_file", return_value=True), \
             mock.patch.object(cb, "load_codemagic", return_value=fake_cm), \
             mock.patch.object(cb, "say"):
            rc = cb.main(["feat/x", "short title", "what changed"])
        self.assertEqual(rc, 0)
        fake_cm.trigger_build.assert_called_once_with(
            "vitrine-app-id", cb.CODEMAGIC_WORKFLOW_ID, "feat/x", None, token="fake-cm-token"
        )
        # Prefers build["commit"]["hash"][:7] over pre-trigger sha[:7].
        self.assertEqual(fake_cm.publish_to_feather.call_args[1]["short_sha"], "7776665")
        self.assertEqual(cb.load_json(os.path.join(self.sdir, "failures.json"), []), [])

    def test_auto_falls_back_to_codemagic_on_queue_plus_nobottle(self):
        fake_cm = _fake_cm_module("finished")
        env = {"CI_BACKEND": "auto", "PUBLISH": "false", "CODEMAGIC_APP_ID": "vitrine-app-id"}
        with mock.patch.dict(os.environ, env, clear=False), \
             mock.patch.object(cb, "sh", side_effect=[self.tmp.name, "wfsha1234567890"]), \
             mock.patch.object(cb, "preflight", return_value="1234567890abcdef"), \
             mock.patch.object(cb, "read_version_tag", return_value="beta20"), \
             mock.patch.object(cb, "state_dir", return_value=self.sdir), \
             mock.patch.object(cb, "history", return_value=[]), \
             mock.patch.object(cb, "dispatch", side_effect=["4001", "4002"]), \
             mock.patch.object(cb, "wait_for_runner", side_effect=[False, True]), \
             mock.patch.object(cb, "watch", return_value=("nobottle", "no bottle")), \
             mock.patch.object(cb, "branch_has_file", return_value=True), \
             mock.patch.object(cb, "load_codemagic", return_value=fake_cm), \
             mock.patch.object(cb, "say"):
            rc = cb.main(["feat/x", "short", "notes"])
        self.assertEqual(rc, 0)
        fake_cm.trigger_build.assert_called_once()
        fake_cm.publish_to_feather.assert_not_called()
        self.assertEqual(cb.load_json(os.path.join(self.sdir, "failures.json"), []), [])

    def test_codemagic_direct_checks_codemagic_yaml_presence(self):
        fake_cm = _fake_cm_module("finished")
        env = {"CI_BACKEND": "codemagic", "PUBLISH": "false", "CODEMAGIC_APP_ID": "vitrine-app-id"}
        with mock.patch.dict(os.environ, env, clear=False), \
             mock.patch.object(cb, "sh", side_effect=[self.tmp.name, "wfsha1234567890"]), \
             mock.patch.object(cb, "preflight", return_value="1234567890abcdef"), \
             mock.patch.object(cb, "read_version_tag", return_value="beta20"), \
             mock.patch.object(cb, "state_dir", return_value=self.sdir), \
             mock.patch.object(cb, "branch_has_file", return_value=False), \
             mock.patch.object(cb, "load_codemagic", return_value=fake_cm), \
             mock.patch.object(cb, "say"):
            rc = cb.main(["old-branch", "short", "notes"])
        self.assertEqual(rc, 2)
        fake_cm.trigger_build.assert_not_called()

    def test_codemagic_failure_writes_cache_and_blocks_blind_rerun(self):
        fake_cm = _fake_cm_module("failed")
        env = {"CI_BACKEND": "codemagic", "PUBLISH": "false", "CODEMAGIC_APP_ID": "vitrine-app-id"}
        with mock.patch.dict(os.environ, env, clear=False), \
             mock.patch.object(cb, "sh", side_effect=[self.tmp.name, "wfsha1", self.tmp.name, "wfsha1"]), \
             mock.patch.object(cb, "preflight", return_value="deadbeef1234"), \
             mock.patch.object(cb, "read_version_tag", return_value="beta20"), \
             mock.patch.object(cb, "state_dir", return_value=self.sdir), \
             mock.patch.object(cb, "branch_has_file", return_value=True), \
             mock.patch.object(cb, "load_codemagic", return_value=fake_cm), \
             mock.patch.object(cb, "say"):
            rc1 = cb.main(["feat/x", "short", "notes"])
            rc2 = cb.main(["feat/x", "short", "notes"])
        self.assertEqual(rc1, 1)
        self.assertEqual(rc2, 3)

    def test_dry_run_auto_and_codemagic(self):
        fake_cm = _fake_cm_module("finished")
        for mode in ("auto", "codemagic"):
            with mock.patch.dict(
                os.environ, {"CI_BACKEND": mode, "DRY_RUN": "1", "CODEMAGIC_APP_ID": "vitrine-app-id"}, clear=False
            ), \
                 mock.patch.object(cb, "sh", side_effect=[self.tmp.name, "wfsha1"]), \
                 mock.patch.object(cb, "preflight", return_value="1234567890"), \
                 mock.patch.object(cb, "read_version_tag", return_value="beta20"), \
                 mock.patch.object(cb, "state_dir", return_value=self.sdir), \
                 mock.patch.object(cb, "history", return_value=[]), \
                 mock.patch.object(cb, "branch_has_file", return_value=True), \
                 mock.patch.object(cb, "load_codemagic", return_value=fake_cm), \
                 mock.patch.object(cb, "say"):
                self.assertEqual(cb.main(["feat/x", "short", "notes"]), 0)

    def test_signal_uses_cached_cm_without_importing(self):
        fake_cm = _fake_cm_module("finished")
        cb.ACTIVE.update(backend="codemagic", repo=None, run="cm-vitrine-99", cm=fake_cm, cm_token="tok")
        with mock.patch.object(cb, "load_codemagic", side_effect=AssertionError("must not load in signal")), \
             mock.patch.object(cb, "say"):
            with self.assertRaises(SystemExit) as ctx:
                cb.on_signal(signal.SIGTERM, None)
        self.assertEqual(ctx.exception.code, 143)
        fake_cm.cancel_build.assert_called_once_with("cm-vitrine-99", token="tok")


if __name__ == "__main__":
    unittest.main(verbosity=1)
