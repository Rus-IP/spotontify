#!/usr/bin/env bash
# Build tools for build-ipa.yml, on an ARM or an Intel macOS runner, in about a minute.
#
# Homebrew publishes no Intel macOS bottles for new formula versions (since September 2026): on the macos-15-intel
# image of 2026-12-07, `brew install ccache ldid dpkg` compiled llvm, rust and python from source for hours. So:
# - ccache and ldid come as pinned release binaries (checked by SHA-256), never from brew;
# - dpkg is not installed: Theos packs .deb files with its own dm.pl (needs `lzma`, from xz), and cyan unpacks
#   them with tar;
# - brew installs only what is left (make, and xz if the image lacks it), and only from bottles. If any formula
#   would be compiled, the step fails at once, naming it, instead of compiling. Exit code 3 means exactly that:
#   scripts/ci/build.sh then tries the other runner.
set -euo pipefail
export HOMEBREW_NO_ENV_HINTS=1

CCACHE_VER=4.14.4
CCACHE_SHA=de1429cbcd37d761c5b01153aa99f6f7df7b9a6796d0bd6661bea72782954c72 # ccache-$CCACHE_VER-darwin.tar.gz (universal)
LDID_VER=v2.1.5-procursus8
LDID_SHA_ARM64=99b8c3052c188184e259b9c512f8ceb7c40ca89e44c99bb96b38c4bd635ff4df
LDID_SHA_X86_64=d15baf446b7908b202210f3d852e8ba794c6fba4d7f83fe55f9db89b2a2ff9f6

TMP="${RUNNER_TEMP:-$(mktemp -d)}"
BIN="$HOME/.local/bin"
mkdir -p "$BIN"

fetch() { # url sha out
  curl -fsSL --retry 3 -o "$3" "$1"
  echo "$2  $3" | shasum -a 256 -c - >/dev/null || { echo "::error::checksum mismatch: $1"; exit 1; }
}

fetch "https://github.com/ccache/ccache/releases/download/v$CCACHE_VER/ccache-$CCACHE_VER-darwin.tar.gz" \
  "$CCACHE_SHA" "$TMP/ccache.tgz"
tar xzf "$TMP/ccache.tgz" -C "$TMP"
install -m 755 "$TMP/ccache-$CCACHE_VER-darwin/ccache" "$BIN/ccache"

if [ "$(uname -m)" = arm64 ]; then arch=arm64 sha=$LDID_SHA_ARM64; else arch=x86_64 sha=$LDID_SHA_X86_64; fi
fetch "https://github.com/ProcursusTeam/ldid/releases/download/$LDID_VER/ldid_macosx_$arch" "$sha" "$BIN/ldid"
chmod 755 "$BIN/ldid"

[ -n "${GITHUB_PATH:-}" ] && echo "$BIN" >> "$GITHUB_PATH"
export PATH="$BIN:$PATH"

want=(make)
command -v lzma >/dev/null 2>&1 || want+=(xz)

# Everything brew would pour for $want: the formulae and their runtime dependencies that are missing or outdated.
# Each must have a bottle for this machine's tag (or an `all` bottle).
tag="$(brew ruby -e 'print Utils::Bottles.tag')"
names=("${want[@]}")
while IFS= read -r d; do [ -n "$d" ] && names+=("$d"); done < <(brew deps --union "${want[@]}" 2>/dev/null)
no_bottle="$(brew info --json=v2 "${names[@]}" | python3 -c '
import json, sys
tag = sys.argv[1]
for f in json.load(sys.stdin)["formulae"]:
    current = f["installed"] and not f["outdated"]
    files = f.get("bottle", {}).get("stable", {}).get("files", {})
    if not current and tag not in files and "all" not in files:
        print(f["name"], f["versions"]["stable"])
' "$tag")"
if [ -n "$no_bottle" ]; then
  echo "::error::Homebrew has no $tag bottle for: $(echo "$no_bottle" | tr '\n' ',' | sed 's/,$//'). Not compiling them: build on the other runner (scripts/ci/build.sh does)."
  exit 3
fi
brew install "${want[@]}"

python3 -m pip install --break-system-packages git+https://github.com/asdfzxcvbn/pyzule-rw.git

for t in gmake ldid ccache lzma cyan; do command -v "$t" >/dev/null || { echo "::error::$t missing after install"; exit 1; }; done
echo "tools: $(uname -m), brew bottle tag $tag, $(ccache --version | head -1), ldid $LDID_VER"
