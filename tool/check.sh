#!/usr/bin/env bash
# Guardrail script: runs the checks that must stay green after any change.
# Usage: tool/check.sh   (exits non-zero if anything fails)
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

fail=0

echo "=== engine: analyze (errors only; warnings/infos tolerated) ==="
errs=$(cd packages/voxel_engine_cubic && dart analyze --no-fatal-infos 2>/dev/null | grep -cE " error •")
if [ "$errs" != "0" ]; then echo "engine analyze: $errs errors"; (cd packages/voxel_engine_cubic && dart analyze --no-fatal-infos 2>/dev/null | grep -E " error •"); fail=1; fi

echo "=== engine: tests ==="
(cd packages/voxel_engine_cubic && dart test 2>&1 | tail -1) || fail=1

echo "=== app: analyze (errors only; warnings/infos tolerated) ==="
errs=$(flutter analyze 2>/dev/null | grep -cE " error •")
if [ "$errs" != "0" ]; then echo "app analyze: $errs errors"; flutter analyze 2>/dev/null | grep -E " error •"; fail=1; fi

echo "=== app: tests ==="
flutter test 2>&1 | tail -1 || fail=1

if [ "$fail" = "0" ]; then echo "ALL GREEN"; else echo "FAILURES ABOVE"; fi
exit $fail