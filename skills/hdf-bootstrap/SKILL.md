---
name: hdf-bootstrap
description: Add the repo-bound HDF files (CODEOWNERS, CI workflow, criteria/, tests/, hdf/profile.yml, .claude/settings.json) to a project. Use when a developer adopts HDF in a repository. Not for agents working on a task.
---
# HDF bootstrap

Only a developer runs this, on a work branch. These paths are protected: an agent working on a task must not change them.

1. Check the current branch is a work branch, not the production or QA branch. If it is not, stop and ask.
2. Run `"${CLAUDE_PLUGIN_ROOT}/scripts/bootstrap.sh"` from the project root. It creates missing files and never overwrites: for each file that already exists and differs, it prints a diff. Show those diffs to the user and let them decide.
3. If the organization ships its own profile (for example through its own plugin), it must be at `hdf/org-profile.yml`. If it is missing, say so.
4. Tell the user what is left: fill `REQUIRED` values in `hdf/profile.yml` (never invent them), add `tests/run.sh`, replace `@OWNER` in `CODEOWNERS`, set branch protection and environments.
5. Run the `hdf-check` skill and report the result.
6. Do not commit or push unless the user asks.
