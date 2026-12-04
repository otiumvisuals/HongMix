#!/bin/bash
# Builds and runs the crash-resume join test (when to join, parts kept unless the joined file checks out).
#   bash tests/crashjoin/run.sh [outdir]
set -e
cd "$(dirname "$0")/../.."
OUT="${1:-${TMPDIR:-/tmp}/hongmix-crashjoin-test}"
mkdir -p "$OUT"
swiftc -O -module-cache-path "$OUT/mcache" -o "$OUT/crashjoin_test" \
  Sources/App/Engine/CrashJoin.swift tests/crashjoin/main.swift
"$OUT/crashjoin_test"
