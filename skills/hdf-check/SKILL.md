---
name: hdf-check
description: Check that a project meets HDF before an agent gets access, or after any change to its profile, branch protection or environments. Runs the profile check and the read-only GitHub audit and reports the evidence.
---
# HDF check

Run both scripts from the project root and show the output to the user as evidence. Both are read-only.

1. Profile: `"${CLAUDE_PLUGIN_ROOT}/scripts/check-profile.sh"`
   Merges `hdf/org-profile.yml` and `hdf/profile.yml`, checks that the project is only stricter than the organization, checks the HDF core floors and lists every `REQUIRED` value left.
2. GitHub: `"${CLAUDE_PLUGIN_ROOT}/scripts/check-github.sh"`
   Audits branch protection (classic and rulesets), CODEOWNERS, repo secrets and the `qa` and `production` environments. It reads the repo, branches and required check from the profile. Run it once with the developer's token, and once with the agent's token and `HDF_AGENT_TOKEN=1`.

Needs: `gh` (logged in), `jq`, `yq` v4.

Report: the date, the token identity, each FAIL and WARN line, and the exit codes. Do not grant the agent access while either script exits non-zero. Do not change any setting to make a check pass: list what a person has to change.
