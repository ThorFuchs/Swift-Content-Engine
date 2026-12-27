#!/usr/bin/env bash
# Runs the example and compares its output.
set -euo pipefail
cd "$(dirname "$0")/.."
swift run --package-path Examples/Workbook --force-resolved-versions Workbook | diff Examples/Workbook/expected-output.txt -
echo "Workbook prints the expected output."
