#!/bin/bash
# Runs the randomized property tests (Tests/PixelFocusCoreTests/PropertyTests.swift) over many
# seeds, to explore far more inputs than the fixed-seed run in `swift test`.
#   Usage: scripts/soak.sh [seeds]   (default 50)
set -euo pipefail
cd "$(dirname "$0")/.."
N="${1:-50}"
swift build --build-tests >/dev/null
failed=0
for seed in $(seq 1 "$N"); do
  if ! out=$(PF_SEED=$seed swift test --skip-build --filter PropertyTests 2>&1) || ! grep -q "with 0 failures" <<<"$out"; then
    failed=$((failed + 1))
    echo "✗ seed $seed (rerun: PF_SEED=$seed swift test --filter PropertyTests)"
    grep "error:" <<<"$out" | head -3
  fi
done
echo "Soak: $((N - failed))/$N seeds passed"
[[ $failed -eq 0 ]]
