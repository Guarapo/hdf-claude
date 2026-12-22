#!/usr/bin/env bash
# HDF guard: PreToolUse hook for Bash, Edit, Write and NotebookEdit.
#
# Role: the subagent type from the hook input (`agent_type`, e.g. "hdf:evaluator"),
# or HDF_AGENT_ROLE when the agent runs as the main session (e.g. headless in a
# devcontainer, or the specialist's own session). With no role, only the rules
# for every session apply.
#
# Maintainer: in a main session with no role or the specialist role, the role
# file switches on the maintainer exception to rule 19 until expires_at; it is
# read on every call. The file is ${HDF_CONFIG_DIR:-~/.config/hdf}/roles/<meta.name>.json
# ({role, project, reason, by, expires_at, environment_id}), outside the project.
# It counts only when all of these hold:
#   - it is a regular file of the current user with mode 600, for this checkout;
#   - the session runs in the isolated environment it names: the tool that
#     creates the environment sets HDF_ENVIRONMENT_ID;
#   - the organization allows the role (isolation.maintainer.allowed), lists this
#     repository in isolation.maintainer.repositories, and the time left is not
#     longer than isolation.maintainer.max_hours.
# In any other case the role stays as it was. Only a person writes the file, with
# `hdf role use` in their own terminal: no session may write it or run
# `hdf role use` here.
#
# Custodian: the agent that writes criteria/, tests/ and hdf/profile.yml, only in
# an isolated environment (HDF_ENVIRONMENT_ID), for a person's approval.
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

roles_dir="${HDF_CONFIG_DIR:-$HOME/.config/hdf}/roles"
role_file=""
environment_id="${HDF_ENVIRONMENT_ID:-}"

# maintainer_hours prints the longest time the maintainer role may stay on in
# this repository, or fails when the organization does not allow the role here.
# The project profile can only narrow it: allowed false, a list of repositories
# without this one, or a lower max_hours.
maintainer_hours() {
  local org="$project/hdf/org-profile.yml" proj="$project/hdf/profile.yml" repo hours own
  [ -f "$org" ] || return 1
  [ "$(yq -r '.isolation.maintainer.allowed' "$org" 2>/dev/null)" = "true" ] || return 1
  [ "$(yq -r '.isolation.maintainer.allowed' "$proj" 2>/dev/null)" != "false" ] || return 1
  repo=$(yq -r '.repository.repo // ""' "$proj" 2>/dev/null)
  [ -n "$repo" ] && [ "$repo" != "REQUIRED" ] || return 1
  R="$repo" yq -e '.isolation.maintainer.repositories // [] | any_c(. == strenv(R))' "$org" >/dev/null 2>&1 || return 1
  hours=$(yq -r '.isolation.maintainer.max_hours // ""' "$org" 2>/dev/null)
  [[ "$hours" =~ ^[0-9]+([.][0-9]+)?$ ]] || return 1
  if yq -e '.isolation.maintainer | has("repositories")' "$proj" >/dev/null 2>&1; then
    R="$repo" yq -e '.isolation.maintainer.repositories // [] | any_c(. == strenv(R))' "$proj" >/dev/null 2>&1 || return 1
  fi
  if yq -e '.isolation.maintainer | has("max_hours")' "$proj" >/dev/null 2>&1; then
    own=$(yq -r '.isolation.maintainer.max_hours' "$proj" 2>/dev/null)
    [[ "$own" =~ ^[0-9]+([.][0-9]+)?$ ]] || return 1
    hours=$(jq -n --argjson a "$hours" --argjson b "$own" '[$a, $b] | min')
  fi
  echo "$hours"
}

if command -v yq >/dev/null && [ -f "$project/hdf/profile.yml" ]; then
  name=$(yq -r '.meta.name // ""' "$project/hdf/profile.yml" 2>/dev/null || true)
  if [[ "$name" =~ ^[a-z0-9][a-z0-9-]{0,40}$ ]]; then role_file="$roles_dir/$name.json"; fi
