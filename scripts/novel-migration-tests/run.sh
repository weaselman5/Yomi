#!/bin/sh
# S215: novel migration — which chapters of the new source take the old reading state (NovelMigrationPlan) and how
# chapter numbers are recognized from novel chapter names (ChapterRecognition). Compiles on macOS (no test target).
set -e
cd "$(dirname "$0")"
out="${TMPDIR:-/tmp}/yomi-novel-migration-tests"
swiftc -O -o "$out" ../../Yomi/Features/Library/NovelMigrationPlan.swift ../../Yomi/Core/ChapterRecognition.swift main.swift
"$out"
