#!/usr/bin/env bash
# Builds the place and runs the Lune unit tests in tests/.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
# Unique place file per run so concurrent test runs do not race.
PLACE=$(mktemp -p build test.XXXXXX.rbxl)
trap 'rm -f "$PLACE"' EXIT
rojo build default.project.json --output "$PLACE" > /dev/null
WALKER_TEST_PLACE="$PLACE" lune run tools/test/run.luau "$@"
