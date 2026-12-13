#!/usr/bin/env bash
# HDF guard: PreToolUse hook for Bash, Edit, Write and NotebookEdit.
#
# Role: the subagent type from the hook input (`agent_type`, e.g. "hdf:evaluator"),
# or HDF_AGENT_ROLE when the agent runs as the main session (e.g. headless in a
# devcontainer, or the specialist's own session). With no role, only the rules
# for every session apply.
#
# Rule numbers refer to core/RULES.md.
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

# Repository settings live under `repository`; `github` is still read as an alias.
prod_branch() {
  local b=""
  if command -v yq >/dev/null; then
    for f in "$project/hdf/org-profile.yml" "$project/hdf/profile.yml"; do
      [ -f "$f" ] && b=$(yq -r '.repository.branches.prod // .github.branches.prod // ""' "$f" 2>/dev/null || true)
      [ -n "$b" ] && [ "$b" != "REQUIRED" ] && break
    done
  fi
  echo "${b:-main}"
}

# forge: repository.forge of the project, else of the organization, else github.
forge() {
  local v=""
  if command -v yq >/dev/null; then
    for f in "$project/hdf/profile.yml" "$project/hdf/org-profile.yml"; do
      [ -f "$f" ] && v=$(yq -r '.repository.forge // ""' "$f" 2>/dev/null || true)
      [ -n "$v" ] && [ "$v" != "REQUIRED" ] && break
    done
  fi
  echo "${v:-github}"
}

ere_escape() { printf '%s\n' "$1" | sed 's/[][\.*^$+?(){}|]/\\&/g'; }

