#!/usr/bin/env bash
# Hermetic integration tests for jj-toolbox scripts against a scratch colocated jj repo.
set -euo pipefail

if ! command -v jj >/dev/null 2>&1; then
    echo "SKIP: jj not installed on PATH"
    exit 0
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT/bin"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

_PASS=0
_FAIL=0

assert_eq() {
    local expected="$1" actual="$2" desc="$3"
    if [ "$expected" = "$actual" ]; then
        _PASS=$((_PASS + 1))
        printf '  ✓ %s\n' "$desc"
    else
        _FAIL=$((_FAIL + 1))
        printf '  ✗ %s\n    expected: %q\n    actual:   %q\n' "$desc" "$expected" "$actual" >&2
    fi
}

export HOME="$work/home"
export XDG_CONFIG_HOME="$work/config"
mkdir -p "$HOME" "$XDG_CONFIG_HOME/jj"
cat >"$XDG_CONFIG_HOME/jj/config.toml" <<'TOML'
[user]
name = "Test User"
email = "test@example.invalid"

[revset-aliases]
"trunk()" = "main"
TOML

repo="$work/sample-repo"
mkdir -p "$repo"
cd "$repo"
jj --no-pager git init --colocate >/dev/null 2>&1
echo "initial" >README.md
jj --no-pager describe -m "init" >/dev/null 2>&1
jj --no-pager bookmark set main -r @ >/dev/null 2>&1
jj --no-pager new >/dev/null 2>&1

echo "=== jj-ahead ==="
out=$("$BIN/jj-ahead" --tsv)
IFS=$'\t' read -r _ state ahead <<<"$out"
assert_eq "(empty)" "$state" "empty working copy state"
assert_eq "none" "$ahead" "zero commits ahead of trunk"

echo "wip" >file.txt
out=$("$BIN/jj-ahead" --tsv)
IFS=$'\t' read -r _ state ahead <<<"$out"
assert_eq "UNDESCRIBED" "$state" "dirty undescribed working copy"
assert_eq "1 undescribed" "$ahead" "reports 1 undescribed commit ahead"

echo "=== jj-save ==="
rc=0
"$BIN/jj-save" "Fixes other/repo#99" >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "jj-save blocks accidental external close"

"$BIN/jj-save" "feat: add file" >/dev/null 2>&1
bm_desc=$(jj --no-pager log -r main --no-graph -T 'description.first_line()')
assert_eq "feat: add file" "$bm_desc" "jj-save advances bookmark to committed change"
at_empty=$(jj --no-pager log -r @ --no-graph -T 'if(empty, "1", "0")')
assert_eq "1" "$at_empty" "jj-save leaves fresh empty working copy"

echo "=== jj-ws-new & jj-ws-list ==="
"$BIN/jj-ws-new" feat-a >/dev/null
ws_a="${repo}.ws/feat-a"
assert_eq "yes" "$([ -d "$ws_a" ] && echo yes || echo no)" "creates sibling <repo>.ws/<name> directory"

rc=0
"$BIN/jj-ws-new" feat-a >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "refuses duplicate workspace path"

list_tsv=$("$BIN/jj-ws-list" --tsv)
IFS=$'\t' read -r wname wstate wdir <<<"$list_tsv"
assert_eq "feat-a" "$wname" "jj-ws-list reports workspace name"
assert_eq "empty" "$wstate" "jj-ws-list reports clean empty state"
assert_eq "$ws_a" "$wdir" "jj-ws-list reports workspace dir"

echo "dirty" >"$ws_a/dirty.txt"
list_tsv=$("$BIN/jj-ws-list" --tsv)
IFS=$'\t' read -r _ wstate _ <<<"$list_tsv"
assert_eq "dirty, undescribed" "$wstate" "jj-ws-list detects dirty workspace"

echo "=== jj-ws-gc ==="
# Dirty workspace is kept even when old.
touch -d "10 hours ago" "$ws_a"
gc_out=$("$BIN/jj-ws-gc" --hours 1 --name feat-a)
assert_eq "yes" "$([ -d "$ws_a" ] && echo yes || echo no)" "jj-ws-gc preserves dirty workspace"
assert_eq "0" "$(grep -q '0 reaped, 1 kept' <<<"$gc_out"; echo $?)" "reports 1 kept for dirty workspace"

# Orphan workspace (missing dir) is reaped.
"$BIN/jj-ws-new" orphan-ws >/dev/null
rm -rf "${repo}.ws/orphan-ws"
dry_out=$("$BIN/jj-ws-gc" --dry-run --name orphan-ws)
assert_eq "0" "$(grep -q 'would reap orphan-ws' <<<"$dry_out"; echo $?)" "dry-run reports orphan workspace"
gc_out=$("$BIN/jj-ws-gc" --name orphan-ws)
assert_eq "0" "$(grep -q 'reaped orphan-ws' <<<"$gc_out"; echo $?)" "reaps orphan workspace"

# Clean aged workspace is reaped.
"$BIN/jj-ws-new" old-clean >/dev/null
touch -d "10 hours ago" "${repo}.ws/old-clean"
gc_out=$("$BIN/jj-ws-gc" --hours 1 --name old-clean)
assert_eq "0" "$(grep -q 'reaped old-clean' <<<"$gc_out"; echo $?)" "reaps clean aged workspace"
assert_eq "no" "$([ -d "${repo}.ws/old-clean" ] && echo yes || echo no)" "removes reaped workspace directory"

echo
if [ "$_FAIL" -eq 0 ]; then
    echo "✅ $_PASS/$_PASS passed"
    exit 0
else
    echo "❌ $_PASS/$((_PASS + _FAIL)) passed, $_FAIL failed" >&2
    exit 1
fi
