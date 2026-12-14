# Vitrine

Theos tweak (Objective-C + Logos) for the decrypted Spotify iOS app. `docs/tweaks.md` is the guide (155 KB): never
read it whole. Before changing code run `python3 .agents/skills/tweaks-doc/scripts/tweaks_doc.py --for <files you
will touch>`; any other part: `--show <name>`, all parts: `--list`.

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
- Native floor: iOS 16.1 (Spotify 9.1.78's own).
- Spotify versions: only in `App/Onboarding/Onboarding.h` (`SGSpotifySupportedVersions`,
  `SGSpotifyLikelyWorksVersions`); the install warning and About follow. Daily test build: 9.1.90.
- The IPA build reads Spotify's flag table from the IPA it builds, and again when the version changes.

## Code (`tweak/Sources/`)

| Layer | What | Gate at the top of every `%ctor` |
|---|---|---|
| `Shared/` | behavior and data, either look | none |
| `Native/` | Spotify's screens tweaked | `if (!SGNativeUI()) return;` |
| `Redesigned/` | the redesign (`Kit/` + parts) | `if (!SGRedesignedUI()) return;` |
| `App/` | Mod Settings root and combined pages, Mod page, tour | none |
| `Core/`, `Settings/`, `Headers/`, `Diagnostics/` | infrastructure | none |

- Imports one way: `Core <- Settings <- Shared <- Native | Redesigned <- App`. Native and Redesigned never import
  each other. `scripts/check-layers.sh` fails the build on a violation; don't work around it.
- Change one look without touching the other. When both need the same thing, each keeps its own copy (`SG…` native,
  `SGR…` redesign) with its own keys (tab bar, AMOLED, accent). Never merge copies into a shared file.
- A lower layer needing a higher one: a registry in `Core` (`Core/SGFlagForce.h`) or declare low, define high.
- Each layer builds its own settings rows; `App/Pages.m` and `App/ModSettings.x` choose by `SGRedesignedUIStored()`.
- Keys: `spotifyglass.` (redesign-only: `spotifyglass.redesign.`). Switches are read live via `Core/SGPrefs.m`;
  Redesigned UI and features whose `%ctor` installs hooks only when on apply at next launch.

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
- Release Please (`.github/workflows/release.yml`): `feat:` / `fix:` bump `version.txt` and fill `CHANGELOG.md`;
  `chore:`, `refactor:`, `docs:` don't. The merged release PR tags `vX.Y.Z` and compile-checks; nothing is
  attached. Never edit `version.txt` by hand.

## Traps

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
- iOS 26's scroll edge effect blurs a header inside its own scroll view: hide that list's `topEdgeEffect`
  (`Redesigned/Player/PlayerScroll.x`).
