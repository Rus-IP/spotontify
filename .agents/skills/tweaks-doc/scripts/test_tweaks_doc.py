#!/usr/bin/env python3
"""Tests for tweaks_doc.py: python3 .agents/skills/tweaks-doc/scripts/test_tweaks_doc.py"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import tweaks_doc as td  # noqa: E402

SAMPLE = """# Working on the mod

## Layout

    tweak/Sources/Core/   the base

## Layers

Intro about layers.

    Shared/   either look

Shared:

    LiveActivity/ the Live Activity (LiveActivity.x), with
                  a second line naming Player.x
    Player/       the player core (Player.x)

Native:

    Album/, Artist/ their pages
    Player/       Spotify's player

App:

    ModSettings.x  the root page

Every key starts with `spotifyglass.`.

## Lossless

Lossless text.

## Diagnostics

Diagnostics text.

### DJ state subscription caps (PR #227 review)

DJ text.

## Mod Settings

Pages (LiveActivitySettings.m).

### App language

Languages.
"""


class Parse(unittest.TestCase):
    def setUp(self):
        self.parts = td.parse(SAMPLE)
        self.names = [p.name for p in self.parts]

    def test_parts_in_order(self):
        self.assertEqual(self.names, [
            "Layout", "Layers", "Shared/LiveActivity", "Shared/Player", "Native/Album, Native/Artist",
            "Native/Player", "App/ModSettings.x", "Layers (end)", "Lossless", "Diagnostics",
            "DJ state subscription caps (PR #227 review)", "Mod Settings", "App language"])

    def test_layers_intro_stops_at_the_first_group(self):
        layers = self.parts[1]
        self.assertIn("Intro about layers.", layers.text)
        self.assertNotIn("Shared:", layers.text)

    def test_paragraph_keeps_its_continuation_lines(self):
        la = self.parts[2]
        self.assertIn("a second line naming Player.x", la.text)
        self.assertNotIn("player core", la.text)

    def test_find(self):
        self.assertEqual(td.find(self.parts, "LiveActivity")[0].name, "Shared/LiveActivity")
        self.assertEqual(td.find(self.parts, "native/artist")[0].name, "Native/Album, Native/Artist")
        self.assertEqual(td.find(self.parts, "DJ state subscription caps")[0].name,
                         "DJ state subscription caps (PR #227 review)")
        part, hint = td.find(self.parts, "Player")  # in two layers: not guessed
        self.assertIsNone(part)
        self.assertIn("Shared/Player", hint)


class Select(unittest.TestCase):
    def setUp(self):
        self.parts = td.parse(SAMPLE)

    def test_folder_paragraph_and_base(self):
        names, missing = td.select(self.parts, ["tweak/Sources/Shared/LiveActivity/Widget.m"])
        self.assertEqual(names, ["Layout", "Layers", "Shared/LiveActivity"])
        self.assertEqual(missing, [])

    def test_layer_decides_between_same_named_folders(self):
        names, _ = td.select(self.parts, ["/abs/wt/tweak/Sources/Native/Player/Other.x"])
        self.assertIn("Native/Player", names)
        self.assertNotIn("Shared/Player", names)

    def test_file_mentions_pull_in_other_parts(self):
        names, _ = td.select(self.parts, ["tweak/Sources/Shared/Player/Player.x"])
        self.assertIn("Shared/LiveActivity", names)  # it names Player.x

    def test_rules(self):
        names, _ = td.select(self.parts, ["tweak/Sources/Shared/LiveActivity/LiveActivitySettings.m"])
        self.assertIn("Mod Settings", names)
        names, _ = td.select(self.parts, ["tweak/Sources/Core/Languages/ru.m"])
        self.assertIn("App language", names)
        names, _ = td.select(self.parts, ["tweak/Sources/Diagnostics/SGBugMark.m"])
        self.assertIn("Diagnostics", names)
        names, _ = td.select(self.parts, ["tweak/Sources/Shared/Lossless/SGLossless.h"])
        self.assertIn("Lossless", names)
        names, _ = td.select(self.parts, ["tweak/Sources/App/ModSettings.x"])
        self.assertIn("App/ModSettings.x", names)

    def test_folder_without_paragraph(self):
        _, missing = td.select(self.parts, ["tweak/Sources/Shared/Toasts/Toast.m"])
        self.assertEqual(missing, ["Shared/Toasts"])

    def test_paths_outside_sources(self):
        self.assertEqual(td.select(self.parts, ["scripts/ci/build.sh"]), (["Layout", "Layers"], []))

    def test_render_budget_names_the_rest(self):
        names = [p.name for p in self.parts]
        out = td.render(self.parts, names, max_chars=200)
        self.assertLessEqual(len(out.split("Not shown")[0]), 200)
        self.assertIn('--show "Mod Settings"', out)


class RealGuide(unittest.TestCase):
    """The guide in this checkout parses the way the hook expects."""

    def setUp(self):
        self.text = td.read_doc(td.ROOT)
        self.parts = td.parse(self.text)

    def test_paragraph_count(self):
        self.assertGreaterEqual(len([p for p in self.parts if "/" in p.name]), td.MIN_PARAGRAPHS)

    def test_live_activity(self):
        names, _ = td.select(self.parts, ["tweak/Sources/Shared/LiveActivity/LiveActivity.x"])
        self.assertIn("Shared/LiveActivity", names)
        out = td.render(self.parts, names)
        self.assertIn("Shared/LiveActivity", out)

    def test_audit_is_clean(self):
        self.assertEqual(td.audit(td.ROOT, self.text), [])

    def test_every_part_fits_one_hook_insert(self):
        # The hook inserts at most 9,000 characters at a time.
        too_big = [p.name for p in self.parts if "/" in p.name and len(p.text) > 9000]
        self.assertEqual(too_big, [])


if __name__ == "__main__":
    unittest.main(verbosity=1)
