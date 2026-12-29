#!/bin/bash
# Exercise the shipped preview Codable fields without requiring UIKit.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
{
 echo 'import Foundation'
 sed -n '/^@MainActor enum PanelPunkReadingPreview {/,/^        var image: UIImage?/p' Yomi/Features/Library/ContinueReadingRow.swift | sed '1d;$d'
 cat <<'SWIFT'
}
let blob=Data([1,2,3])
let legacy=Data(#"{"chapterId":"keiyoushi_7422099479605463706_title_1","chapterName":"Saga","page":4,"jpeg":"AQID"}"#.utf8)
let dec=JSONDecoder()
let old=try dec.decode(Entry.self,from:legacy)
precondition(old.page==4 && old.jpeg==nil)
let entry=Entry(chapterId:old.chapterId,chapterName:old.chapterName,page:4,jpeg:blob,renderedPage:true)
let read=try dec.decode(Entry.self,from:JSONEncoder().encode(entry))
precondition(read.page==4 && read.jpeg==blob)
precondition(Entry(chapterId:"other",chapterName:"Other",page:1,jpeg:blob).jpeg==blob)
print("Legacy and rendered preview tests passed")
SWIFT
} > "$work/check.swift"
swift "$work/check.swift"
