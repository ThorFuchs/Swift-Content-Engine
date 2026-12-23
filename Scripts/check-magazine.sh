#!/usr/bin/env bash
# Runs the example and compares its output.
set -euo pipefail
cd "$(dirname "$0")/.."
swift run --package-path Examples/Magazine --force-resolved-versions Magazine | diff Examples/Magazine/expected-output.txt -
echo "Magazine prints the expected output."
