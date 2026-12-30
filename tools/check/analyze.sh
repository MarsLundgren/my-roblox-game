#!/usr/bin/env bash
# Static type check of every Luau file with luau-lsp and the Roblox API definitions.
# Requirements: rojo (7.x) and luau-lsp (1.71+) on PATH. Definitions are downloaded
# once from the luau-lsp repository into build/ (git-ignored).
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
DEFS=build/globalTypes.d.luau
if [ ! -s "$DEFS" ]; then
	curl -fsSL -o "$DEFS" "https://raw.githubusercontent.com/JohnnyMorganz/luau-lsp/main/scripts/globalTypes.d.luau"
fi
# Unique sourcemap per run so concurrent checks do not race.
SOURCEMAP=$(mktemp -p build sourcemap.XXXXXX.json)
trap 'rm -f "$SOURCEMAP"' EXIT
rojo sourcemap default.project.json --output "$SOURCEMAP" > /dev/null
luau-lsp analyze \
	--platform=roblox \
	--sourcemap="$SOURCEMAP" \
	--definitions=@roblox="$DEFS" \
	--base-luaurc=tools/check/base.luaurc \
	"$@" src