fi
if [ -z "$agent" ] && { [ -z "$role" ] || [ "$role" = "specialist" ]; } \
   && [ -n "$environment_id" ] && [ -n "$role_file" ] && [ -f "$role_file" ] && [ ! -L "$role_file" ] && [ -O "$role_file" ] \
   && [ -n "$(find "$role_file" -prune -perm 600 2>/dev/null)" ] \
   && hours=$(maintainer_hours) \
   && jq -e --arg p "$project" --arg e "$environment_id" --argjson h "$hours" \
        '.role == "maintainer" and .project == $p and .environment_id == $e and ((.reason // "") | length > 0)
         and (((.expires_at // "") | fromdateiso8601) - now | . > 0 and . <= $h * 3600)' "$role_file" >/dev/null 2>&1; then
  role="maintainer"
fi

decide() { # decide DECISION REASON
  jq -n --arg d "$1" --arg r "HDF: $2" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: $d, permissionDecisionReason: $r}}'
  exit 0
}

# profile_list KEY prints a list (or a single value) from the project and org
# profiles, one item per line.
profile_list() {
  command -v yq >/dev/null || return 0
  for f in "$project/hdf/org-profile.yml" "$project/hdf/profile.yml"; do
    [ -f "$f" ] && yq -r "($1 // []) | ((select(tag == \"!!seq\") | .[]), select(tag == \"!!str\"))" "$f" 2>/dev/null
  done
  return 0
}

prod_branch() {
  local b=""
  if command -v yq >/dev/null; then
    for f in "$project/hdf/org-profile.yml" "$project/hdf/profile.yml"; do
      [ -f "$f" ] && b=$(yq -r '.repository.branches.prod // ""' "$f" 2>/dev/null || true)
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

# rel_path PATH prints PATH relative to the project, or fails for a path with a
# ".." part (it could leave the folder it names).
rel_path() {
  case "/$1/" in */../*) return 1 ;; esac
  local p="${1#"$project"/}"
  printf '%s\n' "${p#./}"
}

# maintainer_path PATH: HDF infrastructure the maintainer may write.
maintainer_path() {
  local p
  p=$(rel_path "$1") || return 1
  case "$p" in
    /*) return 1 ;;
    criteria/* | tests/* | hdf/* | .github/* | .gitlab/* | .gitlab-ci.yml | .devcontainer/* | CODEOWNERS) return 0 ;;
    */*) return 1 ;;
    *.md) return 0 ;;
  esac
  return 1
}

