#!/usr/bin/env bash
# Acceptance 10: an outside client that uses only the product ContentEngine links no SQLite.
# The Magazine example, which does use SQLite, proves that the check would notice it.
set -euo pipefail
cd "$(dirname "$0")/.."

uses_sqlite() {
  # Linux compiles SQLite into the binary, Apple platforms link the system library.
  # The output goes to a variable first: grep -q would end the pipe early and fail it.
  local symbols
  if [[ "$(uname)" == Darwin ]]; then symbols=$(otool -L "$1"; nm "$1"); else symbols=$(nm "$1"); fi
  grep -qi 'sqlite3' <<< "$symbols"
}

build() { swift build --package-path "Examples/$1" --force-resolved-versions >&2 && echo "$(swift build --package-path "Examples/$1" --show-bin-path)/$1"; }

files_only=$(build FilesOnly)
magazine=$(build Magazine)
"$files_only" | diff Examples/FilesOnly/expected-output.txt -
if uses_sqlite "$files_only"; then echo "FilesOnly links SQLite" >&2; exit 1; fi
if ! uses_sqlite "$magazine"; then echo "the check does not find SQLite in Magazine" >&2; exit 1; fi
echo "FilesOnly links no SQLite, Magazine does."
