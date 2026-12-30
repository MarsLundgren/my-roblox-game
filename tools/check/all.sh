#!/usr/bin/env bash
# Runs every automated check: rojo build, luau-lsp type check, Lune unit tests,
# and (when present) the audio verifier. Exits non-zero if any step fails.
set -uo pipefail
cd "$(dirname "$0")/../.."
status=0
step() {
	echo
	echo "==> $1"
	shift
	if "$@"; then
		echo "    ok"
	else
		echo "    FAILED"
		status=1
	fi
}
mkdir -p build
step "rojo build" rojo build default.project.json --output build/walker.rbxl
step "luau-lsp analyze" tools/check/analyze.sh
step "unit tests" tools/test/run.sh
if [ -f tools/audio/verify.py ] && python3 -c "import numpy" 2>/dev/null; then
	step "audio verify" python3 tools/audio/verify.py
fi
exit $status
