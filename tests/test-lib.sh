#!/usr/bin/env bash
# Hermetic unit tests for bin/lib.sh (requires only bash and awk).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../bin/lib.sh
source "$ROOT/bin/lib.sh"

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

assert_rc() {
    local expected="$1" desc="$2"
    shift 2
    local rc=0
    "$@" >/dev/null 2>&1 || rc=$?
    assert_eq "$expected" "$rc" "$desc"
}

echo "=== subject_merged ==="
assert_rc 0 "exact match" bash -c "source '$ROOT/bin/lib.sh'; printf 'feat: add cache\n' | subject_merged 'feat: add cache'"
assert_rc 0 "GitHub squash PR suffix" bash -c "source '$ROOT/bin/lib.sh'; printf 'feat: add cache (#42)\n' | subject_merged 'feat: add cache'"
assert_rc 1 "rejects substring match" bash -c "source '$ROOT/bin/lib.sh'; printf 'fix: something else\n' | subject_merged 'fix'"
assert_rc 1 "rejects numeric coercion 1.0 vs 1.00" bash -c "source '$ROOT/bin/lib.sh'; printf '1.00\n' | subject_merged '1.0'"
assert_rc 1 "rejects non-numeric PR suffix" bash -c "source '$ROOT/bin/lib.sh'; printf 'feat: x (#abc)\n' | subject_merged 'feat: x'"

echo "=== jj_scan_external_closes ==="
remotes=$'kleinbem/nix-config\nkleinbem/jj-toolbox'

scan() {
    printf '%s\036' "$1" | jj_scan_external_closes "$remotes"
}

assert_eq "" "$(scan 'upstream: NixOS/nixpkgs#12345')" "allows upstream: prefix"
assert_eq "" "$(scan 'tracking: NixOS/nixpkgs#12345')" "allows tracking: prefix"
assert_eq "" "$(scan 'fixes pending: micromatch/picomatch#262')" "allows non-closing prose"
assert_eq "" "$(scan 'Fixes kleinbem/nix-config#99')" "allows own remote repo"
assert_eq "" "$(scan 'Closes #42 and fixes gh-7')" "allows local #N and gh-N"

hit=$(scan 'Upstream fix: NixOS/nixpkgs#500')
assert_eq $'NixOS/nixpkgs#500\tfix: NixOS/nixpkgs#500' "$hit" "catches Upstream fix: owner/repo#N"

hit=$(scan 'Closes https://github.com/owner/other/issues/17')
assert_eq $'owner/other#17\tCloses https://github.com/owner/other/issues/17' "$hit" "catches full GitHub URL"

hit=$(scan 'Resolves [PR](https://github.com/owner/other/pull/88)')
assert_eq $'owner/other#88\tResolves [PR](https://github.com/owner/other/pull/88)' "$hit" "catches Markdown link"

hit=$(scan $'Fixes\nowner/other#12')
assert_eq $'owner/other#12\tFixes owner/other#12' "$hit" "catches multiline wrap"

hit=$(scan 'Closes #1, owner/other#2 and third/repo#3')
expected_chain=$'owner/other#2\tCloses #1, owner/other#2 and third/repo#3\nthird/repo#3\tCloses #1, owner/other#2 and third/repo#3'
assert_eq "$expected_chain" "$hit" "catches comma and 'and' chains"

echo "=== jj_report_external_close ==="
assert_rc 0 "empty hits returns 0" jj_report_external_close "push" ""
assert_rc 1 "non-empty hits returns 1" jj_report_external_close "push" $'owner/other#1\tFixes owner/other#1'

echo "=== jj_use_gh_credential_helper ==="
(
    jj_use_gh_credential_helper
    [ "$GIT_CONFIG_COUNT" = "2" ]
    [ "$GIT_CONFIG_VALUE_0" = "" ]
    [ "$GIT_CONFIG_VALUE_1" = '!gh auth git-credential' ]
)
assert_eq "0" "$?" "exports gh credential helper git env"

echo
if [ "$_FAIL" -eq 0 ]; then
    echo "✅ $_PASS/$_PASS passed"
    exit 0
else
    echo "❌ $_PASS/$((_PASS + _FAIL)) passed, $_FAIL failed" >&2
    exit 1
fi
