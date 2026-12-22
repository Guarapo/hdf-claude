# hdf-claude

Claude Code plugin for the HDF framework ([guarapo.org](https://guarapo.org)), version 0.12.2.

It implements the framework. It does not change it: changes to HDF Core or to the shared rubric go to the framework maintainer.

## Levels

HDF precedence: Core > organization decisions > non-core text > organization profile > project profile. A profile can only be stricter than the level above it.

| Level | Where | Contents |
| --- | --- | --- |
| Core | this plugin | Rules (`core/RULES.md`), agents, guard hook, checks, profile schema and strictness rules |
| Organization profile | the organization's own plugin or repo, copied to `hdf/org-profile.yml` in each project | Values shared by all of the organization's projects. Start from `profile/example-org.yml` |
| Project profile | `hdf/profile.yml` in the project | Only what the project needs, stricter than the organization, plus recorded exceptions to non-Core rules |

## Contents

| Path | What |
| --- | --- |
| `agents/` | `planner`, `generator`, `evaluator`, `custodian` (invoked as `hdf:planner`, and so on) |
| `hooks/hooks.json`, `scripts/guard.sh`, `scripts/commands.awk` | PreToolUse guard. `commands.awk` splits a shell command into its commands, so that quoted text is not read as one. Every session: no push to the production branch or to `auto_deploy` branches, no force push, no direct merge (on GitHub, `gh pr merge --auto` arms the protected mechanism), no approval, with `gh` or `glab`. Evaluator read-only. Generator cannot change protected paths. Custodian writes only the verification files and the project profile. Specialist session read-only for code and infrastructure |
| `skills/hdf-bootstrap` | Adds the repo-bound files from `templates/` without overwriting |
| `skills/hdf-check` | `check-profile.sh` (strictness, core floors, values and list items, values left or missing) and `check-forge.sh`, which runs the forge's read-only audit: `check-github.sh` on GitHub (including stale approvals, checks that run again when the base moves, and self-review on production). A forge without an audit fails |
| `profile/` | `strictness.yml` and an example organization profile |
| `telemetry/schema.json` | JSON Schema for task events (metadata only) |
| `templates/` | CODEOWNERS, CI workflow, `criteria/`, `tests/`, `hdf/profile.yml`, `.claude/settings.json` |

## Install

```
/plugin marketplace add Guarapo/hdf-claude
/plugin install hdf@guarapo
```

Needs `bash`, `jq`, `yq` v4 and `gh`.

## Upgrade from HDF v0.10.4

`check-profile` now fails on every required value that is missing, so a profile written for v0.10.4 fails until it is complete. Before you upgrade a project:

1. Run `hdf-check` and add each value it reports. `profile/example-org.yml` and `templates/hdf/profile.yml` explain them.
2. Replace `isolation.environment` with `isolation.technology.standard` and `isolation.technology.high`.
3. Use the core names in `release.irreversible_actions`: `user_communication`, `publication`, `data_migration`, `data_deletion`. Add your own after them.
4. On GitHub, require branches to be up to date on the production branch, or use a merge queue.
5. If you use the `maintainer` role, add `isolation.maintainer.repositories`. The tool that writes the role file must add `environment_id`, and the tool that starts the environment must set `HDF_ENVIRONMENT_ID`. Without both, the role stays off.

## Limits

The plugin does not create, isolate or destroy environments, and it does not keep credentials out of them: the tool that starts the agent does. `HDF_ENVIRONMENT_ID` only says that a launcher declared an environment.


The guard hook and the agents' instructions lower the chance of mistakes. They are not a security boundary: a shell command can get around them, for example through an alias, a variable that holds the command or a script file. A GraphQL query or a review body read from a file is denied, because the guard cannot read it: write it in the command. The controls HDF relies on are branch protection, the agent token's permissions and the isolated environment. `hdf-check` audits the first two; the organization profile defines the third.

The guard applies to subagents by their type, and to an agent running as the main session through `HDF_AGENT_ROLE` (for example set in its devcontainer).

## Roles

| Role | How the guard knows it | What the guard does |
| --- | --- | --- |
| `planner`, `generator`, `evaluator` | Subagent type `hdf:<role>`, or `HDF_AGENT_ROLE` | See `agents/` |
| `specialist` | `HDF_AGENT_ROLE=specialist`, or an agent type ending in `:specialist` | Read-only session for code and infrastructure (HDF v0.12.2 §3, DEC-104): denies edits and shell commands that write, commit, push, create or merge pull requests, run workflows or pipelines, or send write requests through `gh api` or `glab api`. Quoted text and here-document bodies do not count as writes, unless the command runs them as shell (`sh -c`, `bash`, `eval`...). Writes to Claude's memory and to temporary folders outside the project are allowed |
| `custodian` | Subagent type `hdf:custodian`, or `HDF_AGENT_ROLE` | Writes only `criteria/`, `tests/` and `hdf/profile.yml`, and only with `HDF_ENVIRONMENT_ID` set. Commits, pushes to work branches and creates pull requests for a person's approval. See `agents/custodian.md` |
| `maintainer` | Off by default. The role file `${HDF_CONFIG_DIR:-~/.config/hdf}/roles/<meta.name>.json`, a mode 600 file of the current user for this checkout, in a main session with no role or the specialist role. It counts only when the session's `HDF_ENVIRONMENT_ID` equals the file's `environment_id`, the organization allows the role and lists the repository (`isolation.maintainer.allowed`, `.repositories`), and the time left is at most `isolation.maintainer.max_hours`. Only a person writes it, with `hdf role use maintainer --reason` in their own terminal | Exception to rule 19 for HDF infrastructure: writes `criteria/`, `tests/`, `hdf/`, `.github/`, `.gitlab/`, `.devcontainer/`, `CODEOWNERS` and root `*.md` files, commits, pushes to work branches and creates pull requests. Never application code, never a push to the production, auto-deploy or QA branches. No session may write a role file or run `hdf role use` |

No session can approve a pull request or merge one directly. The specialist approves personally in the protected control (for example a GitHub review in the browser), outside any agent session, and a protected mechanism (for example a merge queue, or the client's deploy process) executes the action.

## Forges

The rules speak of the repository, the protected control and the protected
mechanism, not of one forge. The profile names the forge in `repository.forge`
(default `github`); repository settings live under `repository` (`repo`,
`branches`, `required_check`). A profile with the old `github` block fails
`check-profile`: move it to `repository`.

| Part | Any forge | GitHub | GitLab |
| --- | --- | --- | --- |
| Guard: push to production or `auto_deploy`, force push | yes (`git`) | | |
| Guard: no direct merge, no approval | | `gh` | `glab` |
| Guard: specialist session writes nothing | `git`, files | `gh` | `glab` |
| Guard: Evaluator read commands | `git` reads | `gh` reads | add them with `evaluator.extra_allowed_commands` |
| Generator: protected CI configuration | | `.github/` | `.gitlab/`, `.gitlab-ci.yml` |
| Audit (`check-forge.sh`) | | `check-github.sh` | fails: check by hand |
| Verification job template | | `.github/workflows/hdf-verify.yml` | run `tests/run.sh` as the job named in `repository.required_check` |

## Tests

`tests/run.sh` covers the guard hook (with `gh` and `glab`), the profile check, the forge audit and the GitHub audit (against a stubbed `gh`). CI runs it with shellcheck.

## License

Code under Apache 2.0 (`LICENSE`). Documentation under CC BY-SA 4.0 (`LICENSE-DOCS`), as an adaptation of the HDF guides by Guarapo Labs. See `NOTICE` for which files are which and for attribution.
