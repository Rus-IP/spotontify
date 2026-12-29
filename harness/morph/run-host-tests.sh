#!/bin/sh
set -eu

DIR=$(cd "$(dirname "$0")" && pwd)
SRC=$(cd "$DIR/../../tweak/Sources" && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/morph-host-tests.XXXXXX")
trap 'rm -rf "$OUT"' EXIT

if [ -z "${SDKROOT:-}" ]; then
    if SDK_PATH=$(xcrun --show-sdk-path 2>/dev/null) && [ -d "$SDK_PATH" ]; then
        export SDKROOT="$SDK_PATH"
    elif [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk" ]; then
        export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk"
    fi
fi

echo "Compiling and running test_spec.m..."
clang -fobjc-arc -Wall -Werror \
    -I"$SRC" \
    "$DIR/test_spec.m" \
    "$SRC/Redesigned/Player/Morph/SGRMorphSpec.m" \
    -framework Foundation \
    -framework CoreGraphics \
    -lm \
    -o "$OUT/test_spec"
"$OUT/test_spec"

echo "Compiling and running test_animator.m..."
clang -fobjc-arc -Wall -Werror \
    -I"$DIR/mock_uikit" \
    -I"$SRC" \
    "$DIR/test_animator.m" \
    "$SRC/Redesigned/Player/Morph/SGRMorphSpec.m" \
    "$SRC/Redesigned/Player/Morph/SGRMorphStage.m" \
    "$SRC/Redesigned/Player/Morph/SGRMorphAnimator.m" \
    -framework Foundation \
    -framework CoreGraphics \
    -lm \
    -o "$OUT/test_animator"
"$OUT/test_animator"