# custodian_path PATH: verification files and the project profile.
custodian_path() {
  local p
  p=$(rel_path "$1") || return 1
  case "$p" in criteria/* | tests/* | hdf/profile.yml) return 0 ;; esac
  return 1
}

# scratch_path PATH: outside the project, in Claude's memory or a temporary
# folder (the session scratchpad is under /tmp or $TMPDIR).
scratch_path() {
  case "/$1/" in */../*) return 1 ;; esac
  case "$1" in "$project" | "$project"/*) return 1 ;; esac
  case "$1" in
    "$HOME"/.claude/projects/*/memory/*) return 0 ;;
    /tmp/* | /private/tmp/*) return 0 ;;
  esac
  if [ -n "${TMPDIR:-}" ]; then
    case "$1" in "${TMPDIR%/}"/* | /private"${TMPDIR%/}"/*) return 0 ;; esac
  fi
  return 1
}

# role_file_path PATH: the role files, written only by `hdf role use`.
role_file_path() {
  case "$1" in "$roles_dir"/* | */.config/hdf/roles/*) return 0 ;; esac
  return 1
}

protected_path() { # protected_path PATH
  local p="${1#"$project"/}"
  p="${p#./}"
  case "$p" in
    criteria/* | tests/* | hdf/* | .github/* | .gitlab/* | .gitlab-ci.yml | .claude/* | .devcontainer/* | CODEOWNERS) return 0 ;;
  esac
  return 1
}

# commands: the git, gh, glab and file commands in the Bash command, one per
# line in a common form, and the branches it pushes to. See commands.awk.
commands=""
if [ "$tool" = "Bash" ]; then
  cwd=$(field .cwd)
  commands=$(LC_ALL=C awk -v dir="${cwd:-$project}" -f "$(dirname "${BASH_SOURCE[0]}")/commands.awk" <<<"$cmd") \
    || decide deny "the guard cannot read this command: split it into simpler commands"
fi
# runs REGEX: one of the commands matches (each one starts its line).
runs() { grep -Eq "$1" <<<"$commands"; }

# pushed_branches prints each branch the command pushes to.
pushed_branches() {
  local line at name from
  while IFS= read -r line; do
    case "$line" in
      "@push "*) echo "${line#@push }" ;;
      "@push-current "*)
        line="${line#@push-current }"; at="${line%%$'\t'*}"; name="${line#*$'\t'}"
        from="${name#*$'\t'}"; name="${name%%$'\t'*}"
        # A switch in another repository says nothing about this one.
        if [ -n "$name" ] && [ "$from" != "$at" ] \
           && [ "$(git -C "$from" rev-parse --show-toplevel 2>/dev/null)" != "$(git -C "$at" rev-parse --show-toplevel 2>/dev/null)" ]; then
          name=""
        fi
        case "$name" in
          "?"*)
            name="${name#?}"
            if [ -e "$at/$name" ] && ! git -C "$at" show-ref --verify --quiet "refs/heads/$name" 2>/dev/null; then name=""; fi ;;
        esac
        if [ -n "$name" ]; then echo "$name"
        elif [ -n "$at" ]; then git -C "$at" symbolic-ref --quiet --short HEAD 2>/dev/null || true; fi ;;
    esac
  done < <(grep '^@push' <<<"$commands" | sort -u)
}

# shell_text prints the command with the text the shell does not run taken
# out: single-quoted strings, double-quoted strings without $( or a backtick,
# and here-document bodies (unquoted ones keep lines with $( or a backtick).
# A command that runs text as shell (sh -c, bash, eval, source, ssh, su -c) is
# printed whole, since there quoted text is code. exec, env, xargs and sudo run a
# command, not text: with a shell after them, the shell's name matches.
shell_text() {
  if grep -Eq '(^|[[:space:];&|(])(sh|bash|zsh|dash|ksh|fish|eval|source|\.|ssh|su)([[:space:]]|$)' <<<"$cmd"; then
    printf '%s\n' "$cmd"
    return
  fi
  awk '
    BEGIN { st = "n"; hd = "" }
    {
      line = $0
      if (hd != "") {
        t = line
        if (hdash) sub(/^\t+/, "", t)
        if (t == hd) { hd = ""; print ""; next }
        if (keep && (index(line, "$(") || index(line, "`"))) print line; else print ""
        next
      }
      out = ""; n = length(line); i = 1
      while (i <= n) {
        c = substr(line, i, 1)
        if (st == "s") { if (c == "\047") { st = "n"; out = out "\047\047" }; i++; continue }
        if (st == "d") {
          if (c == "\\") { buf = buf substr(line, i, 2); i += 2; continue }
          if (c == "\"") {
            st = "n"
            if (index(buf, "$(") || index(buf, "`")) out = out "\"" buf "\""; else out = out "\"\""
            i++; continue
          }
          buf = buf c; i++; continue
        }
        if (c == "\\") { out = out substr(line, i, 2); i += 2; continue }
        if (c == "\047") { st = "s"; i++; continue }
        if (c == "\"") { st = "d"; buf = ""; i++; continue }
        if (substr(line, i, 2) == "<<" && substr(line, i, 3) != "<<<") {
          j = i + 2; dash = 0
          if (substr(line, j, 1) == "-") { dash = 1; j++ }
          while (substr(line, j, 1) ~ /[ \t]/) j++
          q = substr(line, j, 1); word = ""; quoted = 0
          if (q == "\047" || q == "\"") {
            quoted = 1; j++
            k = index(substr(line, j), q)
            if (k == 0) { out = out substr(line, i); i = n + 1; continue }
            word = substr(line, j, k - 1); j += k
          } else {
            while (j <= n && substr(line, j, 1) ~ /[A-Za-z0-9_]/) { word = word substr(line, j, 1); j++ }
          }
          if (word != "") { hd = word; hdash = dash; keep = !quoted }
          out = out "<<"
          i = j; continue
        }
        out = out c; i++
      }
      if (st == "d") buf = buf "\n"
      print out
    }
    END { if (st == "d" && (index(buf, "$(") || index(buf, "`"))) print "\"" buf }
  ' <<<"$cmd"
}

# plain_writes prints the shell text without redirections that write nothing
# or write to a scratch path (see scratch_path).
plain_writes() {
  local text
  text=$(shell_text | sed -E 's/[0-9]*>&[0-9-]//g; s/[0-9]*>>?[[:space:]]*\/dev\/null//g')
  # A project inside a temporary folder: a redirection there may write it.
  case "$project" in /tmp | /tmp/* | /private/tmp | /private/tmp/*) printf '%s\n' "$text"; return ;; esac
  if [ -n "${TMPDIR:-}" ]; then
    case "$project" in "${TMPDIR%/}" | "${TMPDIR%/}"/* | /private"${TMPDIR%/}"/*) printf '%s\n' "$text"; return ;; esac
  fi
  case "$text" in *..*) printf '%s\n' "$text"; return ;; esac
  # shellcheck disable=SC2016 # $TMPDIR is matched as text in the command
  local tmp_re='/tmp/|/private/tmp/|\$TMPDIR/|\$\{TMPDIR\}/'
  if [ -n "${TMPDIR:-}" ]; then tmp_re="$tmp_re|$(ere_escape "${TMPDIR%/}")/"; fi
  sed -E "s#[0-9]*>>?[[:space:]]*\"?($tmp_re)[^[:space:];&|\"]*\"?##g" <<<"$text"
}

# Shell writes, reused by the Generator (protected paths) and the specialist (any path).
writes='(>|[[:space:]]tee[[:space:]]|sed[[:space:]]+-i|(^|[[:space:];&|])(cp|mv|rm|truncate|chmod|ln|install)[[:space:]]|git[[:space:]]+(rm|mv|checkout|restore)[[:space:]])'
# The same for the lines of $commands, which have no redirections.
command_writes='^(tee|cp|mv|rm|truncate|chmod|ln|install|git (checkout|restore)|dd .*of=|g?sed (.* )?(-[a-zA-Z]*i|--in-place))'

# --- Rules for every session -------------------------------------------------
case "$tool" in
  Edit | Write | NotebookEdit)
    if role_file_path "$file"; then
      decide deny "only a person switches roles, with 'hdf role use' in their own terminal; no session writes a role file (rule 19)"
    fi ;;
esac
if [ "$tool" = "Bash" ]; then
  if grep -Eq '(^|[[:space:];&|(])hdf[[:space:]]+role[[:space:]]+use([[:space:]]|$)' <<<"$cmd" \
     || grep -Eq 'hdf/roles(/|[[:space:]"'"'"']|$)' <<<"$cmd"; then
    decide deny "only a person switches roles, with 'hdf role use' in their own terminal; no session writes a role file (rule 19)"
  fi
  if runs '^@push-force$'; then decide deny "force push is not allowed (rule 5)"; fi
  if runs '^@push-all$'; then
    decide deny "a push of every branch includes the production branch: name the work branch (rules 4 and 5)"
  fi
  prod=$(prod_branch)
  pushed=$(pushed_branches)
  # Requests through gh api that write.
  api_writes=$(grep -E '^gh api ' <<<"$commands" | grep -E -- ' ((-X|--method)[= ]?(POST|PUT|PATCH|DELETE)|-[fF]|--field|--raw-field|--input)' \
    | grep -Ev -- ' (-X|--method)[= ]?GET( |$)' || true)
  while IFS= read -r b; do
    [ -z "$b" ] && continue
    if grep -Fxq -- "$b" <<<"$pushed"; then
      if [ "$b" = "$prod" ]; then
        decide deny "push to the production branch '$b' is not allowed (rules 4 and 5)"
      fi
      decide deny "push to '$b' is not allowed: it deploys automatically to production (rules 4 and 5)"
    fi
    b_re=$(ere_escape "$b")
    if grep -Eq "git/refs/heads/$b_re([ ?]|$)" <<<"$api_writes" \
       || grep -E '/contents/' <<<"$api_writes" | grep -Eq -- "( |=|-[fF])branch=(refs/heads/)?$b_re( |$)"; then
      decide deny "a write to '$b' through the API is a direct push to it (rules 4 and 5)"
    fi
  done < <(printf '%s\n' "$prod"; profile_list '.repository.branches.auto_deploy')
  if grep -E '/contents/' <<<"$api_writes" | grep -Eqv -- '( |=|-[fF])branch='; then
    decide deny "a file written through the API without a branch goes to the default branch: name a work branch (rules 4 and 5)"
  fi

  merges="the protected mechanism merges after the specialist's approval outside this session"
  approves="an agent never approves; the specialist approves personally in the protected control, outside the work session (rule 6)"
  if runs '^gh pr merge( .*)? --admin([= ]|$)' \
     || grep -E '^gh pr merge( |$)' <<<"$commands" | grep -Eqv -- ' --(auto|disable-auto)( |$)'; then
    decide deny "$merges; use 'gh pr merge --auto' (rule 7)"
  fi
  if runs '^gh api .*(pulls/[^/ ]+/merge|repos/([^/ ]+/)?[^/ ]+/merges)([ ?]|$)'; then decide deny "$merges (rule 7)"; fi
  if runs '^gh pr review( .*)? (--approve|-[bcrF]*a[a-zA-Z]*)([= ]|$)'; then
    decide deny "$approves"
  fi
  if runs '^gh api .*pulls/[^/ ]+/reviews' && runs '^gh api .*(event[^A-Za-z]*APPROVE|event=@| --input([= ]|$))'; then
    decide deny "$approves. A review sent with --input cannot be checked: use 'gh pr review --comment'"
  fi
  if runs '^gh api .*/pending_deployments' && runs '^gh api .*(state[^A-Za-z]*approved|state=@| --input([= ]|$))'; then
    decide deny "$approves"
  fi

  # GitLab (glab), whatever the profile's forge: a session may have glab even
  # when the profile names another forge. No auto-merge exception here: the
  # protected mechanism is configured in the forge, outside the session.
  if runs '^glab mr (merge|accept)( |$)' || runs '^glab api .*merge_requests/[^/ ]+/merge([ ?]|$)'; then
    decide deny "$merges (rule 7)"
  fi
  if runs '^glab mr approve( |$)' || runs '^glab api .*merge_requests/[^/ ]+/approve([ ?]|$)'; then
    decide deny "$approves"
  fi

  # GraphQL: the query must be in the command, or the guard cannot read it.
  if runs '^(gh|glab) api .*graphql'; then
    if runs 'mergePullRequest|enqueuePullRequest|mergeRequestAccept|mergeBranch'; then decide deny "$merges (rule 7)"; fi
    if runs '(addPullRequestReview|submitPullRequestReview).*APPROVE|APPROVE.*(addPullRequestReview|submitPullRequestReview)|mergeRequestApprove'; then
      decide deny "$approves"
    fi
    if runs 'createCommitOnBranch|updateRefs?[^A-Za-z]'; then
      decide deny "change a branch with 'git push' to a work branch, not through GraphQL (rule 5)"
    fi
    if runs '^(gh|glab) api .*( --input([= ]|$)|query=@)' || runs $'query=\003'; then
      decide deny "a GraphQL query read from a file cannot be checked: write the query in the command (rules 6 and 7)"
    fi
  fi
fi

# --- Specialist session: read-only for code and infrastructure (DEC-104) --------
if [ "$role" = "specialist" ]; then
  reason="the specialist's session is read-only for code and infrastructure; writes go through agents in the isolated environment (rule 19, DEC-104)"
  case "$tool" in
    Edit | Write | NotebookEdit)
      if scratch_path "$file"; then exit 0; fi
      decide deny "$reason" ;;
  esac
  if [ "$tool" = "Bash" ]; then
    # Quoted text, redirections that write nothing and redirections to a
    # scratch path do not count as writes.
    plain=$(plain_writes)
    gh_write='(^|[[:space:];&|(])gh[[:space:]]+(pr[[:space:]]+(create|merge)|workflow[[:space:]]+run)([[:space:]]|$)'
    gh_api_write='(^|[[:space:];&|(])gh[[:space:]]+api[[:space:]].*(-X|--method)[=[:space:]]*(POST|PUT|PATCH|DELETE)'
    gh_api_fields='(^|[[:space:];&|(])gh[[:space:]]+api[[:space:]].*[[:space:]](-f|-F|--field|--raw-field|--input)([=[:space:]]|$)'
    gh_api_get='(-X|--method)[=[:space:]]*GET'
    glab_write='(^|[[:space:];&|(])glab[[:space:]]+(mr[[:space:]]+(create|merge|approve)|ci[[:space:]]+(run|retry|trigger))([[:space:]]|$)'
    glab_api_write='(^|[[:space:];&|(])glab[[:space:]]+api[[:space:]].*(-X|--method)[=[:space:]]*(POST|PUT|PATCH|DELETE)'
    glab_api_fields='(^|[[:space:];&|(])glab[[:space:]]+api[[:space:]].*[[:space:]](-f|-F|--field|--raw-field|--input)([=[:space:]]|$)'
    git_write='(^|[[:space:];&|(])git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+(commit|push)([[:space:]]|$)'
    if grep -Eq "$writes" <<<"$plain" || runs "$command_writes|^git (rm|mv)" || grep -Eq "$git_write" <<<"$commands" \
       || grep -Eq "$gh_write" <<<"$commands" || grep -Eq "$gh_api_write" <<<"$commands" \
       || { grep -Eq "$gh_api_fields" <<<"$commands" && ! grep -Eq "$gh_api_get" <<<"$commands"; } \
       || grep -Eq "$glab_write" <<<"$commands" || grep -Eq "$glab_api_write" <<<"$commands" \
       || { grep -Eq "$glab_api_fields" <<<"$commands" && ! grep -Eq "$gh_api_get" <<<"$commands"; }; then
      decide deny "$reason"
    fi
  fi
