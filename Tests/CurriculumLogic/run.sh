#!/bin/bash
# Runs the Foundation-only curriculum / coach-chat logic tests on Linux/macOS without Xcode.
# Usage: Tests/CurriculumLogic/run.sh [--typecheck]   (SWIFT_FRONTEND / SWIFT_SDK override the toolchain paths)
# SwiftData attributes/imports are stripped and `#Predicate` is swapped for a stub (see Stubs.swift).
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
FRONTEND="${SWIFT_FRONTEND:-$HOME/toolchains/swift/usr/bin/swift-frontend}"
SDK="${SWIFT_SDK:-$HOME/toolchains/sysroot}"
PLUGINS="$(dirname "$FRONTEND")/../lib/swift/host/plugins"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

FILES="Models/AnswerKey.swift Models/AttemptRecord.swift Models/CurriculumTypes.swift Models/ExamPlan.swift
Models/HintCache.swift Models/ModelEnums.swift Models/PageEnums.swift Models/PageGrading.swift Models/PageHint.swift
Models/PageWork.swift Models/ProblemItem.swift Models/ReviewItem.swift Models/StudyBook.swift Models/TokenUsageLog.swift
Models/VariantAttempt.swift Shared/LenientDecoding.swift API/LenientJSON.swift Storage/FileStore.swift
Storage/AppPreferences.swift Grading/PageGradingModels.swift API/OpenAIClient.swift API/UsageRecorder.swift
Curriculum/CurriculumTelemetry.swift Curriculum/LocalQueueBuilder.swift Curriculum/CurriculumPlanValidator.swift
Curriculum/CurriculumService.swift Curriculum/CurriculumChatLogic.swift Curriculum/CurriculumChatStore.swift
Curriculum/CurriculumChatService.swift Variant/VariantService.swift Variant/VariantGrader.swift
Exam/ExamAnalysisService.swift Tutor/AnswerMatcher.swift"
for f in $FILES; do
  sed -E -e '/^import (SwiftData|CoreGraphics|UIKit|PencilKit|SwiftUI)$/d' -e 's/^@Model$//' \
      -e 's/@Attribute\([^)]*\) //' -e 's/@Relationship\([^)]*\)//' -e 's/#Predicate</Predicate</g' \
      "$REPO/MathDrill/$f" > "$OUT/$(basename "$f")"
done
sed -i -e '1i import FoundationNetworking' -e '/waitsForConnectivity/d' "$OUT/OpenAIClient.swift"
cp "$REPO/Tests/CurriculumLogic/Stubs.swift" "$OUT/"

SDK_ARGS=()
[ -d "$SDK" ] && SDK_ARGS=(-sdk "$SDK")
COMMON=(-swift-version 5 "${SDK_ARGS[@]}" -plugin-path "$PLUGINS" -module-name CurriculumLogic)

if [ "${1:-}" = "--typecheck" ]; then
  log=$("$FRONTEND" -typecheck "${COMMON[@]}" "$OUT"/*.swift 2>&1 | grep -v "libc not found")
  if echo "$log" | grep -q "error:"; then
    echo "$log" | grep -E "error:" -A3
    exit 1
  fi
  echo "typecheck: no errors"
  exit 0
fi

cp "$REPO/Tests/CurriculumLogic/CurriculumLogicTests.swift" "$OUT/main.swift"
"$FRONTEND" -interpret "${COMMON[@]}" "$OUT/main.swift" $(ls "$OUT"/*.swift | grep -v '/main.swift$') 2>&1 \
  | grep -v "libc not found"
exit "${PIPESTATUS[0]}"
