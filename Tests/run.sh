#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun clang -Wall -Werror -fobjc-arc -DSL_TEST_AUDIO_CLOCK -ISources Sources/{Audio,Video,Config}.m Tests/MediaTests.m \
    -framework Foundation -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework AudioToolbox -framework Accelerate \
    -o .build/media-tests
.build/media-tests
