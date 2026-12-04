#!/usr/bin/env bash
# Tests for the guard hook and the profile check. Needs: bash, jq, yq v4.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GUARD="$ROOT/scripts/guard.sh"
CHECK="$ROOT/scripts/check-profile.sh"
FIX="$ROOT/tests/fixtures"
failures=0
indent() { sed 's/^/      /'; }

# guard EXPECTED ROLE TOOL KEY VALUE: KEY is command or file_path.
guard() {
  local expected="$1" role="$2" tool="$3" key="$4" value="$5" input got
  input=$(jq -n --arg r "$role" --arg t "$tool" --arg k "$key" --arg v "$value" \
    '{agent_type: $r, tool_name: $t, tool_input: {($k): $v}, cwd: "/work"}')
  got=$(CLAUDE_PROJECT_DIR=/work HDF_AGENT_ROLE='' "$GUARD" <<<"$input" | jq -r '.hookSpecificOutput.permissionDecision // "none"' 2>/dev/null)
  got="${got:-none}"
  if [ "$got" = "$expected" ]; then echo "ok    guard $role $tool: $value -> $got"
  else echo "FAIL  guard $role $tool: $value -> $got (expected $expected)"; failures=$((failures + 1)); fi
}

# Every session.
guard deny  ""              Bash command "git push origin main"
guard deny  ""              Bash command "git push origin HEAD:main"
guard deny  ""              Bash command "git -C /work push --force origin feature/x"
guard deny  ""              Bash command "git push -f"
guard none  ""              Bash command "git push origin feature/main-menu"
guard none  ""              Bash command "git push -u origin feature/x"
guard ask   ""              Bash command "gh pr merge 12 --squash"
guard none  ""              Edit file_path "/work/criteria/seo.md"

# Evaluator.
guard deny  "hdf:evaluator" Edit file_path "/work/src/app.go"
guard deny  "hdf:evaluator" Write file_path "/work/notes.md"
guard none  "hdf:evaluator" Bash command "gh pr checks 12"
guard none  "hdf:evaluator" Bash command "git diff main...HEAD"
guard deny  "hdf:evaluator" Bash command "gh pr checks 12; rm -rf /"
guard deny  "hdf:evaluator" Bash command "gh run view 1 | sh"
guard deny  "hdf:evaluator" Bash command "gh pr view \$(whoami)"
guard deny  "hdf:evaluator" Bash command "git diff --output=x"
guard deny  "hdf:evaluator" Bash command "go test ./..."
guard deny  "evaluator"     Bash command "gh prx checks"

# Generator.
guard deny  "hdf:generator" Edit file_path "/work/criteria/seo.md"
guard deny  "hdf:generator" Write file_path "tests/run.sh"
guard deny  "hdf:generator" Edit file_path "/work/.github/workflows/ci.yml"
guard deny  "hdf:generator" Write file_path "/work/CODEOWNERS"
guard none  "hdf:generator" Edit file_path "/work/internal/app/router.go"
guard deny  "hdf:generator" Bash command "echo x > criteria/a.md"
guard deny  "hdf:generator" Bash command "sed -i s/a/b/ tests/run.sh"
guard deny  "hdf:generator" Bash command "rm -rf .github/workflows"
guard none  "hdf:generator" Bash command "go test ./..."
guard none  "hdf:generator" Bash command "cat tests/run.sh"

# profile CASE EXPECTED_EXIT [GREP]: GREP must appear in the output.
profile() {
  local case="$1" expected="$2" pattern="${3:-}" out code
  out=$("$CHECK" "$FIX/$case" 2>&1); code=$?
  if [ "$code" != "$expected" ]; then
    echo "FAIL  profile $case: exit $code (expected $expected)"; indent <<<"$out"; failures=$((failures + 1)); return
  fi
  if [ -n "$pattern" ] && ! grep -q -- "$pattern" <<<"$out"; then
    echo "FAIL  profile $case: output lacks '$pattern'"; indent <<<"$out"; failures=$((failures + 1)); return
  fi
  echo "ok    profile $case -> exit $code"
}

profile ok        0
profile looser    1 "verification.retries_max"
profile looser    1 "data.authorized_destinations"
profile looser    1 "finops.debit_event"
profile exception 0
profile floor     1 "below the HDF core floor 4"
profile unset     1 "meta.name is REQUIRED"
profile glob-ok   0
profile glob-bad  1 "isolation.network_allowlist"

# github CASE EXPECTED_EXIT [GREP...]: check-github.sh against a stubbed `gh`.
github() {
  local case="$1" expected="$2" out code pattern; shift 2
  out=$(PATH="$ROOT/tests/gh-stub:$PATH" GH_STUB_DIR="$FIX/$case" HDF_AGENT_TOKEN=1 HDF_BRANCHES=main \
        HDF_STATUS_CHECK=criteria CLAUDE_PROJECT_DIR="$FIX/$case" "$ROOT/scripts/check-github.sh" o/r 2>&1); code=$?
  if [ "$code" != "$expected" ]; then
    echo "FAIL  github $case: exit $code (expected $expected)"; indent <<<"$out"; failures=$((failures + 1)); return
  fi
  for pattern in "$@"; do
    if ! grep -q -- "$pattern" <<<"$out"; then
      echo "FAIL  github $case: output lacks '$pattern'"; indent <<<"$out"; failures=$((failures + 1)); return
    fi
  done
  echo "ok    github $case -> exit $code"
}

github github-protected 0 "OK    blocks force push" "OK    blocks branch deletion" "OK    the agent token is not admin" "production requires reviewers"
github github-open      1 "main has no classic protection and no rulesets" "no CODEOWNERS file" "missing environment qa"

echo "== $failures failures"
[ "$failures" -eq 0 ]
