# tests/

Protected by CODEOWNERS (HDF rule 2 in the hdf plugin's core/RULES.md). The `custodian` agent proposes changes here on a branch, in a task of its own, for human review. The Generator cannot change this folder.

`tests/run.sh` is the single entry point that CI (`.github/workflows/hdf-verify.yml`) runs.

- It must exist and be executable (`chmod +x tests/run.sh`).
- Exit code 0 means every protected test passed. Any other exit code fails the PR.
- It runs the checks for the criteria in `criteria/`.

Until the project adds `tests/run.sh`, the `criteria` check fails on every PR. This is on purpose: no tests means no evidence, and HDF does not declare success without evidence.
