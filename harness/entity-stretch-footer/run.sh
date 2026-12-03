#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build
/Library/Developer/CommandLineTools/usr/bin/clang \
    -isysroot /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk \
    -fobjc-arc -Wall -Wextra -Werror \
    -I ../../tweak/Sources \
    -framework Foundation -framework CoreGraphics \
    main.m ../../tweak/Sources/Redesigned/Kit/SGRSectionCollapseState.m \
    -o build/entity-stretch-footer-tests
./build/entity-stretch-footer-tests
