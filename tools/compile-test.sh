#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
jdk="${JAVA_HOME:-$(/usr/libexec/java_home)}"
xcrun clang -arch arm64 -mmacosx-version-min=14.0 -O2 -fobjc-arc -Wall -Wextra \
  -I"$jdk/include" -I"$jdk/include/darwin" -framework Foundation -framework Metal -framework MetalFX -framework QuartzCore \
  tests/MetalCheck.m -o build/metal-check