fi

# --- Maintainer and custodian: a closed list of paths (rules 2, 19 and 38) --------
# Maintainer: a person switched it on with `hdf role use maintainer`. It writes
# HDF paths and root *.md files. Custodian: an agent that writes the protected
# verification files and the project profile. Both commit, push and open pull
# requests on work branches, never application code. The rules for every session
# still apply: no merge without --auto, no --admin, no approval, no force push.
if [ "$role" = "maintainer" ] || [ "$role" = "custodian" ]; then
  if [ "$role" = "maintainer" ]; then
    owned_path() { maintainer_path "$1"; }
    reason="the maintainer exception covers HDF infrastructure only (criteria/, tests/, hdf/, .github/, .gitlab/, .devcontainer/, CODEOWNERS, root *.md), never application code (rule 19)"
  else
    owned_path() { [ -n "$environment_id" ] && custodian_path "$1"; }
    reason="the custodian writes only criteria/, tests/ and hdf/profile.yml, and only in an isolated environment (HDF_ENVIRONMENT_ID) (rule 2)"
  fi
  case "$tool" in
    Edit | Write | NotebookEdit)
      if owned_path "$file" || scratch_path "$file"; then exit 0; fi
      decide deny "$reason" ;;
  esac
  if [ "$tool" = "Bash" ]; then
    # Pushes to a QA branch: explicit in the command, or the current branch.
    qa=$(printf '%s\n' "$prod"; profile_list '.repository.branches.auto_deploy'; profile_list '.repository.branches.qa')
    while IFS= read -r t; do
      [ -z "$t" ] && continue
      while IFS= read -r b; do
        [ -z "$b" ] && continue
        # shellcheck disable=SC2053 # profile branches may be glob patterns
        if [[ "$t" == $b ]]; then
          decide deny "the $role pushes to work branches, not to the QA branch '$t' (rules 4 and 19)"
        fi
      done <<<"$qa"
    done <<<"$pushed"

    # git rm / git mv only on HDF paths.
    while IFS= read -r seg; do
      [ -z "$seg" ] && continue
      seg="${seg#git }"
      read -ra words <<<"${seg#* }"
      for w in ${words[@]+"${words[@]}"}; do
        case "$w" in -*) continue ;; esac
        owned_path "$w" || decide deny "$reason"
      done
    done < <(grep -E '^git (rm|mv) ' <<<"$commands" || true)

    # A commit takes only HDF paths: every change in the tree must be one.
    if runs '^git commit( |$)'; then
      prefix=$(git -C "$project" rev-parse --show-prefix 2>/dev/null || true)
      while IFS= read -r line; do
        [ -z "$line" ] && continue
        # Paths are relative to the repository root; the project may be a subfolder.
        f="${line:3}"; f="${f##* -> }"; f="${f#\"}"; f="${f%\"}"
        case "$f" in "$prefix"*) f="${f#"$prefix"}" ;; *) f="/$f" ;; esac
        if ! owned_path "$f"; then
          decide deny "the tree has a change the $role cannot commit ($f): $reason"
        fi
      done < <(git -C "$project" status --porcelain --untracked-files=all 2>/dev/null || true)
    fi

    plain=$(plain_writes | sed -E 's/(^|[[:space:];&|(])git[[:space:]]+(rm|mv)[[:space:]][^;&|)]*/\1/g')
    gh_write='(^|[[:space:];&|(])gh[[:space:]]+(workflow[[:space:]]+run)([[:space:]]|$)'
    gh_api_write='(^|[[:space:];&|(])gh[[:space:]]+api[[:space:]].*(-X|--method)[=[:space:]]*(POST|PUT|PATCH|DELETE)'
    glab_write='(^|[[:space:];&|(])glab[[:space:]]+(ci[[:space:]]+(run|retry|trigger))([[:space:]]|$)'
    glab_api_write='(^|[[:space:];&|(])glab[[:space:]]+api[[:space:]].*(-X|--method)[=[:space:]]*(POST|PUT|PATCH|DELETE)'
    if grep -Eq "$writes" <<<"$plain" || runs "$command_writes"; then
      decide deny "$reason; edit HDF files with the Edit and Write tools, which the guard checks by path, and change branches with git switch"
    fi
    if grep -Eq "$gh_write" <<<"$commands" || grep -Eq "$gh_api_write" <<<"$commands" \
       || grep -Eq "$glab_write" <<<"$commands" || grep -Eq "$glab_api_write" <<<"$commands"; then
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
      if { grep -Eq "$writes" <<<"$cmd" && grep -Eq "$paths" <<<"$cmd"; } \
         || grep -E "$command_writes|^git (rm|mv)" <<<"$commands" | grep -Eq "$paths"; then
        decide deny "this command may change a protected path; the Generator cannot do that (rule 2)"
      fi ;;
  esac
fi

exit 0
