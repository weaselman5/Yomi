#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../Sources"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
{
  echo 'import Foundation'
  echo 'struct TVComic: Codable { let id: String }'
  sed -n '/^struct SuwayomiChapterItem:/,/^}/p' TVComicSource.swift
  sed -n '/^enum TVReadingMode:/,/^}/p; /^struct TVReadingProgress:/,/^}/p' TVComicReader.swift
  sed -n '/^struct TVResume:/,/^}/p' PanelPunkTVApp.swift
  echo 'extension TVResume {'
  sed -n '/^    var resumeLabel:/,/^}/p; /^extension SuwayomiChapterItem/,/^}/p' TVHomeArtwork.swift
  cat <<'SWIFT'
let issue = SuwayomiChapterItem(id: 1, index: 0, name: "Saga #1", chapterNumber: 1, pageCount: 32, uploadDate: nil, scanlator: nil, read: nil)
let entry = TVResume(comic: .init(id:"saga"), issue:issue, progress:.init(mode:.full))
var history: [TVResume] = []
entry.recordBrowserOpen(in: &history)
precondition(history.count == 1 && history[0].resumeLabel == "#1" && history[0].fraction == 0)
var legacy = entry
legacy.progress.page = 3
legacy.progress.panel = 2
legacy.progress.updated = .distantPast
legacy.importedFraction = 0.12
let old = try JSONEncoder().encode(legacy)
let saved = try JSONDecoder().decode(TVResume.self, from:old)
precondition(!saved.issueOnly && saved.resumeLabel == "Page 4")
history = [TVResume(comic:.init(id:"other"), issue:issue, progress:.init(mode:.full)),saved]
var opened = entry
opened.issueCover = "cover1"
opened.recordBrowserOpen(in:&history)
entry.recordBrowserOpen(in:&history)
let restored = try JSONDecoder().decode([TVResume].self,from:JSONEncoder().encode(history))
precondition(restored.count == 2 && restored[0].id == entry.id && restored[1].comic.id == "other")
precondition(restored[0].progress.page == 3 && restored[0].progress.panel == 2 && restored[0].importedFraction == 0.12)
precondition(restored[0].issueCover == "cover1" && restored[0].issueOnly && restored[0].progress.updated > .distantPast)
print("Browser history, legacy bookmarks, issue covers and deduplication passed")
SWIFT
} > "$work/main.swift"
swiftc "$work/main.swift" -o "$work/test"
"$work/test"
