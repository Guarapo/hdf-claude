#!/usr/bin/env bash
# Usage: check-forge.sh [ARGS...]
#
# Read-only audit of the controls HDF needs from the forge that hosts the
# repository (repository.forge in the effective profile, default github).
# It runs the audit of that forge with ARGS. A forge this plugin cannot audit
# fails: a person must check its branch protection, approvals, code owners and
# environments by hand and keep the evidence.
#
# Exit code: the forge audit's, or 1 when the forge is not audited.
set -uo pipefail

PLUGIN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="${CLAUDE_PROJECT_DIR:-$PWD}"

forge=""
if command -v yq >/dev/null; then
  for f in "$PROJECT/hdf/profile.yml" "$PROJECT/hdf/org-profile.yml"; do
    [ -f "$f" ] && forge=$(yq -r '.repository.forge // ""' "$f" 2>/dev/null || true)
    if [ -n "$forge" ] && [ "$forge" != "REQUIRED" ]; then break; fi
    forge=""
  done
fi
forge="${forge:-github}"

case "$forge" in
  github) exec "$PLUGIN_ROOT/scripts/check-github.sh" "$@" ;;
  *)
    echo "== Forge: $forge"
    echo "  FAIL  this plugin cannot audit $forge yet: check by hand that the production branch"
    echo "        needs a reviewed change request, blocks force push and deletion, needs code owner"
    echo "        review, drops approvals on new pushes, and that production deploys need a"
    echo "        reviewer other than the author (rules 3 to 8). Keep the evidence."
    echo "== Result: 1 failures"
    exit 1 ;;
esac
