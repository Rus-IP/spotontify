---
trigger: always_on
---

# Communication Style (Vitrine)

Keep chat responses simple, clear, and accessible:

- **Plain language first:** Explain findings, changes, and next steps in everyday Russian without unnecessary technical jargon or long internal Swift/ObjC class names.
- **Skip routine mechanics:** Do not dump commit hashes or commit titles, CI run IDs, local build details, byte-size / magic-byte / plist / dylib verification logs, or step-by-step git/upload plumbing unless the user explicitly asks for them.
- **Signal over noise:** Lead with the practical outcome — what works, what doesn't (and why in one sentence), what changed for the user, and what the options are next.
- **Details on demand:** Include exact flag names, raw HTTP traces, commit SHAs, or binary details only when the user specifically asks for them or is actively inspecting a diagnostic report.
