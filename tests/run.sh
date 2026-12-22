#!/usr/bin/env bash
# Tests for the guard hook, the profile check and the GitHub audit. Needs: bash, jq, yq v4.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GUARD="$ROOT/scripts/guard.sh"
CHECK="$ROOT/scripts/check-profile.sh"
FIX="$ROOT/tests/fixtures"
failures=0
indent() { sed 's/^/      /'; }

# Role files live in a temporary HDF_CONFIG_DIR, written as `hdf role use` does.
HDF_CONFIG_DIR=$(mktemp -d)
export HDF_CONFIG_DIR
trap 'rm -rf "$HDF_CONFIG_DIR"' EXIT
mkdir -p "$HDF_CONFIG_DIR/roles"
# in_hours N prints the time N hours from now.
in_hours() { jq -nr --argjson h "$1" 'now + $h * 3600 | floor | todate'; }
# role_file NAME PROJECT EXPIRES [MODE]
role_file() {
  local f="$HDF_CONFIG_DIR/roles/$1.json"
  jq -n --arg p "$2" --arg e "$3" \
    '{role: "maintainer", project: $p, reason: "fix the CI workflow", by: "a person", expires_at: $e, environment_id: "env-1"}' >"$f"
  chmod "${4:-600}" "$f"
}

# guard EXPECTED ROLE TOOL KEY VALUE: KEY is command or file_path.
# GUARD_PROJECT sets the project directory (default /work, no profile).
# GUARD_ENV_ROLE sets HDF_AGENT_ROLE and GUARD_ENV_ID HDF_ENVIRONMENT_ID (default empty).
guard() {
  local expected="$1" role="$2" tool="$3" key="$4" value="$5" input got project="${GUARD_PROJECT:-/work}"
  input=$(jq -n --arg r "$role" --arg t "$tool" --arg k "$key" --arg v "$value" --arg c "$project" \
    '{agent_type: $r, tool_name: $t, tool_input: {($k): $v}, cwd: $c}')
  got=$(CLAUDE_PROJECT_DIR="$project" HDF_AGENT_ROLE="${GUARD_ENV_ROLE:-}" HDF_ENVIRONMENT_ID="${GUARD_ENV_ID:-}" "$GUARD" <<<"$input" | jq -r '.hookSpecificOutput.permissionDecision // "none"' 2>/dev/null)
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
guard deny  ""              Bash command "git push origin HEAD:refs/heads/main"
guard none  ""              Bash command "git push origin feature/main"
guard none  ""              Bash command "git push -u origin feature/x && gh pr create --base main --fill"
guard deny  ""              Bash command "git commit -m x && git push origin main"
guard none  ""              Bash command "git push origin feature/x; git log -f main"
guard none  ""              Edit file_path "/work/criteria/seo.md"

# Every session: merge and approval (rules 6 and 7).
guard deny  ""              Bash command "gh pr merge 12 --squash"
guard deny  ""              Bash command "gh pr merge 12 --auto --admin"
guard deny  ""              Bash command "gh pr merge 12 --auto --squash && gh pr merge 13"
guard deny  ""              Bash command "gh api -X PUT repos/o/r/pulls/12/merge"
guard none  ""              Bash command "gh pr merge 12 --auto --squash"
guard none  ""              Bash command "gh pr merge --disable-auto 12"
guard deny  ""              Bash command "gh pr review 12 --approve"
guard deny  ""              Bash command "gh pr review 12 -a -b ok"
guard deny  "hdf:evaluator" Bash command "gh pr review 12 --approve"
guard deny  ""              Bash command "gh api repos/o/r/pulls/12/reviews -f event=APPROVE"
guard none  ""              Bash command "gh pr review 12 --comment -b 'see line 4'"
guard none  ""              Bash command "gh pr create --base main --head feature/x"

# Every session: other forms of the same commands (rules 4 to 7).
guard deny  ""              Bash command "gh -R o/r pr merge 12"
guard deny  ""              Bash command "gh pr --repo=o/r merge 12 --squash"
guard deny  ""              Bash command "/opt/homebrew/bin/gh pr merge 12"
guard deny  ""              Bash command "gh 'pr' \"merge\" 12"
guard deny  ""              Bash command $'gh pr \\\n  merge 12'
guard deny  ""              Bash command "gh pr merge 12 --body \"--auto\""
guard none  ""              Bash command "gh -R o/r pr merge 12 --auto --squash"
guard deny  ""              Bash command "gh pr -R o/r review 1 --approve"
guard deny  ""              Bash command "gh pr review 1 -ab ok"
guard none  ""              Bash command "gh -R o/r pr review 1 --comment -b 'see line 4'"
guard none  ""              Bash command "gh -R o/r pr view 12"
guard deny  ""              Bash command "gh api repos/o/r/pulls/12/reviews --input review.json"
guard deny  ""              Bash command "gh api -f 'event=APPROVE' repos/o/r/pulls/12/reviews"
guard none  ""              Bash command "gh api repos/o/r/pulls/12/reviews"
guard deny  ""              Bash command "gh api -X PUT \"repos/o/r/pulls/12/merge\""
guard deny  ""              Bash command "gh api repos/o/r/merges -f base=main -f head=x"
guard deny  ""              Bash command "gh api -X PATCH repos/o/r/git/refs/heads/main -f sha=abc"
guard none  ""              Bash command "gh api repos/o/r/git/refs/heads/main"
guard deny  ""              Bash command $'gh api graphql -f query=\'\nmutation { mergePullRequest(input: {pullRequestId: "x"}) { clientMutationId } }\''
guard deny  ""              Bash command "gh api graphql -f query='mutation { addPullRequestReview(input: {pullRequestId: \"x\", event: APPROVE}) { clientMutationId } }'"
guard deny  ""              Bash command "gh api graphql --input q.json"
guard none  ""              Bash command "gh api graphql -f query='query { viewer { login } }'"
guard deny  ""              Bash command "glab -R g/r mr merge 5"
guard deny  ""              Bash command "glab mr accept 5"
guard deny  ""              Bash command "git push origin 'main'"
guard deny  ""              Bash command "git -c a=b push origin main"
guard deny  ""              Bash command "git --no-pager -C /work -c a=b push origin main"
guard deny  ""              Bash command "git --git-dir=/work/.git push origin main"
guard deny  ""              Bash command "/usr/bin/git push origin main"
guard deny  ""              Bash command "git push --all"
guard deny  ""              Bash command "git push --mirror origin"
guard deny  ""              Bash command "git push origin 'refs/heads/*:refs/heads/*'"
guard deny  ""              Bash command "git push origin +feature/x"
guard deny  ""              Bash command "git push -uf origin feature/x"
guard none  ""              Bash command "git -c a=b push -u origin feature/x"
guard none  ""              Bash command "git push --follow-tags origin feature/x"
guard none  ""              Bash command "git commit -m 'describe push --all'"
# A push with no branch pushes the current one.
repo=$(mktemp -d)
git -C "$repo" init -q -b main
GUARD_PROJECT="$repo"
guard deny  ""              Bash command "git push"
guard deny  ""              Bash command "git push -u origin HEAD"
guard deny  ""              Bash command "git push origin 2>&1"
guard deny  ""              Bash command "git push -o ci.skip origin"
guard none  ""              Bash command "git commit -m 'docs: explain git push'"
guard none  ""              Bash command "git switch -c feature/z && git push -u origin HEAD"
guard none  ""              Bash command "git push --tags"
guard deny  ""              Bash command "git push origin \"\$(git branch --show-current)\""
guard deny  ""              Bash command "(cd /tmp && git fetch); git push"
mkdir -p "$repo/src" && touch "$repo/src/a.go"
guard deny  ""              Bash command "git checkout src/a.go && git push"
guard none  ""              Bash command "git switch -c feature/x && cd src && git add . && git push -u origin HEAD"
guard none  ""              Bash command "git checkout -b feature/x && cd src && npm ci && cd .. && git push -u origin HEAD"
guard none  ""              Bash command "gh pr checkout 12 && git push"
guard none  ""              Bash command "gh -R o/r pr checkout 12 && git push"
guard none  ""              Bash command "git fetch && git checkout feature/remote && git commit -am x && git push"
guard none  ""              Bash command "git checkout -t origin/feature/r && git push"
guard deny  ""              Bash command "git checkout -t origin/main && git push"
guard none  ""              Bash command "git branch -m feature/q && git push -u origin HEAD"
guard none  ""              Bash command "git checkout --orphan gh-pages && git push -u origin HEAD"
guard deny  ""              Bash command "git switch -c feature/x && git switch main && git push"
guard deny  ""              Bash command "git checkout feature/x -- a.go && git push"
other=$(mktemp -d)
git -C "$other" init -q -b feature/y
guard none  ""              Bash command "git -C $other push"
guard none  ""              Bash command "cd $other && git push"
guard deny  ""              Bash command "cd $other && git -C $repo push"
guard deny  ""              Bash command "cd $other && git switch -c feature/w && cd $repo && git push"
rm -rf "$other"
guard none  ""              Bash command "git push origin feature/x"
git -C "$repo" symbolic-ref HEAD refs/heads/feature/x
guard none  ""              Bash command "git push"
guard none  ""              Bash command "git push -u origin HEAD"
guard none  ""              Bash command "git checkout main -- src/a.go && git push"
unset GUARD_PROJECT
rm -rf "$repo"
guard deny  "hdf:specialist" Bash command "sed -E -i s/a/b/ src/a.go"
guard deny  "hdf:specialist" Bash command "dd if=/tmp/x of=src/a.go"
guard deny  "hdf:specialist" Bash command "git -c a=b commit -m x"
guard deny  "hdf:specialist" Bash command "gh -R o/r pr create --fill"
guard none  "hdf:specialist" Bash command "sed -n 1,20p src/a-i.go"
guard deny  "hdf:specialist" Bash command "/usr/bin/sed -i s/a/b/ src/a.go"
guard deny  "hdf:specialist" Bash command "/bin/rm src/a.go"
guard deny  "hdf:specialist" Bash command "sudo -u app /bin/rm src/a.go"
guard none  "hdf:specialist" Bash command "ls /usr/bin/install"
guard none  "hdf:specialist" Bash command "cat docs/install"
guard deny  "hdf:specialist" Bash command "git -C /work checkout -- src/a.go"
guard deny  "hdf:generator" Bash command "git -C . checkout x -- tests/run.sh"
guard deny  "hdf:generator" Bash command "gsed -i s/a/b/ tests/run.sh"
guard deny  "hdf:generator" Bash command "sed -E -i s/a/b/ tests/run.sh"
guard deny  "hdf:generator" Bash command "dd if=/dev/null of=criteria/seo.md"

guard deny  ""              Bash command "gh pr merge 5 --body= --admin --auto"
guard deny  ""              Bash command "gh pr merge 5 --body \"x --auto y\""
guard deny  ""              Bash command "gh api -X PUT \"repos/o/r/pulls/\$N/merge\""
guard deny  ""              Bash command "gh api -X PUT repos/o/r/contents/a.md -f branch=main -f message=x -f content=eA=="
guard deny  ""              Bash command "gh api -X PUT repos/o/r/contents/a.md -f message=x -f content=eA=="
guard none  ""              Bash command "gh api -X PUT repos/o/r/contents/a.md -f branch=feature/x -f message=x -f content=eA=="
guard none  ""              Bash command "gh api repos/o/r/contents/a.md"
guard deny  ""              Bash command "gh api repos/o/r/actions/runs/1/pending_deployments -f state=approved"
guard deny  ""              Bash command "gh api graphql -f query='mutation { createCommitOnBranch(input: {}) { clientMutationId } }'"
guard deny  ""              Bash command "glab api -X PUT \"projects/1/merge_requests/\$IID/merge\""
guard deny  ""              Bash command "glab api -X POST projects/1/merge_requests/\$IID/approve"
guard deny  ""              Bash command "(git push origin main)"
guard deny  ""              Bash command "git push origin main>/dev/null"
guard deny  ""              Bash command "git push origin heads/main 2>&1 | tail -3"
guard deny  ""              Bash command "git -C \"/my repo\" push origin main"
guard deny  ""              Bash command "git -c user.name=\"A B\" push origin main"
guard deny  ""              Bash command "git subtree push --prefix=x origin main"
guard deny  ""              Bash command "bash -c 'git push origin \"main\"'"
guard deny  ""              Bash command "python3 -c 'import os; os.system(\"git push origin main\")'"
guard deny  ""              Bash command "echo \"\$(git push origin main)\""
guard deny  ""              Bash command $'sh <<\'EOF\'\ngit push origin main\nEOF'
guard deny  ""              Bash command "sudo -u git git push origin main"
guard deny  ""              Bash command $'((x=1<<2))\ngit push origin main'
guard deny  ""              Bash command $'x=$((1<<2))\ngit push origin main'
guard deny  ""              Bash command "echo \"\$(case x in x) git push origin main;; esac)\""
guard deny  ""              Bash command $'cat <<\'EOF\' | sh\ngit push origin main\nEOF'
guard deny  ""              Bash command $'cat <<\'EOF\' |\ngit push origin main\nEOF\nsh'
guard deny  ""              Bash command $'cat > /tmp/x.sh <<\'EOF\'\ngit push origin main\nEOF\nbash /tmp/x.sh'
guard none  ""              Bash command "gh api repos/o/r/contents/docs/merges"
guard deny  ""              Bash command "find . -name x -exec git push origin main \\;"
guard deny  ""              Bash command "for r in a b; do git push origin main; done"
guard deny  ""              Bash command "gh api -X POST \"repos/\$REPO/merges\" -f base=main -f head=x"
guard deny  ""              Bash command "gh api -f branch=main -X PUT repos/o/r/contents/a.md -f message=x"
guard deny  ""              Bash command "gh api repos/o/r/git/refs/heads/main -fsha=abc"
guard deny  ""              Bash command "gh api graphql -f query=\"\$(cat q.graphql)\""
quotes=$(printf "'a b' %.0s" $(seq 1 250))
guard deny  ""              Bash command "bash x $quotes; bash -c 'git push origin main'"
# Text that names these commands is not a command.
guard none  ""              Bash command "bash tests/run.sh && git commit -m 'guard: deny git push --all'"
guard none  ""              Bash command "git commit -m \"guard: deny git push --mirror and gh pr merge\""
guard none  ""              Bash command $'git commit -m "$(cat <<\'EOF\'\ndocs: it\'s "git push --all"\n\ngit push origin main\ngh api graphql -f query=mergePullRequest\nEOF\n)"'
guard none  ""              Bash command $'gh pr create --title x --body-file - <<\'EOF\'\nRun `gh pr merge 5` or git push origin main.\nEOF'
guard none  ""              Bash command "git log --grep='git push origin main' # don't push"
guard deny  ""              Bash command $'git commit -m "$(cat <<\'EOF\'\ntext\nEOF\n)" && git push origin main'

# Every session: auto-deploy branches from the profile (rule 4).
GUARD_PROJECT="$FIX/auto-deploy"
guard deny  ""              Bash command "git push origin release"
guard deny  ""              Bash command "git push origin HEAD:deploy.prod"
guard deny  ""              Bash command "git push origin main"
guard none  ""              Bash command "git push origin deploy-prod"
guard none  ""              Bash command "git push origin feature/release-notes"
unset GUARD_PROJECT

# Every session, GitLab: merge and approval through glab (rules 6 and 7), and
# the repository block of the profile (forge gitlab, production branch trunk).
guard deny  ""              Bash command "glab mr merge 5"
guard deny  ""              Bash command "glab mr merge 5 --auto-merge"
guard deny  ""              Bash command "glab mr approve 5"
guard deny  "hdf:generator" Bash command "glab mr create --fill && glab mr approve 5"
guard deny  ""              Bash command "glab api -X POST projects/1/merge_requests/5/merge"
guard deny  ""              Bash command "glab api -X PUT projects/1/merge_requests/5/merge?squash=true"
guard deny  ""              Bash command "glab api -X POST projects/1/merge_requests/5/approve"
guard none  ""              Bash command "glab mr create --fill --target-branch trunk"
guard none  ""              Bash command "glab mr view 5"
GUARD_PROJECT="$FIX/forge-gitlab"
guard deny  ""              Bash command "git push origin trunk"
guard deny  ""              Bash command "git push origin live"
guard deny  ""              Bash command "git push origin edge"
guard none  ""              Bash command "git push origin main"
unset GUARD_PROJECT

# Specialist: read-only for code and infrastructure (rule 19, DEC-104).
guard deny  "hdf:specialist" Edit file_path "/work/src/app.go"
guard deny  "hdf:specialist" Write file_path "/work/notes.md"
guard deny  "hdf:specialist" NotebookEdit file_path "/work/a.ipynb"
guard deny  "hdf:specialist" Bash command "echo x > src/a.go"
guard deny  "hdf:specialist" Bash command "sed -i s/a/b/ src/a.go"
guard deny  "hdf:specialist" Bash command "git commit -m fix"
guard deny  "hdf:specialist" Bash command "git push origin feature/x"
guard deny  "hdf:specialist" Bash command "gh pr create --fill"
guard deny  "hdf:specialist" Bash command "gh workflow run deploy.yml"
guard deny  "hdf:specialist" Bash command "gh api -X DELETE repos/o/r/git/refs/heads/x"
guard deny  "hdf:specialist" Bash command "gh api repos/o/r/issues -f title=x"
guard none  "hdf:specialist" Bash command "git log --oneline"
guard none  "hdf:specialist" Bash command "gh pr diff 12"
guard none  "hdf:specialist" Bash command "grep -rn TODO src 2>/dev/null"
guard none  "hdf:specialist" Bash command "gh api repos/o/r/pulls/12"
guard none  "hdf:specialist" Bash command "gh api -X GET repos/o/r/commits -f per_page=5"
guard deny  "hdf:specialist" Bash command "glab mr create --fill"
guard deny  "hdf:specialist" Bash command "glab ci run"
guard deny  "hdf:specialist" Bash command "glab api -X DELETE projects/1/repository/branches/x"
guard deny  "hdf:specialist" Bash command "glab api projects/1/issues -f title=x"
guard none  "hdf:specialist" Bash command "glab mr diff 5"
guard none  "hdf:specialist" Bash command "glab api projects/1/merge_requests/5"
GUARD_ENV_ROLE=specialist
guard deny  ""              Edit file_path "/work/src/app.go"
guard none  ""              Bash command "cat src/app.go"
unset GUARD_ENV_ROLE

# Specialist: quoted text, here-documents and scratch paths are not writes;
# text the shell runs still is.
GUARD_ENV_ROLE=specialist
guard none  ""              Bash command "docker exec m mongosh db --quiet --eval 'db.x.find().map(r => r.a)'"
guard none  ""              Bash command "jq -r '.[] | \"\(.a) -> \(.b)\"' f.json"
guard none  ""              Bash command "grep -E \"<loc>\" sitemap.xml"
guard none  ""              Bash command $'python3 - <<\'EOF\'\nprint(1 > 0)\nEOF'
guard none  ""              Bash command $'cat <<EOF\na > b\nEOF'
guard deny  ""              Bash command $'cat <<EOF\n$(echo x > f)\nEOF'
guard deny  ""              Bash command $'cat <<EOF > src/a.go\nx\nEOF'
guard deny  ""              Bash command "echo \"\$(echo x > src/a.go)\""
guard deny  ""              Bash command "bash -c 'echo x > src/a.go'"
guard deny  ""              Bash command "docker exec app sh -c 'echo x > src/a.go'"
guard deny  ""              Bash command "sudo bash -c 'echo x > src/a.go'"
guard deny  ""              Bash command $'sh <<\'EOF\'\necho x > src/a.go\nEOF'
guard deny  ""              Bash command "echo 'a' > src/a.go"
guard none  ""              Bash command "curl -s https://example.org > /tmp/claude-501/x.json"
guard none  ""              Bash command "jq . f.json > \"\$TMPDIR/out.json\""
guard deny  ""              Bash command "echo x > /tmp/../work/src/a.go"
guard deny  ""              Bash command "curl -s https://example.org > /tmp/x.json && cp /tmp/x.json src/"
guard none  ""              Write file_path "$HOME/.claude/projects/p/memory/note.md"
guard none  ""              Write file_path "/tmp/claude-501/scratchpad/a.txt"
guard deny  ""              Write file_path "/tmp/../work/src/a.go"
guard deny  ""              Write file_path "$HOME/.claude/settings.json"
unset GUARD_ENV_ROLE

# Every session: only a person switches roles.
guard deny  ""              Write file_path "$HDF_CONFIG_DIR/roles/demo.json"
guard deny  ""              Write file_path "$HOME/.config/hdf/roles/demo.json"
guard deny  "hdf:generator" Bash command "cp x ~/.config/hdf/roles/demo.json"
guard deny  ""              Bash command "python3 -c \"open('/home/a/.config/hdf/roles/demo.json','w').write('{}')\""
guard deny  ""              Bash command "hdf role use maintainer --reason x"
guard none  ""              Bash command "hdf role show"

# Maintainer (exception to rule 19): the role file, read on every call, only in
# a main session with no role or the specialist role.
role_file demo "$FIX/maintainer" "$(in_hours 2)"
role_file demo-expired "$FIX/maintainer-expired" 2000-01-01T00:00:00Z
GUARD_ENV_ID=env-1
GUARD_PROJECT="$FIX/maintainer"
GUARD_ENV_ROLE=specialist
guard none  ""              Edit file_path "$FIX/maintainer/criteria/seo.md"
guard none  ""              Write file_path "$FIX/maintainer/hdf/profile.yml"
guard none  ""              Edit file_path "$FIX/maintainer/.github/workflows/ci.yml"
guard none  ""              Edit file_path "$FIX/maintainer/.devcontainer/allowlist.txt"
guard none  ""              Edit file_path "$FIX/maintainer/CODEOWNERS"
guard none  ""              Edit file_path "$FIX/maintainer/AGENTS.md"
guard deny  ""              Edit file_path "$FIX/maintainer/src/app.go"
guard deny  ""              Edit file_path "$FIX/maintainer/docs/guide.md"
guard deny  ""              Edit file_path "$FIX/maintainer/criteria/../src/app.go"
guard deny  ""              Write file_path "$FIX/maintainer/.hdf/role.json"
guard deny  ""              Bash command "git checkout -b fix/ci"
guard none  ""              Bash command "git switch -c fix/ci"
guard none  ""              Bash command "git push -u origin fix/ci"
guard none  ""              Bash command "gh pr create --base development --fill"
guard none  ""              Bash command "git rm criteria/old.md"
guard deny  ""              Bash command "git rm src/app.go"
guard deny  ""              Bash command "git push origin development"
guard deny  ""              Bash command "git push origin HEAD:qa/client"
guard deny  ""              Bash command "git push origin main"
guard deny  ""              Bash command "git push -f origin fix/ci"
guard deny  ""              Bash command "gh pr merge 5 --auto --admin"
guard deny  ""              Bash command "gh pr merge 5"
guard deny  ""              Bash command "gh pr review 5 --approve"
guard deny  ""              Bash command "echo x > src/app.go"
guard deny  ""              Bash command "hdf role use maintainer --reason more --for 4h"
guard none  ""              Bash command "hdf role clear"
unset GUARD_ENV_ROLE
guard deny  "hdf:generator" Edit file_path "$FIX/maintainer/criteria/seo.md"
GUARD_ENV_ROLE=generator
guard deny  ""              Edit file_path "$FIX/maintainer/criteria/seo.md"
unset GUARD_ENV_ROLE
GUARD_PROJECT="$FIX/maintainer-expired"
GUARD_ENV_ROLE=specialist
guard deny  ""              Edit file_path "$FIX/maintainer-expired/criteria/seo.md"
guard deny  ""              Bash command "git commit -m x"
unset GUARD_PROJECT
# Only in the environment the role file names, for at most max_hours, and in a
# repository the organization allows.
GUARD_PROJECT="$FIX/maintainer"
guard none  ""              Edit file_path "$FIX/maintainer/criteria/seo.md"
GUARD_ENV_ID=env-2
guard deny  ""              Edit file_path "$FIX/maintainer/criteria/seo.md"
GUARD_ENV_ID=""
guard deny  ""              Edit file_path "$FIX/maintainer/criteria/seo.md"
GUARD_ENV_ID=env-1
role_file demo "$FIX/maintainer" "$(in_hours 5)"
guard deny  ""              Edit file_path "$FIX/maintainer/criteria/seo.md"
for change in '.isolation.maintainer.allowed = false' '.isolation.maintainer.repositories = ["group/other"]' \
              'del(.isolation.maintainer.repositories)' 'del(.isolation.maintainer.max_hours)' 'del(.isolation)'; do
  other=$(mktemp -d)
  cp -R "$FIX/maintainer/hdf" "$other/"
  yq -i "$change" "$other/hdf/org-profile.yml"
  role_file demo "$other" "$(in_hours 2)"
  GUARD_PROJECT="$other"
  echo "      org profile: $change"
  guard deny  ""            Edit file_path "$other/criteria/seo.md"
  rm -rf "$other"
done
# The project profile can narrow the role.
for change in '.isolation.maintainer.max_hours = 1' '.isolation.maintainer.repositories = []' '.isolation.maintainer.allowed = false'; do
  other=$(mktemp -d)
  cp -R "$FIX/maintainer/hdf" "$other/"
  yq -i "$change" "$other/hdf/profile.yml"
  role_file demo "$other" "$(in_hours 2)"
  GUARD_PROJECT="$other"
  echo "      project profile: $change"
  guard deny  ""            Edit file_path "$other/criteria/seo.md"
  rm -rf "$other"
done
unset GUARD_PROJECT
# A role file that others can read, or for another checkout, does not count.
GUARD_PROJECT="$FIX/maintainer"
role_file demo "$FIX/maintainer" "$(in_hours 2)" 644
guard deny  ""              Edit file_path "$FIX/maintainer/criteria/seo.md"
role_file demo "/elsewhere/maintainer" "$(in_hours 2)"
guard deny  ""              Edit file_path "$FIX/maintainer/criteria/seo.md"
unset GUARD_PROJECT
# A commit takes only HDF paths: the guard reads the tree's changes.
repo=$(mktemp -d)
cp -R "$FIX/maintainer/hdf" "$repo/"
git -C "$repo" init -q && git -C "$repo" add -A && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm init
role_file demo "$repo" "$(in_hours 2)"
GUARD_PROJECT="$repo"
mkdir -p "$repo/criteria" && echo x >"$repo/criteria/seo.md"
guard none  ""              Bash command "git add -A && git commit -m 'criteria'"
mkdir -p "$repo/src" && echo x >"$repo/src/app.go"
guard deny  ""              Bash command "git add -A && git commit -m 'criteria'"
guard deny  ""              Bash command "echo x > \$TMPDIR/$(basename "$repo")/src/app.go"
unset GUARD_ENV_ROLE GUARD_PROJECT GUARD_ENV_ID
rm -rf "$repo"

# Custodian: only the verification files and the project profile, only in an
# isolated environment (rules 2 and 40).
guard deny  "hdf:custodian" Edit file_path "/work/criteria/seo.md"
guard deny  "hdf:custodian" Bash command "git rm criteria/old.md"
GUARD_ENV_ID=env-1
guard none  "hdf:custodian" Edit file_path "/work/criteria/seo.md"
guard none  "hdf:custodian" Write file_path "tests/run.sh"
guard none  "hdf:custodian" Edit file_path "/work/hdf/profile.yml"
guard none  "hdf:custodian" Bash command "git rm criteria/old.md"
guard none  "hdf:custodian" Bash command "git push -u origin feature/criteria"
guard none  "hdf:custodian" Bash command "gh pr create --fill"
guard deny  "hdf:custodian" Edit file_path "/work/hdf/org-profile.yml"
guard deny  "hdf:custodian" Edit file_path "/work/src/app.go"
guard deny  "hdf:custodian" Edit file_path "/work/criteria/../src/app.go"
guard deny  "hdf:custodian" Edit file_path "/work/.github/workflows/ci.yml"
guard deny  "hdf:custodian" Edit file_path "/work/CODEOWNERS"
guard deny  "hdf:custodian" Edit file_path "/work/CLAUDE.md"
guard deny  "hdf:custodian" Bash command "echo x > criteria/seo.md"
guard deny  "hdf:custodian" Bash command "git rm src/app.go"
guard deny  "hdf:custodian" Bash command "gh workflow run deploy.yml"
guard deny  "hdf:custodian" Bash command "gh pr merge 5"
guard deny  "hdf:custodian" Bash command "gh pr review 5 --approve"
guard deny  "hdf:custodian" Bash command "git push origin main"
guard deny  "hdf:generator" Edit file_path "/work/criteria/seo.md"
unset GUARD_ENV_ID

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
guard deny  "hdf:evaluator" Bash command "glab mr view 5"
GUARD_PROJECT="$FIX/forge-gitlab"
guard deny  "hdf:evaluator" Bash command "gh pr view 12"
guard none  "hdf:evaluator" Bash command "git log --oneline"
guard none  "hdf:evaluator" Bash command "glab mr view 5"
guard deny  "hdf:evaluator" Bash command "glab mr approve 5"
unset GUARD_PROJECT

# Generator.
guard deny  "hdf:generator" Edit file_path "/work/criteria/seo.md"
guard deny  "hdf:generator" Write file_path "tests/run.sh"
guard deny  "hdf:generator" Edit file_path "/work/.github/workflows/ci.yml"
guard deny  "hdf:generator" Write file_path "/work/CODEOWNERS"
guard none  "hdf:generator" Edit file_path "/work/internal/app/router.go"
guard deny  "hdf:generator" Bash command "echo x > criteria/a.md"
guard deny  "hdf:generator" Bash command "sed -i s/a/b/ tests/run.sh"
guard deny  "hdf:generator" Bash command "rm -rf .github/workflows"
guard deny  "hdf:generator" Edit file_path "/work/.gitlab-ci.yml"
guard deny  "hdf:generator" Write file_path "/work/.gitlab/merge_request_templates/a.md"
guard deny  "hdf:generator" Bash command "echo x > .gitlab-ci.yml"
guard none  "hdf:generator" Bash command "go test ./..."
guard none  "hdf:generator" Bash command "cat tests/run.sh"

# complete CASE prints a project directory: a complete profile built from the
# templates (every REQUIRED value set), with the values of the case on top.
WORK=$(mktemp -d)
trap 'rm -rf "$HDF_CONFIG_DIR" "$WORK"' EXIT
fill='(.. | select(. == "REQUIRED")) = "set"'
yq -o=json "$fill" "$ROOT/profile/example-org.yml" >"$WORK/org.json"
yq -o=json "$fill" "$ROOT/templates/hdf/profile.yml" >"$WORK/project.json"
complete() {
  local dir="$WORK/$1/hdf"
  mkdir -p "$dir"
  # JSON is valid YAML.
  yq -o=json . "$FIX/$1/hdf/org-profile.yml" | jq -s '.[0] * .[1]' "$WORK/org.json" - >"$dir/org-profile.yml"
  yq -o=json . "$FIX/$1/hdf/profile.yml" | jq -s '.[0] * .[1]' "$WORK/project.json" - >"$dir/profile.yml"
  echo "$WORK/$1"
}

# profile CASE EXPECTED_EXIT [GREP]: GREP must appear in the output.
# PROFILE_RAW=1 checks the case as it is, without the complete profile under it.
profile() {
  local case="$1" expected="$2" pattern="${3:-}" out code
  local dir="$FIX/$case"
  [ -n "${PROFILE_RAW:-}" ] || dir=$(complete "$case")
  out=$("$CHECK" "$dir" 2>&1); code=$?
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
profile maintainer-looser 1 "isolation.maintainer.allowed: project true"
profile maintainer-looser 1 "isolation.maintainer.max_hours: project 8"
profile looser    1 "repository.branches.auto_deploy"
profile looser    1 "drive.second_rating_distance: project 0.1"
profile looser    1 "drive.calibration.max_extension"
profile floor     1 "below the HDF core floor 4"
profile floor     1 "min_valid_observations_per_resource = 20 is below the HDF core floor 30"
profile core-value 1 "differs from the HDF core value"
profile legacy    0 "WARN  drive.calibration_min_tasks is no longer read"
profile templates 1 "release.approval.control is REQUIRED"
profile templates 1 "isolation.technology.high is REQUIRED"
profile templates 1 "drive.calibration.max_extension is REQUIRED"
profile unset     1 "meta.name is REQUIRED"
profile glob-ok   0
profile glob-bad  1 "isolation.network_allowlist"
profile forge-gitlab 0
profile irreversible 1 'release.irreversible_actions lacks the HDF core items \["data_deletion"\]'
profile maintainer-looser 1 "isolation.maintainer.repositories: project"
profile weaker-core 1 "own_infrastructure.core_paths: project"
profile weaker-core 1 "isolation.technology.high: project"
profile weaker-core 1 "governance.authority_approver is missing"
profile weaker-core 1 "repository.branches.auto_deploy: project"
profile weaker-core 1 'min_cycles = "2" is below the HDF core floor 4'
# A profile without the values added since v0.10.4 fails and names each one (rule 39).
PROFILE_RAW=1
profile ok        1 "isolation.technology.high is missing"
profile ok        1 "release.rollback.review_deadline is missing"
profile ok        1 "budget.amount is missing"
unset PROFILE_RAW
profile scalar-map   1 "isolation.technology.high is missing"
profile core-paths-added 0
profile moved        1 "FAIL  github is not read any more: move it to repository"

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

github github-protected   0 "OK    blocks force push" "OK    blocks branch deletion" "OK    the agent token is not admin" \
  "OK    production requires reviewers" "OK    a new push invalidates the approval" "OK    production prevents self-review" "OK    the required checks run again when the base moves (up-to-date branch)"
github github-open        1 "OK    requires a pull request" "FAIL  does not require CODEOWNERS review" \
  "FAIL  a new push keeps the old approval" "FAIL  production allows self-review" \
  "FAIL  production accepts deployments from any branch" "no CODEOWNERS file" "missing environment qa"
github github-ruleset-strict 0 "run again when the base moves (up-to-date branch)"
github github-merge-queue    0 "run again when the base moves (merge queue)"
github github-stale-base     1 "FAIL  the required checks do not run again when the base moves" "== Result: 1 failures"
github github-unprotected 1 "main has no classic protection and no rulesets" "no CODEOWNERS file" "missing environment qa"

# forge CASE EXPECTED_EXIT [GREP...]: check-forge.sh picks the forge's audit.
forge() {
  local case="$1" expected="$2" out code pattern; shift 2
  out=$(PATH="$ROOT/tests/gh-stub:$PATH" GH_STUB_DIR="$FIX/$case" HDF_AGENT_TOKEN=1 HDF_BRANCHES=main \
        HDF_STATUS_CHECK=criteria CLAUDE_PROJECT_DIR="$FIX/$case" "$ROOT/scripts/check-forge.sh" o/r 2>&1); code=$?
  if [ "$code" != "$expected" ]; then
    echo "FAIL  forge $case: exit $code (expected $expected)"; indent <<<"$out"; failures=$((failures + 1)); return
  fi
  for pattern in "$@"; do
    if ! grep -q -- "$pattern" <<<"$out"; then
      echo "FAIL  forge $case: output lacks '$pattern'"; indent <<<"$out"; failures=$((failures + 1)); return
    fi
  done
  echo "ok    forge $case -> exit $code"
}

forge github-protected 0 "OK    blocks force push"
forge forge-gitlab     1 "cannot audit gitlab yet"

echo "== $failures failures"
[ "$failures" -eq 0 ]
