#!/usr/bin/env bash
# HDF guard: PreToolUse hook for Bash, Edit, Write and NotebookEdit.
#
# Role: the subagent type from the hook input (`agent_type`, e.g. "hdf:evaluator"),
# or HDF_AGENT_ROLE when the agent runs as the main session (e.g. headless in a
# devcontainer). With no role, only the rules for every session apply.
#
# This hook lowers the chance of mistakes. It is not a security boundary: branch
# protection, token permissions and the isolated environment are.
set -euo pipefail

input=$(cat)
field() { jq -r "$1 // \"\"" <<<"$input"; }

agent=$(field .agent_type)
tool=$(field .tool_name)
cmd=$(field .tool_input.command)
file=$(field '(.tool_input.file_path // .tool_input.notebook_path)')
project="${CLAUDE_PROJECT_DIR:-$(field .cwd)}"

role="${agent##*:}"
[ -z "$role" ] && role="${HDF_AGENT_ROLE:-}"

decide() { # decide DECISION REASON
  jq -n --arg d "$1" --arg r "HDF: $2" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: $d, permissionDecisionReason: $r}}'
  exit 0
}

# profile_list KEY prints a list from the project and org profiles, one item per line.
profile_list() {
  command -v yq >/dev/null || return 0
  for f in "$project/hdf/org-profile.yml" "$project/hdf/profile.yml"; do
    [ -f "$f" ] && yq -r "$1 // [] | .[]" "$f" 2>/dev/null
  done
  return 0
}

prod_branch() {
  local b=""
  if command -v yq >/dev/null; then
    for f in "$project/hdf/org-profile.yml" "$project/hdf/profile.yml"; do
      [ -f "$f" ] && b=$(yq -r '.github.branches.prod // ""' "$f" 2>/dev/null || true)
      [ -n "$b" ] && [ "$b" != "REQUIRED" ] && break
    done
  fi
  echo "${b:-main}"
}

protected_path() { # protected_path PATH
  local p="${1#"$project"/}"
  p="${p#./}"
  case "$p" in
    criteria/* | tests/* | hdf/* | .github/* | .claude/* | .devcontainer/* | CODEOWNERS) return 0 ;;
  esac
  return 1
}

# --- Rules for every session -------------------------------------------------
if [ "$tool" = "Bash" ]; then
  prod=$(prod_branch)
  git_push='(^|[[:space:];&|(])git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+push'
  if grep -Eq "${git_push}.*[[:space:]](--force|-f|--force-with-lease)([=[:space:]]|$)" <<<"$cmd"; then
    decide deny "force push is not allowed (core rule 4)"
  fi
  if grep -Eq "${git_push}([[:space:]].*)?[[:space:]:+]${prod}([[:space:]]|$)" <<<"$cmd"; then
    decide deny "push to the production branch '$prod' is not allowed (core rule 4)"
  fi
  if grep -Eq '(^|[[:space:];&|(])gh[[:space:]]+pr[[:space:]]+merge([[:space:]]|$)' <<<"$cmd"; then
    decide ask "merging needs the specialist's approval, per action (core rule 5)"
  fi
fi

# --- Evaluator: read-only ------------------------------------------------------
if [ "$role" = "evaluator" ]; then
  case "$tool" in
    Edit | Write | NotebookEdit) decide deny "the Evaluator is read-only (core rule 1)" ;;
  esac
  if [ "$tool" = "Bash" ]; then
    case "$cmd" in
      *';'* | *'&'* | *'|'* | *'`'* | *'$'* | *'>'* | *'<'* | *$'\n'* | *--output*)
        decide deny "the Evaluator runs one plain read command, without chaining, substitution or redirection" ;;
    esac
    allowed=("gh run list" "gh run view" "gh pr checks" "gh pr view" "gh pr diff"
             "git log" "git show" "git diff" "git rev-parse")
    while IFS= read -r extra; do [ -n "$extra" ] && allowed+=("$extra"); done < <(profile_list '.evaluator.extra_allowed_commands')
    for prefix in "${allowed[@]}"; do
      if [ "$cmd" = "$prefix" ] || [[ "$cmd" == "$prefix "* ]]; then exit 0; fi
    done
    decide deny "command not allowed for the Evaluator. Allowed: ${allowed[*]}"
  fi
fi

# --- Generator: no changes to protected paths ------------------------------------
if [ "$role" = "generator" ]; then
  case "$tool" in
    Edit | Write | NotebookEdit)
      if protected_path "$file"; then decide deny "'$file' is protected; the Generator cannot change it (core rule 2)"; fi ;;
    Bash)
      writes='(>|[[:space:]]tee[[:space:]]|sed[[:space:]]+-i|(^|[[:space:];&|])(cp|mv|rm|truncate|chmod|ln|install)[[:space:]]|git[[:space:]]+(rm|mv|checkout|restore)[[:space:]])'
      paths='(^|[[:space:]"'"'"'=/])(criteria|tests|hdf|\.github|\.claude|\.devcontainer)/|CODEOWNERS'
      if grep -Eq "$writes" <<<"$cmd" && grep -Eq "$paths" <<<"$cmd"; then
        decide deny "this command may change a protected path; the Generator cannot do that (core rule 2)"
      fi ;;
  esac
fi

exit 0
