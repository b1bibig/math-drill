#!/bin/bash
# Runs the Foundation-only Recon logic tests on Linux/macOS without Xcode.
# Usage: Tests/ReconLogic/run.sh   (SWIFT_FRONTEND / SWIFT_SDK override the toolchain paths)
set -euo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
FRONTEND="${SWIFT_FRONTEND:-$HOME/toolchains/swift/usr/bin/swift-frontend}"
SDK="${SWIFT_SDK:-$HOME/toolchains/sysroot}"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

FILES="Models/ModelEnums.swift Recon/ReconHTML.swift Recon/ReconSanitizer.swift Recon/ReconSplit.swift
Recon/ReconJob.swift Recon/ReconPlanning.swift Recon/ReconPrompt.swift Storage/FileStore.swift"
for f in $FILES; do
  sed -E '/^import (CoreGraphics|UIKit|SwiftUI|SwiftData)$/d' "$REPO/MathDrill/$f" > "$OUT/$(basename "$f")"
done
cp "$REPO/Tests/ReconLogic/ReconLogicTests.swift" "$OUT/main.swift"

SDK_ARGS=()
[ -d "$SDK" ] && SDK_ARGS=(-sdk "$SDK")
"$FRONTEND" -interpret -swift-version 5 "${SDK_ARGS[@]}" -module-name ReconLogic "$OUT/main.swift" \
  $(for f in $FILES; do echo "$OUT/$(basename "$f")"; done) 2>&1 | grep -v "libc not found"
exit "${PIPESTATUS[0]}"
