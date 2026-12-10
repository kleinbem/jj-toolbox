# jj-toolbox

Generic jj enhancements: each script in `bin/` runs against whatever jj+git repo you're in,
like `jj describe`. They must work on any project, not only in the kleinbem workspace.
`kleinbem/tools/jj-fleet.sh` (`just jj::*`) calls into them per repo instead of duplicating
their logic. `README.md` lists the tools; this file holds the conventions and gotchas.

## Rules for every tool

- **cwd-scoped, fleet-agnostic.** No `$ROOT` walking, no repo-name argument, no `repos.nix`:
  `cd` picks the repo. Fan-out belongs in `jj-fleet.sh`.
- **Detect trunk, don't hardcode `main`:**
  ```sh
  trunk=$(jj log -r 'trunk()' --no-graph -T 'local_bookmarks.map(|b| b.name()).join("\n")' 2>/dev/null | head -1)
  trunk="${trunk:-main}"
  ```
  `trunk()` falls back to the root commit in a repo with no fetched remote, hence the default.
- **Portable deps only:** `git`, `jj`, `jq`, `column -t`, and `gh` where a script talks to
  GitHub. No `gum`, `fzf` or devshell-only tools.
- **One script per file:** `bin/jj-<verb>`, executable, no extension. Shared code goes in
  `lib.sh`, which is sourced (no shebang, no +x).
- **Never call `jj bookmark advance` bare.** Its default target is `@`, which right after
  `jj commit` is the fresh empty child: the bookmark lands there and absorbs the next edit.
  Source `lib.sh` and call `jj_advance_pushable`, which targets `closest_pushable(@)`.

## `--tsv` output is a parsed interface

`jj-sweep-merged`, `jj-ws-list` and `jj-abandon-merged` print `--tsv` rows (no header) with a
fixed column order that `kleinbem/tools/jj-fleet.sh` reads with `IFS=$'\t' read`. Changing a
column's meaning, order or count breaks the fleet dashboard silently: check its `--tsv`
callers first. A new table-producing tool that the fleet may aggregate gets a `--tsv` mode too.

## Aliases live in nix-presets

`jj <verb>` exists only once `nix-presets/vcs.nix` has `<verb> = jjToolboxTool "<verb>";`.
After that merges, nix-config's lock has to move to the new nix-presets, and the alias goes
live with the next deploy. A local `just dev::apply` with an unpushed override is replaced
at comin's next switch to `production`.

Test before then:

- Run `bin/jj-<verb>` directly, or
- exercise the alias (`--config` can't load `[aliases]`, so layer a file over the real
  config):
  ```sh
  t=$(mktemp)
  printf '[aliases]\nfoo = ["util", "exec", "--", "%s"]\n' "$PWD/bin/jj-foo" >"$t"
  JJ_CONFIG="$(jj config path --user | paste -sd:):$t" jj foo
  ```

Anything that touches bookmarks or history gets tried in a scratch repo first
(`cd "$(mktemp -d)" && jj git init --colocate`).

## Adding a tool

1. `bin/jj-<verb>` following the rules above, tested in a scratch repo.
2. A `--tsv` mode if it prints a table the fleet may aggregate.
3. The alias in `nix-presets/vcs.nix`.
4. A row in `README.md`.
5. If the fleet should fan it out, a `cmd_*` in `kleinbem/tools/jj-fleet.sh` like the others.
