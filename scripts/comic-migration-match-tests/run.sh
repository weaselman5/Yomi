#!/bin/sh
set -eu
cd "$(dirname "$0")"
build_dir="$(mktemp -d)"
trap 'rm -rf "$build_dir"' EXIT
swiftc ../../Yomi/Features/Library/ComicMigrationMatch.swift main.swift -o "$build_dir/comic-migration-match-tests"
"$build_dir/comic-migration-match-tests"
