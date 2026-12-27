# Architecture

High-level layout, interfaces, and invariants for `jj-toolbox`.

## System Overview

```mermaid
flowchart LR
  User["CLI / jj alias / jj-fleet.sh"] --> Scripts["bin/jj-* (one executable per verb)"]
  Scripts --> Lib["bin/lib.sh (shared trunk, pushable-bookmark, and VCS helpers)"]
  Scripts --> Tools["jj + git + jq + gh"]
```

## Layout & Key Entry Points

| Path | Role | Key Entry Points |
|---|---|---|
| `bin/lib.sh` | Sourced shared helpers (no shebang, not executable): trunk detection, `jj_advance_pushable`, safe remote push helpers. | `bin/lib.sh` |
| `bin/jj-*` | Standalone, cwd-scoped executables (`jj-ahead`, `jj-pull`, `jj-push`, `jj-save`, `jj-ws-new`, `jj-ws-list`, `jj-ws-gc`, `jj-sweep-merged`, `jj-abandon-merged`, `jj-check-signatures`, `jj-sign-unsigned`). | `bin/jj-push`, `bin/jj-ws-new`, `bin/jj-ws-gc` |
| `tests/` | Hermetic bash unit tests for `bin/lib.sh` (`tests/test-lib.sh`) and scratch-repo `jj` integration tests (`tests/test-jj-scripts.sh`). | `tests/test-lib.sh`, `tests/test-jj-scripts.sh` |
| `.github/workflows/` | `ci.yaml` (ShellCheck + bash tests) and `fleet-lint.yaml` (`kleinbem/actions` lint gate). | `.github/workflows/ci.yaml`, `.github/workflows/fleet-lint.yaml` |

## Invariants

1. **Cwd-scoped and fleet-agnostic:** Scripts inspect the repository in `cwd` only; multi-repo fan-out lives in external orchestrators.
2. **Stable `--tsv` contract:** `bin/jj-sweep-merged`, `bin/jj-ws-list`, and `bin/jj-abandon-merged` maintain a fixed tab-separated column layout consumed by callers via `IFS=$'\t' read`.
3. **Safe bookmark advancement:** Bookmarks advance through `jj_advance_pushable` in `bin/lib.sh` (targeting `closest_pushable(@)`), never bare `jj bookmark advance` on an empty `@`.
4. **Portable runtime dependencies:** Scripts rely only on POSIX/bash + `jj`, `git`, `jq`, `column`, and `gh` where GitHub API access is required.
