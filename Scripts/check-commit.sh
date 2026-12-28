#!/usr/bin/env bash
# Runs the example on the commit that is checked out and compares its output. Uncommitted changes don't count.
set -euo pipefail
cd "$(dirname "$0")/.."
expected="commit $(git -c safe.directory='*' rev-parse HEAD)
b1  git: books.json:1 [item 0]
b2  git: books.json:2 [item 1]"
diff <(echo "$expected") <(swift run --package-path Examples/Commit --force-resolved-versions Commit)
echo "Commit prints the expected output."
