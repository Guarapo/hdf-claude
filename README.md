# hdf-claude

Claude Code plugin for the HDF framework ([guarapo.org](https://guarapo.org)), version 0.8.2.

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
| `agents/` | `planner`, `generator`, `evaluator` (invoked as `hdf:planner`, and so on) |
| `hooks/hooks.json`, `scripts/guard.sh` | PreToolUse guard: no push to the production branch, no force push, merge asks for approval, Evaluator read-only, Generator cannot change protected paths |
| `skills/hdf-bootstrap` | Adds the repo-bound files from `templates/` without overwriting |
| `skills/hdf-check` | `check-profile.sh` (strictness, core floors, values left) and `check-github.sh` (read-only GitHub audit) |
| `profile/` | `strictness.yml` and an example organization profile |
| `telemetry/schema.json` | JSON Schema for task events (metadata only) |
| `templates/` | CODEOWNERS, CI workflow, `criteria/`, `tests/`, `hdf/profile.yml`, `.claude/settings.json` |
| `docs/design/` | Proposals not yet implemented, such as the `/hdf:plan` skill and the task CLI contract |

## Install

```
/plugin marketplace add Guarapo/hdf-claude
/plugin install hdf@guarapo
```

Needs `bash`, `jq`, `yq` v4 and `gh`.

## Limits

The guard hook and the agents' instructions lower the chance of mistakes. They are not a security boundary: a shell command can get around them. The controls HDF relies on are branch protection, the agent token's permissions and the isolated environment. `hdf-check` audits the first two; the organization profile defines the third.

The guard applies to subagents by their type, and to an agent running as the main session through `HDF_AGENT_ROLE` (for example set in its devcontainer).

## Tests

`tests/run.sh` covers the guard hook and the profile check. CI runs it with shellcheck.

## License

Code under Apache 2.0 (`LICENSE`). Documentation under CC BY-SA 4.0 (`LICENSE-DOCS`), as an adaptation of the HDF guides by Guarapo Labs. See `NOTICE` for which files are which and for attribution.
