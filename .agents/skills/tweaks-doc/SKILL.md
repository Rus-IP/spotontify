---
name: tweaks-doc
description: >
  Read docs/tweaks.md (the 155 KB guide to the mod's code) by parts instead of whole: the parts the files you
  are about to change need, or any one part by name. Use before changing anything under tweak/Sources/, when a
  task needs how a feature folder works, or when a hook refused a whole read of docs/tweaks.md.
---

# Reading docs/tweaks.md by parts

The guide is too big to read whole (about 40 thousand tokens), and most of it is about other features. Its parts
are its sections, the Layers intro, and one paragraph per feature folder (`Shared/LiveActivity`,
`Redesigned/Player`, `App/ModSettings.x`).

    python3 .agents/skills/tweaks-doc/scripts/tweaks_doc.py --for <files you will touch>
    python3 .agents/skills/tweaks-doc/scripts/tweaks_doc.py --show "<part>" ["<part>" ...]
    python3 .agents/skills/tweaks-doc/scripts/tweaks_doc.py --list

- `--for` gives Layout, the Layers intro, each touched folder's paragraph, every part that names a touched file,
  and Mod Settings, App language or Lossless when the files call for them. A folder with no paragraph gets the
  top of its header and its file list. Over half the guide: it says to read the guide whole.
- `--show` takes a part's name (`"Mod Settings"`, `Shared/Player`, or a folder name found in one layer only).
- In Claude Code a hook already adds the `--for` parts beside the first file you read in a folder, once each;
  read what it adds before you change the file.

Upkeep, after changing the guide or merging upstream:

    python3 .agents/skills/tweaks-doc/scripts/tweaks_doc.py --audit           # every folder has a paragraph or is listed
    python3 .agents/skills/tweaks-doc/scripts/tweaks_doc.py --audit-history   # replay past commits against --for
    python3 .agents/skills/tweaks-doc/scripts/test_tweaks_doc.py

A new feature folder gets its paragraph under its layer in docs/tweaks.md (four spaces, `Name/`, the text);
`--audit` fails until it has one or is added to `NO_PARAGRAPH` in the script.
