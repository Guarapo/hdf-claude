#!/usr/bin/env bash
# Usage: check-github.sh [OWNER/REPO]
#
# Read-only audit of the GitHub controls HDF depends on. It only sends GET
# requests through `gh api`. Save the output as evidence, with the date and
# the identity of the token that ran it.
#
# Defaults come from the effective profile (hdf/org-profile.yml + hdf/profile.yml):
# repository.repo, repository.branches.qa and .prod, repository.required_check.
# check-forge.sh runs this script when repository.forge is github.
#
# Exit code: 0 when every check passes, 1 when at least one check fails.
#
# Environment:
#   HDF_BRANCHES       branches to audit (default: profile prod and qa branches)
#   HDF_STATUS_CHECK   required status check (default: profile repository.required_check, else "criteria")
#   HDF_AGENT_TOKEN=1  the token in use is the agent's token: it must not be admin
set -uo pipefail

PROJECT="${CLAUDE_PROJECT_DIR:-$PWD}"
profile_value() { # profile_value YQ_PATH: project value, else org value
  command -v yq >/dev/null || return 0
  local v=""
  for f in "$PROJECT/hdf/profile.yml" "$PROJECT/hdf/org-profile.yml"; do
    [ -f "$f" ] && v=$(yq -r "$1 // \"\"" "$f" 2>/dev/null || true)
    if [ -n "$v" ] && [ "$v" != "REQUIRED" ]; then echo "$v"; return 0; fi
  done
}

REPO="${1:-$(profile_value .repository.repo)}"
[ -n "$REPO" ] || { echo "usage: check-github.sh OWNER/REPO (or set repository.repo in hdf/profile.yml)"; exit 1; }
BRANCHES="${HDF_BRANCHES:-$(echo "$(profile_value .repository.branches.prod) $(profile_value .repository.branches.qa)" | xargs)}"
BRANCHES="${BRANCHES:-main}"
STATUS_CHECK="${HDF_STATUS_CHECK:-$(profile_value .repository.required_check)}"
STATUS_CHECK="${STATUS_CHECK:-criteria}"
PROD="$(profile_value .repository.branches.prod)"
PROD="${PROD:-main}"

fails=0
warns=0
ok()   { echo "  OK    $*"; }
fail() { echo "  FAIL  $*"; fails=$((fails + 1)); }
warn() { echo "  WARN  $*"; warns=$((warns + 1)); }
# expect VALUE OK_MSG FAIL_MSG: OK when VALUE is "true", FAIL otherwise.
expect() { if [ "$1" = "true" ]; then ok "$2"; else fail "$3"; fi; }

