# Vitrine

Theos tweak (Objective-C + Logos) for decrypted Spotify iOS. Never read `docs/tweaks.md` whole (use `grep -n '^## ' docs/tweaks.md` + ranges ≤400 lines).

## Two looks, never both

**Redesigned UI** (first row of Mod Settings) picks one look at launch:

- **Native**: Spotify's screens plus the mod's tweaks (hide switches, glass header buttons, Home gradient, AMOLED, accent…).
- **Redesigned**: the mod's own Liquid Glass UI (tab bar, player, lyrics, Home, Search, Library, playlist/album/artist pages), black, own accent. No native tweak runs.

Shared features work under both: ads, privacy, lyrics sources, gestures, blocked artists, flags, Vibrations, Speed and pitch, Live Activity (`Shared/`; `SGMigrateKey` in `Core/SGPrefs.h` migrates old `.redesign.` keys).

- Redesign targets iOS 26 (`SGRedesignAvailable()`, `Core/SGUIMode.h`). Below 26 it runs only after an "untested" warning (`SGKeyRedesignUntested`, `SGSetRedesignedUI` in `App/Pages.m`); a launch hang (#37) falls back to native with both switches off.
- Native floor: iOS 16.1. Spotify: made for 9.2.10, supports 9.1.90, likely works on 9.2.0/9.2.2/9.2.4/9.2.6 (`App/Onboarding/Onboarding.h`); keep 9.1.x fallbacks (`SGSpotifyUses92Architecture()` is YES from 9.2.0).
- The IPA build reads Spotify's flag table from the target IPA and refreshes when the version changes.

## Code (`tweak/Sources/`)

| Layer | What | Gate at the top of every `%ctor` |
|---|---|---|
| `Shared/` | behavior and data, either look | none |
| `Native/` | Spotify's screens tweaked | `if (!SGNativeUI()) return;` |
| `Redesigned/` | the redesign (`Kit/` + parts) | `if (!SGRedesignedUI()) return;` |
| `App/` | Mod Settings root/combined pages, About, tour | none |
| `Core/`, `Settings/`, `Headers/`, `Diagnostics/` | infrastructure | none |

- Imports one way: `Core <- Settings <- Shared <- Native | Redesigned <- App`. Native and Redesigned never import each other (`scripts/check-layers.sh`).
- Change one look without touching the other. Shared concepts keep separate copies (`SG…` native, `SGR…` redesign) and separate keys. Never merge copies into a shared file.
- Lower layer needing a higher one: registry in `Core` (`Core/SGFlagForce.h`) or declare low, define high.
- Each layer builds its own settings rows; `App/Pages.m` and `App/ModSettings.x` choose by `SGRedesignedUIStored()`.
- Keys: `spotifyglass.` (redesign-only: `spotifyglass.redesign.`). Switches read live via `Core/SGPrefs.m`; `%ctor`-gated features apply at next launch.

## Rules and checks

Run `./scripts/check.sh` (or `make check`) before every CI build — it enforces layers, `%ctor` gates, key prefixes, settings shapes, traps, `SGL` localizations, known mistakes, paired files, probe hygiene, and C/ObjC tests. Don't work around checks.
Exception comments (line before): `// posted on main: <who>`, `// timer: exact (<why>)`, `// alloc: <why>`, `// display link: 60 Hz (<why>)`, `// appearance: <why>`, `// logged: <why safe>`, `// repeats: <why>; ends <when>`; dated override: `// allowed <rule> until YYYY-MM-DD: <why>, <who>`. Clear fixed legacy cases via `scripts/check-mistakes.py --fixed`.

**Non-scripted rules (must verify manually):**
- An alert after a file or photo picker waits for the picker: use `SGShowNotice` or `SGPresentAfterMenu`.
- Late/failed network answers: ask through `SGAsk` (`Core/SGAsked.h`, with `SGAccount()` for account data) so stale answers drop and failures are never cached or shown as "nothing found".
- State saved on app exit/background must also save synchronously on `SGWillRestartNotification` before the observer returns.
- Never hide many cells with height `0` (forces the list to build them all at once): remove them from the data source.

- **Lossless** (`Shared/Lossless/`): on-demand guide in `.agents/rules/on-demand/lossless.md`.
- **Release Please** (`.github/workflows/release.yml`): `feat:`/`fix:`/`perf:` bump `version.txt` and `CHANGELOG.md`; `chore:`/`refactor:`/`docs:` don't. Never edit `version.txt` by hand.

## Performance and traps

- Early-return at the top of hooks/timers/callbacks when off or neutral; skip per-frame writes when rounded values haven't changed; don't write unchanged prefs; use `Core/SGViewTree.h` cached class helpers instead of `NSStringFromClass` in walks; put non-interactive work on `QOS_CLASS_UTILITY`; give repeating timers ≥10% tolerance/leeway.
- Anything pushed onto Spotify's nav stack must conform to `SPTPageController` (`Settings/SGPage.m`).
- `hidden` on views in `OverflowStackView` or Encore stacks crashes: use `alpha`.
- A `CADisplayLink` capped at 60 Hz drags 120 Hz player transitions down.
- Cross-thread notifications (`NSUserDefaultsDidChangeNotification`, `AVAudioSessionRouteChangeNotification`): `queue:nil` + `dispatch_async` to main, never `mainQueue` (deadlocks Spotify's CoreThread at launch).
- Outside Spotify's nav stacks (tab bar, now playing bar, player), set `overrideUserInterfaceStyle = UIUserInterfaceStyleDark` on every mod pane; present mod controllers via `SGPresentDark` (`Core/SGGlass.h`).
- `alloc`/`init` via cast `objc_msgSend`: both on `void *`, wrap result in `CFBridgingRelease`. A Logos `init…` hook returning another object must return it with `CFBridgingRetain`.
- `__weak` applies to the first pointer only: declare each `__weak` variable on its own line.
- iOS 26 scroll edge effect blurs a header inside its own scroll view: hide that list's `topEdgeEffect` (`Redesigned/Player/PlayerScroll.x`).
