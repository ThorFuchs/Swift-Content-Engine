#!/usr/bin/env bash
# Builds the DocC archive of every product. A warning, such as a link that leads nowhere, fails the build.
#
#   bash Scripts/build-docs.sh [OUT]      OUT must be new or empty, by default a temporary directory
#
# Adapted from Scripts/Docs/docc.sh of Swift Content Collections (Apache-2.0).
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-$(mktemp -d)}"
mkdir -p "$out"
[[ -z "$(ls -A "$out")" ]] || { echo "error: $out is not empty" >&2; exit 2; }
out="$(cd "$out" && pwd)"
docc=(docc)
if [[ "$(uname)" == Darwin ]]; then docc=(xcrun docc); fi

log="$(swift package --force-resolved-versions dump-symbol-graph --minimum-access-level public --skip-synthesized-members 2>&1)" || { echo "$log"; exit 1; }
graphs="$(sed -n 's/^Files written to //p' <<< "$log" | tail -1)"
[[ -d "$graphs" ]] || { echo "$log"; echo "error: no symbol graphs" >&2; exit 1; }

for module in ContentEngine ContentEngineGit ContentEngineSQLite ContentEngineXLSX; do
  symbols="$out/symbols/$module"
  mkdir -p "$symbols"
  cp "$graphs/$module.symbols.json" "$symbols/"
  cp "$graphs/$module"@*.symbols.json "$symbols/" 2>/dev/null || true
  "${docc[@]}" convert "Sources/$module/$module.docc" --fallback-display-name "$module" \
    --fallback-bundle-identifier "swift-content-engine.$module" --additional-symbol-graph-dir "$symbols" \
    --output-path "$out/$module.doccarchive" --warnings-as-errors
done
echo "Documentation: $out"
