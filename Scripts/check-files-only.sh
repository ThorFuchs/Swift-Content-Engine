#!/usr/bin/env bash
# Acceptance 10: an outside client that uses only the product ContentEngine links neither SQLite nor the Excel or Git reader.
# The examples Magazine, Workbook and Commit, which use them, prove that the check would notice it.
set -euo pipefail
cd "$(dirname "$0")/.."

uses_sqlite() {
  # Linux compiles SQLite into the binary, Apple platforms link the system library.
  # The output goes to a variable first: grep -q would end the pipe early and fail it.
  local symbols
  if [[ "$(uname)" == Darwin ]]; then symbols=$(otool -L "$1"; nm "$1"); else symbols=$(nm "$1"); fi
  grep -qi 'sqlite3' <<< "$symbols"
}

# The mangled names of the module XLSX start with its length.
uses_xlsx() { local symbols; symbols=$(nm "$1"); grep -q '4XLSX10XLSXReader' <<< "$symbols"; }
uses_git() { local symbols; symbols=$(nm "$1"); grep -q '3Git0A10Repository' <<< "$symbols"; }

build() { swift build --package-path "Examples/$1" --force-resolved-versions >&2 && echo "$(swift build --package-path "Examples/$1" --show-bin-path)/$1"; }

files_only=$(build FilesOnly)
magazine=$(build Magazine)
workbook=$(build Workbook)
commit=$(build Commit)
"$files_only" | diff Examples/FilesOnly/expected-output.txt -
if uses_sqlite "$files_only"; then echo "FilesOnly links SQLite" >&2; exit 1; fi
if ! uses_sqlite "$magazine"; then echo "the check does not find SQLite in Magazine" >&2; exit 1; fi
if uses_xlsx "$files_only" || uses_xlsx "$magazine"; then echo "FilesOnly or Magazine links the Excel reader" >&2; exit 1; fi
if ! uses_xlsx "$workbook"; then echo "the check does not find the Excel reader in Workbook" >&2; exit 1; fi
if uses_sqlite "$workbook"; then echo "Workbook links SQLite" >&2; exit 1; fi
for other in "$files_only" "$magazine" "$workbook"; do
  if uses_git "$other"; then echo "$(basename "$other") links the Git reader" >&2; exit 1; fi
done
if ! uses_git "$commit"; then echo "the check does not find the Git reader in Commit" >&2; exit 1; fi
if uses_sqlite "$commit" || uses_xlsx "$commit"; then echo "Commit links SQLite or the Excel reader" >&2; exit 1; fi
echo "FilesOnly links no SQLite and no Excel or Git reader. Magazine, Workbook and Commit link only their own."
