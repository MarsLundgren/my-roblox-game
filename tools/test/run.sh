#!/usr/bin/env bash
# Builds the place and runs the Lune unit tests in tests/.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
rojo build default.project.json --output build/test.rbxl > /dev/null
lune run tools/test/run.luau "$@"