protected_path() { # protected_path PATH
  local p="${1#"$project"/}"
  p="${p#./}"
  case "$p" in
    criteria/* | tests/* | hdf/* | .github/* | .gitlab/* | .gitlab-ci.yml | .claude/* | .devcontainer/* | CODEOWNERS) return 0 ;;
  esac
  return 1
}

# cli_segments CLI SUBCOMMAND_RE prints each `CLI <subcommand>` invocation in
# the command, up to the next separator, one per line.
cli_segments() {
  grep -Eo "(^|[[:space:];&|(])$1[[:space:]]+$2([[:space:]][^;&|)]*)?" <<<"$cmd" || true
}
gh_segments() { cli_segments gh "$1"; }

# Shell writes, reused by the Generator (protected paths) and the specialist (any path).
writes='(>|[[:space:]]tee[[:space:]]|sed[[:space:]]+-i|(^|[[:space:];&|])(cp|mv|rm|truncate|chmod|ln|install)[[:space:]]|git[[:space:]]+(rm|mv|checkout|restore)[[:space:]])'

# --- Rules for every session -------------------------------------------------
if [ "$tool" = "Bash" ]; then
  git_push='(^|[[:space:];&|(])git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+push'
  if grep -Eq "${git_push}.*[[:space:]](--force|-f|--force-with-lease)([=[:space:]]|$)" <<<"$cmd"; then
    decide deny "force push is not allowed (rule 5)"
  fi
  prod=$(prod_branch)
  while IFS= read -r b; do
    [ -z "$b" ] && continue
    if grep -Eq "${git_push}([[:space:]].*)?([[:space:]:+]|refs/heads/)$(ere_escape "$b")([[:space:]]|$)" <<<"$cmd"; then
      if [ "$b" = "$prod" ]; then
        decide deny "push to the production branch '$b' is not allowed (rules 4 and 5)"
      fi
      decide deny "push to '$b' is not allowed: it deploys automatically to production (rules 4 and 5)"
    fi
  done < <(printf '%s\n' "$prod"; profile_list '(.repository.branches.auto_deploy // .github.branches.auto_deploy)')

  while IFS= read -r seg; do
    [ -z "$seg" ] && continue
    if grep -Eq '[[:space:]]--admin([[:space:]]|$)' <<<"$seg" \
       || ! grep -Eq '[[:space:]]--(auto|disable-auto)([[:space:]]|$)' <<<"$seg"; then
      decide deny "the protected mechanism merges after the specialist's approval outside this session; use 'gh pr merge --auto' (rule 7)"
    fi
  done < <(gh_segments 'pr[[:space:]]+merge')
  if grep -Eq '(^|[[:space:];&|(])gh[[:space:]]+api[[:space:]].*pulls/[0-9]+/merge([[:space:]]|$)' <<<"$cmd"; then
    decide deny "the protected mechanism merges after the specialist's approval outside this session (rule 7)"
  fi

  while IFS= read -r seg; do
    [ -z "$seg" ] && continue
    if grep -Eq '[[:space:]](--approve|-a)([=[:space:]]|$)' <<<"$seg"; then
      decide deny "an agent never approves; the specialist approves personally in the protected control, outside the work session (rule 6)"
    fi
  done < <(gh_segments 'pr[[:space:]]+review')
  if grep -Eq '(^|[[:space:];&|(])gh[[:space:]]+api[[:space:]].*pulls/[0-9]+/reviews.*event=APPROVE' <<<"$cmd"; then
    decide deny "an agent never approves; the specialist approves personally in the protected control, outside the work session (rule 6)"
  fi

  # GitLab (glab), whatever the profile's forge: a session may have glab even
  # when the profile names another forge. No auto-merge exception here: the
  # protected mechanism is configured in the forge, outside the session.
  if [ -n "$(cli_segments glab 'mr[[:space:]]+merge')" ] \
     || grep -Eq '(^|[[:space:];&|(])glab[[:space:]]+api[[:space:]].*merge_requests/[0-9]+/merge([[:space:]?]|$)' <<<"$cmd"; then
    decide deny "the protected mechanism merges after the specialist's approval outside this session (rule 7)"
  fi
  if [ -n "$(cli_segments glab 'mr[[:space:]]+approve')" ] \
     || grep -Eq '(^|[[:space:];&|(])glab[[:space:]]+api[[:space:]].*merge_requests/[0-9]+/approve([[:space:]?]|$)' <<<"$cmd"; then
    decide deny "an agent never approves; the specialist approves personally in the protected control, outside the work session (rule 6)"
  fi
fi

# --- Specialist session: read-only for code and infrastructure (DEC-104) --------
if [ "$role" = "specialist" ]; then
  reason="the specialist's session is read-only for code and infrastructure; writes go through agents in the isolated environment (rule 19, DEC-104)"
  case "$tool" in
    Edit | Write | NotebookEdit) decide deny "$reason" ;;
  esac
  if [ "$tool" = "Bash" ]; then
    # Redirections that write nothing do not count as writes.
    plain=$(sed -E 's/[0-9]*>&[0-9-]//g; s/[0-9]*>[[:space:]]*\/dev\/null//g' <<<"$cmd")
    gh_write='(^|[[:space:];&|(])gh[[:space:]]+(pr[[:space:]]+(create|merge)|workflow[[:space:]]+run)([[:space:]]|$)'
    gh_api_write='(^|[[:space:];&|(])gh[[:space:]]+api[[:space:]].*(-X|--method)[=[:space:]]*(POST|PUT|PATCH|DELETE)'
    gh_api_fields='(^|[[:space:];&|(])gh[[:space:]]+api[[:space:]].*[[:space:]](-f|-F|--field|--raw-field|--input)([=[:space:]]|$)'
    gh_api_get='(-X|--method)[=[:space:]]*GET'
    glab_write='(^|[[:space:];&|(])glab[[:space:]]+(mr[[:space:]]+(create|merge|approve)|ci[[:space:]]+(run|retry|trigger))([[:space:]]|$)'
    glab_api_write='(^|[[:space:];&|(])glab[[:space:]]+api[[:space:]].*(-X|--method)[=[:space:]]*(POST|PUT|PATCH|DELETE)'
    glab_api_fields='(^|[[:space:];&|(])glab[[:space:]]+api[[:space:]].*[[:space:]](-f|-F|--field|--raw-field|--input)([=[:space:]]|$)'
    git_write='(^|[[:space:];&|(])git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+(commit|push)([[:space:]]|$)'
    if grep -Eq "$writes" <<<"$plain" || grep -Eq "$git_write" <<<"$cmd" \
       || grep -Eq "$gh_write" <<<"$cmd" || grep -Eq "$gh_api_write" <<<"$cmd" \
       || { grep -Eq "$gh_api_fields" <<<"$cmd" && ! grep -Eq "$gh_api_get" <<<"$cmd"; } \
       || grep -Eq "$glab_write" <<<"$cmd" || grep -Eq "$glab_api_write" <<<"$cmd" \
       || { grep -Eq "$glab_api_fields" <<<"$cmd" && ! grep -Eq "$gh_api_get" <<<"$cmd"; }; then
      decide deny "$reason"
    fi
  fi
fi

# --- Evaluator: read-only ------------------------------------------------------
if [ "$role" = "evaluator" ]; then
  case "$tool" in
    Edit | Write | NotebookEdit) decide deny "the Evaluator is read-only (rule 1)" ;;
  esac
  if [ "$tool" = "Bash" ]; then
    case "$cmd" in
      *';'* | *'&'* | *'|'* | *'`'* | *'$'* | *'>'* | *'<'* | *$'\n'* | *--output*)
        decide deny "the Evaluator runs one plain read command, without chaining, substitution or redirection" ;;
    esac
    # git reads for every forge; forge reads only for a forge this plugin knows.
    # Other forges add their read commands with evaluator.extra_allowed_commands.
    allowed=("git log" "git show" "git diff" "git rev-parse")
    if [ "$(forge)" = "github" ]; then
      allowed+=("gh run list" "gh run view" "gh pr checks" "gh pr view" "gh pr diff")
    fi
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
      if protected_path "$file"; then decide deny "'$file' is protected; the Generator cannot change it (rule 2)"; fi ;;
    Bash)
      paths='(^|[[:space:]"'"'"'=/])(criteria|tests|hdf|\.github|\.gitlab|\.claude|\.devcontainer)/|CODEOWNERS|\.gitlab-ci\.yml'
      if grep -Eq "$writes" <<<"$cmd" && grep -Eq "$paths" <<<"$cmd"; then
        decide deny "this command may change a protected path; the Generator cannot do that (rule 2)"
      fi ;;
  esac
fi

exit 0
