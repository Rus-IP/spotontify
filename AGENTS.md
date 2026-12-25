# Vitrine

Theos tweak (Objective-C + Logos) for the decrypted Spotify iOS app. Read `docs/tweaks.md` before changing code.

## Two looks, never both

**Redesigned UI** (first row of Mod Settings) picks one look at launch:

- **Native**: Spotify's screens plus the mod's tweaks (hide switches, glass header buttons, Home gradient, AMOLED, accent…).
- **Redesigned**: the mod's own Liquid Glass UI (tab bar, player, lyrics, Home, Search, Library, playlist/album/artist
  pages), black, own accent. No native tweak runs.

Features that don't draw on Spotify's screens work under both: ads, privacy, lyrics sources, gestures, blocked
artists, flags, Vibrations, Speed and pitch, Live Activity. The last three moved to `Shared/`; `SGMigrateKey`
(`Core/SGPrefs.h`) carries their old `.redesign.` keys over at launch.

- Redesign targets iOS 26 (`SGRedesignAvailable()`, `Core/SGUIMode.h`). Below 26 it runs only after an "untested"
  warning (`SGKeyRedesignUntested`, `SGSetRedesignedUI` in `App/Pages.m`); a launch that hangs with it (#37) is
  followed by one in the native look with both switches off.
- Native floor: iOS 16.1 (Spotify 9.2.10 and 9.1.90).
- Spotify versions: made for 9.2.10, supports 9.1.90, likely works on 9.2.0 / 9.2.2 / 9.2.4 / 9.2.6 (`App/Onboarding/Onboarding.h`: `SGSpotifySupportedVersions`, `SGSpotifyLikelyWorksVersions`); keep 9.1.x fallbacks (`SGSpotifyUses92Architecture()` is YES from 9.2.0 on).
- The IPA build reads Spotify's flag table from the IPA it builds, and again when the version changes.

## Code (`tweak/Sources/`)

| Layer | What | Gate at the top of every `%ctor` |
|---|---|---|
| `Shared/` | behavior and data, either look | none |
| `Native/` | Spotify's screens tweaked | `if (!SGNativeUI()) return;` |
| `Redesigned/` | the redesign (`Kit/` + parts) | `if (!SGRedesignedUI()) return;` |
| `App/` | Mod Settings root and combined pages, About page, tour | none |
| `Core/`, `Settings/`, `Headers/`, `Diagnostics/` | infrastructure | none |

- Imports one way: `Core <- Settings <- Shared <- Native | Redesigned <- App`. Native and Redesigned never import
  each other. `scripts/check-layers.sh` fails the build on a violation; don't work around it.
- Change one look without touching the other. When both need the same thing, each keeps its own copy (`SG…` native,
  `SGR…` redesign) with its own keys (tab bar, AMOLED, accent). Never merge copies into a shared file.
- A lower layer needing a higher one: a registry in `Core` (`Core/SGFlagForce.h`) or declare low, define high.
- Each layer builds its own settings rows; `App/Pages.m` and `App/ModSettings.x` choose by `SGRedesignedUIStored()`.
- Keys: `spotifyglass.` (redesign-only: `spotifyglass.redesign.`). Switches are read live via `Core/SGPrefs.m`;
  Redesigned UI and features whose `%ctor` installs hooks only when on apply at next launch.

## Rules and what enforces them

`make check` runs the checks below on any machine, `make check-harnesses` the harnesses that run on a Mac with Theos.
`scripts/check-harnesses.sh <folder>...` runs or builds those that a change touched, simulator apps too. Every build
runs the source checks first, and every pull request runs both. An error names what to use instead. Don't work around a check.

| Rule | Enforced by |
|---|---|
| Imports run one way between the layers | `scripts/check-layers.sh` |
| A `%ctor` in `Native/` or `Redesigned/` opens with its gate; no other load-time code there | `scripts/check-layers.sh` |
| Settings keys use the mod's prefixes | `scripts/check-layers.sh` |
| A setting that holds a list or a dictionary has its shape in `App/About/ImportShape.m`, or is this install's own (`SGPrefsKeyIsInstallState`) | `scripts/check-settings.py` |
| No main-queue observer of a notification another thread may post | `scripts/check-traps.sh` |
| A repeating timer has a tolerance | `scripts/check-traps.sh` |
| `alloc`/`init` through a cast `objc_msgSend` ends in `CFBridgingRelease` | `scripts/check-traps.sh` |
| No display link is capped at 60 Hz | `scripts/check-traps.sh` |
| A screen of the mod goes through `SGPresentDark` before it is presented | `scripts/check-traps.sh`; `SGPresentAfterMenu` and `SGShowNotice` do it themselves |
| The log names no file of the user's and prints no `NSError`: `SGErrorCode(error)` (`Core/SGLog.h`), a count or an extension. Share diagnostics hands the log on | `scripts/check-traps.sh`; `SGLog` takes the address of a local file (`spotify:local:…`) out of a line itself, and a song's title, artist or album goes through `SGLogName`, `SGTrackLogName` or `SGLyricsLogName`, which leave out a local file's |
| Text the user sees or VoiceOver speaks goes through `SGL` and has a line in every language table | `scripts/check-languages.py` and `scripts/check-mistakes.py`, for text written in a call or a property they know; not for text that comes through a variable or a function |
| An ivar is not read through a pointer that was weak and may be nil | `scripts/check-mistakes.py`, where no test of the pointer comes before in the block |
| What is laid out or found by x asks for the layout direction, for Arabic and Hebrew | `scripts/check-mistakes.py`, for a file that never asks; each frame, and a control's VoiceOver name and state: nothing |
| A repeating timer or a display link says why no event will do and what ends it: `// repeats: <why>; ends <when>` on the line before | `scripts/check-mistakes.py`; not for a `dispatch_after` that starts itself again |
| What is kept of one account's listening is kept with `SGAccount()` and listed in `accounts` (`SGPrefsKeyIsInstallState`) | `scripts/check-mistakes.py`, for the keys listed there |
| A fix to `ContextMenu.x` or `ContextMenuNative26.x`, or to the native `Album.x` or `Artist.x`, is in both | `scripts/check-change.py` warns, for functions of the same name; other copies: nothing |
| A name that the iOS 26 SDK lacks (GitHub builds with it) is declared in the file that uses it, behind its `@available` | `scripts/check-sdk.sh`, on a Mac with the macOS 26 SDK in its Command Line Tools; not for the Live Activity's extension. Else only the build job of a pull request |
| A harness builds after a change to the sources it compiles | `scripts/check-harnesses.sh` |
| An alert after a file or photo picker waits for the picker: `SGShowNotice` or `SGPresentAfterMenu` | nothing |
| An answer that comes late is dropped when the song, page or account it was asked for is gone, and a failed request is not kept or shown as "nothing found" | `SGAsk` (`Core/SGAsked.h`) does both, for what its question names: ask through it, with `SGAccount()` in the question where the answer is the account's. Nothing for a request made without it |
| What saves only when Spotify ends or leaves the front saves at `SGWillRestartNotification` too (a restart from the settings sends neither), and has it on disk when its observer returns | `harness/restart/` for the files it builds |
| No pull request is merged while GitHub's newest finished check of one is red, unless its own has passed | `scripts/merge-gate.sh`, called by a script before it merges, and by a Claude Code hook (`.claude/hooks/merge-gate.py`) when an agent types the merge; the hook lets the third try of a merge through |
| Many cells are not hidden with a height of 0, since the list then builds them all at once: take them out of the data | nothing |

A deliberate exception to a rule of `check-traps.sh` says why in a comment on the line before:
`// posted on main: <who posts it>`, `// timer: exact (<why>)`, `// alloc: <why>`, `// display link: 60 Hz (<why>)`,
`// appearance: <why not dark>` or `// logged: <why it is safe>`. A timer that repeats says `// repeats:` as well, above that line.
The cases that were there before the rules of `scripts/check-mistakes.py` are in `scripts/known-mistakes.txt`, which only gets shorter: run the
script with `--fixed` after you correct one. A new exception is a maintainer's to agree to, and ends on a date: `// allowed <rule> until 2027-03-01: <why>, <who agreed>` at the end of the
line. The other rules have no exception. When a mistake happens a second time, add its rule here with a check that fails on it.

## Lossless (`Shared/Lossless/`, `SGLossless.h`; off unless `spotifyglass.lossless`)

A local FLAC/ALAC of the same recording plays in place of Spotify's sound.

- Anchor: cross-correlation of 4 s of Spotify's output with the file, never Spotify's position reports. Any seek,
  skip, pause or route change drops it (`SGSourceEvents.x`).
- Spotify still streams its copy; the switch lowers its quality only while the next song has a file.
- Sources (providers, downloads): design only, `docs/lossless-sources.md`.
- Don't take Sing's `SGPlayerSetStage` slot.
- After audio edits run `harness/lossless/handoff-build.sh`.

## Build and release

- With Theos: `make install` (signs, pushes to phone), `make quick` (tweak only), `make release` (IPA only), or
  `env -u MAKELEVEL gmake -C tweak clean package`. Device log: `make log` (`[spotifyglass]`).
- Before hooking, check Spotify's views in recorded trees (`make session` → `trees/clean/`). Prove every class and
  selector against a tree or the binary.
- Release Please (`.github/workflows/release.yml`): `feat:` / `fix:` / `perf:` bump `version.txt` and fill `CHANGELOG.md`;
  `chore:`, `refactor:`, `docs:` don't. The merged release PR tags `vX.Y.Z` and compile-checks; nothing is
  attached. Never edit `version.txt` by hand.

## Performance and traps

- Early-return at the top of hooks/timers/callbacks when the feature is off or neutral; skip per-frame writes when
  rounded values haven't changed; don't write unchanged prefs (avoids `NSUserDefaultsDidChangeNotification`); use
  `Core/SGViewTree.h` cached class helpers instead of `NSStringFromClass` in walks; put non-interactive work on
  `QOS_CLASS_UTILITY`; give repeating timers ≥10% tolerance/leeway (or `// timer: exact (<why>)`).
- Anything pushed onto Spotify's nav stack must conform to `SPTPageController` (`Settings/SGPage.m`).
- `hidden` on views in `OverflowStackView` or Encore stacks crashes: use alpha.
- A `CADisplayLink` capped at 60 Hz drags the player's 120 Hz transitions down.
- Notifications posted from other threads (`NSUserDefaultsDidChangeNotification`,
  `AVAudioSessionRouteChangeNotification`): `queue:nil` + `dispatch_async` to main, never `mainQueue` — at launch
  it deadlocks on Spotify's CoreThread and Spotify is killed.
- Outside Spotify's nav stacks (tab bar, now playing bar, player) glass takes the system appearance: set
  `overrideUserInterfaceStyle = UIUserInterfaceStyleDark` on every mod pane.
- Present mod controllers through `SGPresentDark` (`Core/SGGlass.h`): a sheet's glass follows its presentation.
- `alloc`/`init` through a cast `objc_msgSend`: both on `void *`, result into `CFBridgingRelease` (ARC
  over-releases when `init` returns another object).
- A Logos hook on `init…` that returns another object returns it with `CFBridgingRetain`, or launch crashes.
- `__weak` holds for the first pointer of a declaration only: in `__weak UIView *a = x, *b = y;` `b` is strong;
  declare each on a line of its own.
- iOS 26's scroll edge effect blurs a header inside its own scroll view: hide that list's `topEdgeEffect`
  (`Redesigned/Player/PlayerScroll.x`).
