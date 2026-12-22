---
name: hdf-check
description: Check that a project meets HDF v0.12.2 before an agent gets access, or after any change to its profile, branch protection or environments. Runs the profile check and the read-only audit of the forge (GitHub today) and reports the evidence.
---
# HDF check

Run both scripts from the project root and show the output to the user as evidence. Both are read-only.

1. Profile: `"${CLAUDE_PLUGIN_ROOT}/scripts/check-profile.sh"`
   Merges `hdf/org-profile.yml` and `hdf/profile.yml`, checks that the project is only stricter than the organization, checks the HDF core floors (4 calibration cycles, 30 valid observations per resource), core values and the core list of irreversible actions, and lists every required value that is missing or still `REQUIRED`, including the `release` block (approval control, mechanism, substitute, rollback signal, irreversible actions). It warns about keys renamed since HDF v0.8.2.
2. Forge: `"${CLAUDE_PLUGIN_ROOT}/scripts/check-forge.sh"`
   Runs the audit of the forge in `repository.forge` (default `github`). Another forge fails with what a person must check by hand: report it as a failure, not as a pass. On GitHub it audits branch protection (classic and rulesets), CODEOWNERS, repo secrets and the `qa` and `production` environments. On the production branch it also checks that a new push invalidates the approval (dismiss stale reviews or approval of the most recent push), and that the required checks run again when the base moves (up-to-date branch or merge queue). On the `production` environment it checks required reviewers and that self-review is prevented. It reads the repo, branches and required check from the profile (`repository.*`). Run it once with the developer's token, and once with the agent's token and `HDF_AGENT_TOKEN=1`.

Needs: `jq`, `yq` v4, and on GitHub `gh` (logged in).

Report: the date, the token identity, each FAIL and WARN line, and the exit codes. Do not grant the agent access while either script exits non-zero. Do not change any setting to make a check pass: list what a person has to change.
