#!/bin/sh
# Runs the test suite with whichever toolchain is available. Swift Testing ships with both
# Xcode and the Command Line Tools, but the latter needs its framework path spelled out.
set -e
cd "$(dirname "$0")/.."
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
case "$(xcode-select -p)" in
*CommandLineTools*) exec swift test -Xswiftc -F -Xswiftc "$F" -Xlinker -F -Xlinker "$F" -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L" "$@" ;;
*) exec swift test "$@" ;;
esac
