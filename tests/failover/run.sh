#!/bin/bash
# Builds and runs the standalone Output Helper failover rules test.
#   bash tests/failover/run.sh [outdir]
set -e
cd "$(dirname "$0")/../.."
OUT="${1:-${TMPDIR:-/tmp}/hongmix-failover-test}"
mkdir -p "$OUT"
swiftc -O -module-cache-path "$OUT/mcache" -o "$OUT/failover_test" \
  Sources/App/Engine/FailoverRules.swift tests/failover/main.swift
"$OUT/failover_test"
