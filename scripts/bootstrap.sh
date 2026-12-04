#!/usr/bin/env bash
# Usage: bootstrap.sh [PROJECT_DIR]
#
# Copies the repo-bound HDF files from templates/ into the project. It never
# overwrites a file: when a file exists and differs, it prints the diff and leaves
# it alone. A developer runs this on a work branch and opens a PR; the agent does
# not (these paths are protected).
set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="${1:-${CLAUDE_PROJECT_DIR:-$PWD}}"
TEMPLATES="$PLUGIN_ROOT/templates"

created=0; same=0; differs=0
while IFS= read -r -d '' src; do
  rel="${src#"$TEMPLATES"/}"
  dst="$PROJECT/$rel"
  if [ ! -e "$dst" ]; then
    mkdir -p "$(dirname "$dst")"
    cp "$src" "$dst"
    echo "CREATED  $rel"; created=$((created + 1))
  elif cmp -s "$src" "$dst"; then
    echo "SAME     $rel"; same=$((same + 1))
  else
    echo "DIFFERS  $rel (kept; template diff below)"; differs=$((differs + 1))
    diff -u "$dst" "$src" | sed 's/^/         /' || true
  fi
done < <(find "$TEMPLATES" -type f -print0 | sort -z)

echo "== Result: $created created, $same unchanged, $differs kept with differences"
echo "Next: fill hdf/profile.yml, add tests/run.sh, replace @OWNER in CODEOWNERS, then run the hdf-check skill."