# api PATH [JQ] prints the result, or nothing and returns 1 on HTTP errors.
api() {
  if [ $# -ge 2 ]; then gh api "$1" --jq "$2" 2>/dev/null; else gh api "$1" 2>/dev/null; fi
}

echo "== Date: $(date -u +%FT%TZ)  Repo: $REPO  Branches: $BRANCHES  Prod: $PROD  Check: $STATUS_CHECK"

echo "== Token identity"
login=$(api user .login) || login="(unknown)"
echo "  user:   $login"
scopes=$(gh api -i user 2>/dev/null | tr -d '\r' | awk -F': ' 'tolower($1)=="x-oauth-scopes"{print $2}')
echo "  scopes: ${scopes:-(no header: fine-grained or app token)}"
perms=$(api "repos/$REPO" .permissions) || { fail "cannot read the repo"; perms="{}"; }
echo "  repo role: $perms"
is_admin=$(echo "$perms" | jq -r '.admin // false')
if [ "${HDF_AGENT_TOKEN:-0}" = "1" ]; then
  if [ "$is_admin" = "true" ]; then fail "the agent token is admin"; else ok "the agent token is not admin"; fi
else
  warn "run with a token not declared as the agent's; repeat with HDF_AGENT_TOKEN=1 and the agent token"
fi
echo "  note: .permissions shows the account role, not the limits of a fine-grained token"

for b in $BRANCHES; do
  echo "== Protection of $b"
  classic=$(api "repos/$REPO/branches/$b/protection") || classic=""
  rules=$(api "repos/$REPO/rules/branches/$b") || rules="[]"
  if [ -z "$classic" ] && [ "$(echo "$rules" | jq 'length')" = "0" ]; then
    fail "$b has no classic protection and no rulesets"
    continue
  fi

  # Each value: "true" when either classic protection or a ruleset enforces it.
  pr=$(jq -n --argjson r "$rules" --arg c "$classic" '
    ($c != "" and (($c|fromjson).required_pull_request_reviews != null))
    or any($r[]; .type == "pull_request")')
  approvals=$(jq -n --argjson r "$rules" --arg c "$classic" '
    [ (if $c != "" then ($c|fromjson).required_pull_request_reviews.required_approving_review_count // 0 else 0 end),
      ($r[] | select(.type == "pull_request") | .parameters.required_approving_review_count // 0) ] | max')
  codeowners=$(jq -n --argjson r "$rules" --arg c "$classic" '
    ($c != "" and (($c|fromjson).required_pull_request_reviews.require_code_owner_reviews // false))
    or any($r[]; .type == "pull_request" and (.parameters.require_code_owner_review // false))')
  no_force=$(jq -n --argjson r "$rules" --arg c "$classic" '
    ($c != "" and (($c|fromjson).allow_force_pushes.enabled == false))
    or any($r[]; .type == "non_fast_forward")')
  no_delete=$(jq -n --argjson r "$rules" --arg c "$classic" '
    ($c != "" and (($c|fromjson).allow_deletions.enabled == false))
    or any($r[]; .type == "deletion")')
  check=$(jq -n --argjson r "$rules" --arg c "$classic" --arg s "$STATUS_CHECK" '
    ($c != "" and ((($c|fromjson).required_status_checks.contexts // []) | index($s) != null))
    or any($r[]; .type == "required_status_checks"
               and any(.parameters.required_status_checks[]?; .context == $s))')
  admins=$(jq -n --arg c "$classic" '$c != "" and (($c|fromjson).enforce_admins.enabled // false)')

  expect "$pr"         "requires a pull request"              "does not require a pull request"
  expect "$([ "$approvals" -ge 1 ] && echo true)" "required approvals: $approvals" "does not require approvals"
  expect "$codeowners" "requires CODEOWNERS review"    "does not require CODEOWNERS review"
  expect "$no_force"   "blocks force push"              "allows force push"
  expect "$no_delete"  "blocks branch deletion"          "allows branch deletion"
  expect "$check"      "requires the check '$STATUS_CHECK'"  "does not require the check '$STATUS_CHECK'"
  if [ "$admins" = "true" ]; then ok "applies to admins too (classic)"
  else warn "classic protection does not apply to admins, or rulesets are used: check bypass by hand"; fi

  if [ "$b" = "$PROD" ]; then
    # A change in the evaluated content invalidates the approval (rule 9, DEC-126, DEC-133).
    stale=$(jq -n --argjson r "$rules" --arg c "$classic" '
      ($c != "" and (($c|fromjson).required_pull_request_reviews.dismiss_stale_reviews // false))
      or any($r[]; .type == "pull_request" and (.parameters.dismiss_stale_reviews_on_push // false))')
    last_push=$(jq -n --argjson r "$rules" --arg c "$classic" '
      ($c != "" and (($c|fromjson).required_pull_request_reviews.require_last_push_approval // false))
      or any($r[]; .type == "pull_request" and (.parameters.require_last_push_approval // false))')
    if [ "$stale" = "true" ] || [ "$last_push" = "true" ]; then
      ok "a new push invalidates the approval (dismiss stale: $stale, approve last push: $last_push) (rule 9)"
    else
      fail "a new push keeps the old approval: enable dismiss stale reviews or require approval of the most recent push (rule 9)"
    fi
    # The required checks run again on the combined result (rule 10, DEC-133).
    rerun=$(jq -rn --argjson r "$rules" --arg c "$classic" '
      if any($r[]; .type == "merge_queue") then "merge queue"
      elif ($c != "" and (($c|fromjson).required_status_checks.strict // false))
        or any($r[]; .type == "required_status_checks" and (.parameters.strict_required_status_checks_policy // false))
      then "up-to-date branch" else "" end')
    if [ -n "$rerun" ]; then
      ok "the required checks run again when the base moves ($rerun) (rule 10)"
    else
      fail "the required checks do not run again when the base moves: require branches to be up to date or use a merge queue (rule 10)"
    fi
  fi
done

echo "== CODEOWNERS"
co_errors=$(api "repos/$REPO/codeowners/errors" '.errors | length') || co_errors=""
if [ -z "$co_errors" ]; then
  fail "no CODEOWNERS file on the default branch"
elif [ "$co_errors" != "0" ]; then
  fail "CODEOWNERS has $co_errors errors (gh api repos/$REPO/codeowners/errors)"
else
  ok "CODEOWNERS has no errors"
fi

echo "== Repo-level secrets (production secrets belong in the production environment)"
if ! secrets=$(api "repos/$REPO/actions/secrets" '.secrets[].name'); then
  fail "cannot list them"
elif [ -n "$secrets" ]; then
  while IFS= read -r s; do echo "  name: $s"; done <<< "$secrets"
  warn "repo-level secrets exist: the agent space can see them; confirm none is a production secret (rule 3)"
else
  ok "no repo-level secrets"
fi

echo "== Environments"
envs=$(api "repos/$REPO/environments" '.environments[].name') || envs=""
for e in qa production; do
  if ! echo "$envs" | grep -qx "$e"; then fail "missing environment $e"; continue; fi
  ok "environment $e exists"
  policy=$(api "repos/$REPO/environments/$e" '.deployment_branch_policy')
  if [ -z "$policy" ] || [ "$policy" = "null" ]; then
    fail "$e accepts deployments from any branch"
  else
    allowed=$(api "repos/$REPO/environments/$e/deployment-branch-policies" '[.branch_policies[].name] | join(",")')
    echo "  $e: policy=$policy branches=${allowed:-(protected branches)}"
  fi
  if [ "$e" = "production" ]; then
    reviewers=$(api "repos/$REPO/environments/$e" '[.protection_rules[]? | select(.type == "required_reviewers")] | length')
    expect "$([ "${reviewers:-0}" -ge 1 ] && echo true)" "production requires reviewers (rule 6)" "production does not require reviewers (rule 6)"
    self=$(api "repos/$REPO/environments/$e" 'any(.protection_rules[]?; .type == "required_reviewers" and (.prevent_self_review // false))')
    expect "$self" "production prevents self-review (rule 8)" "production allows self-review: enable prevent_self_review (rule 8)"
  fi
done

echo "== Result: $fails failures, $warns warnings"
echo "   Out of scope: the deployment platform and the agent's isolated environment."
[ "$fails" -eq 0 ]
