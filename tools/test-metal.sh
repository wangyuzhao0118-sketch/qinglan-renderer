#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
sh tools/compile-test.sh
./build/metal-check
