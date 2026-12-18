# shellcheck shell=bash
# Shared helpers, sourced (not executed) by the jj-* scripts in this dir.

# A bare `jj bookmark advance` can land on the empty child that `jj commit`
# leaves as @. Advance to the closest pushable (described, non-empty or merge)
# ancestor instead, passed via --config so it works regardless of the caller's
# config. no-link: jj's documented default target, not a bug.
# shellcheck disable=SC2120
jj_advance_pushable() {
    jj \
        --config 'revsets.bookmark-advance-to=closest_pushable(@)' \
        --config 'revset-aliases."closest_pushable(to)"="heads(::to & mutable() & ~description(exact:\"\") & (~empty() | merges()))"' \
        bookmark advance "$@"
}

# The global git config's credential.helper=oauth hangs `jj git push/fetch`
# on a browser login once its 1h cache expires. jj's git backend still reads
# credential.helper from git config, so override it to gh for this process.
# Call before any jj command that talks to a remote.
# no-link: local helper choice (git-credential-oauth), not an upstream bug.
jj_use_gh_credential_helper() {
    export GIT_CONFIG_COUNT=2
    export GIT_CONFIG_KEY_0=credential.helper
    export GIT_CONFIG_VALUE_0=
    export GIT_CONFIG_KEY_1=credential.helper
    export GIT_CONFIG_VALUE_1='!gh auth git-credential'
}

# Reads subject lines on stdin; succeeds when one is $1 or GitHub's squash
# form "$1 (#N)". No substring match, so a short subject like "fix" doesn't
# count as merged. The `""` concat forces string comparison ("1.0" != "1.00").
# Reads all input: an early exit SIGPIPEs the writer and fails under pipefail.
subject_merged() {
    S="$1" awk 'BEGIN { s = ENVIRON["S"] ""; n = length(s) }
        ($0 "") == s || (substr($0, 1, n + 3) == s " (#" && substr($0, n + 4) ~ /^[0-9]+\)$/) { f = 1 }
        END { exit !f }'
}

# The origin branch trunk() stands for, for GitHub's --base: the bookmark in
# a simple `revset-aliases."trunk()"`, else main/master/trunk on origin at the
# trunk() commit. Prints nothing when unsure, so callers skip gh checks.
jj_trunk_branch() {
    local alias b
    alias=$(jj config get 'revset-aliases."trunk()"' 2>/dev/null | tr -d '[:space:]')
    if [[ "$alias" =~ ^([A-Za-z0-9._/-]+)(@origin)?$ ]]; then
        echo "${BASH_REMATCH[1]}"
        return
    fi
    for b in main master trunk; do
        if [ -n "$(jj log -r "trunk() & remote_bookmarks(exact:\"$b\", exact:\"origin\")" --no-graph -T '"y"' 2>/dev/null)" ]; then
            echo "$b"
            return
        fi
    done
}

# Normalized lowercase owner/repo identifiers from this repo's GitHub remotes.
jj_github_remotes() {
    jj git remote list 2>/dev/null \
        | tr '[:upper:]' '[:lower:]' \
        | sed -nE 's#^[^[:space:]]+[[:space:]]+((https?|ssh)://)?([^/@[:space:]]+@)?(ssh\.)?github\.com(:[0-9]+)?[:/]+([^/[:space:]]+/[^/[:space:]]+)/?$#\6#p' \
        | sed 's/\.git$//' || true
}

# Scans \x1e-separated messages on stdin for GitHub closing keywords (fix,
# fixes, closes, resolves, ...) right before an external owner/repo#N reference,
# issue/PR URL, or Markdown link — including multiline wraps, phrases like
# "Upstream fix: owner/repo#N", and comma/`and` chains — without matching
# non-closing prose like "fixes pending: owner/repo#N". Prints "<target>\t<snippet>"
# per external match.
jj_scan_external_closes() {
    local remotes="${1:-}"
    REMOTES="$remotes" awk '
        BEGIN {
            RS = "\036"
            n = split(ENVIRON["REMOTES"], arr, "\n")
            for (i = 1; i <= n; i++) {
                if (arr[i] != "") allowed[tolower(arr[i])] = 1
            }
        }
        function clean_repo(r) {
            if (tolower(substr(r, length(r) - 3)) == ".git") {
                r = substr(r, 1, length(r) - 4)
            }
            return r
        }
        function parse_github_url(url,    parts, num) {
            sub(/^[^\/]+:\/\/[^\/]+\//, "", url)
            split(url, parts, "/")
            num = parts[4]
            sub(/[^0-9].*$/, "", num)
            return clean_repo(parts[1] "/" parts[2]) "#" num
        }
        function match_ref(str,    low, full, repo, num) {
            ref_len = 0
            ref_target = ""
            low = tolower(str)
            if (match(low, /^\[[^]]+\]\(https?:\/\/github\.com\/[a-z0-9_.-]+\/[a-z0-9_.-]+\/(issues|pull)\/[0-9]+[^) ]*\)/)) {
                ref_len = RLENGTH
                full = substr(str, 1, RLENGTH)
                sub(/^\[[^]]+\]\(/, "", full)
                sub(/\)$/, "", full)
                ref_target = parse_github_url(full)
                return 1
            }
            if (match(low, /^https?:\/\/github\.com\/[a-z0-9_.-]+\/[a-z0-9_.-]+\/(issues|pull)\/[0-9]+([\/?#][^ ,)]*)?/)) {
                ref_len = RLENGTH
                full = substr(str, 1, RLENGTH)
                ref_target = parse_github_url(full)
                return 1
            }
            if (match(str, /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+#[0-9]+/)) {
                if (RLENGTH < length(str) && substr(str, RLENGTH + 1, 1) ~ /[A-Za-z0-9_]/) return 0
                ref_len = RLENGTH
                full = substr(str, 1, RLENGTH)
                repo = full
                sub(/#[0-9]+$/, "", repo)
                num = full
                sub(/^.*#/, "", num)
                ref_target = clean_repo(repo) "#" num
                return 1
            }
            if (match(low, /^(#[0-9]+|gh-[0-9]+)/)) {
                if (RLENGTH < length(str) && substr(str, RLENGTH + 1, 1) ~ /[A-Za-z0-9_]/) return 0
                ref_len = RLENGTH
                ref_target = ""
                return 1
            }
            return 0
        }
        {
            text = $0
            gsub(/[[:space:]]+/, " ", text)
            sub(/^ /, "", text)
            sub(/ $/, "", text)
            if (text == "") next

            s = text
            while (match(tolower(s), /(^|[^a-z0-9_-])(close[sd]?|fix(e[sd])?|resolve[sd]?)( ?: ?| |:)/)) {
                lead = (substr(s, RSTART, 1) ~ /[A-Za-z]/) ? 0 : 1
                kw_pos = RSTART + lead
                after_kw = RSTART + RLENGTH
                tail = substr(s, after_kw)
                if (!match_ref(tail)) {
                    step = after_kw - 1
                    if (substr(s, step, 1) != " ") step = after_kw
                    s = substr(s, step)
                    continue
                }
                consumed = ref_len
                delete targets
                tcount = 0
                if (ref_target != "") targets[++tcount] = ref_target
                rest = substr(tail, ref_len + 1)
                while (match(tolower(rest), /^( ?, ?(and )?| and )/)) {
                    sep_len = RLENGTH
                    cand = substr(rest, sep_len + 1)
                    if (!match_ref(cand)) break
                    consumed += sep_len + ref_len
                    if (ref_target != "") targets[++tcount] = ref_target
                    rest = substr(cand, ref_len + 1)
                }
                snippet = substr(s, kw_pos, (after_kw - kw_pos) + consumed)
                for (i = 1; i <= tcount; i++) {
                    repo_only = targets[i]
                    sub(/#[0-9]+$/, "", repo_only)
                    if (!(tolower(repo_only) in allowed)) {
                        printf "%s\t%s\n", targets[i], snippet
                    }
                }
                s = substr(s, after_kw + consumed)
            }
        }
    '
}

jj_report_external_close() {
    local action="$1" hits="$2"
    [ -z "$hits" ] && return 0
    local target snippet
    IFS=$'\t' read -r target snippet <<<"$hits"
    echo "❌ Refusing to $action: message contains an issue-closing keyword before an external repository reference:" >&2
    echo "   $snippet" >&2
    echo "   GitHub automatically closes $target when this text reaches the default branch!" >&2
    echo "   Use 'upstream: $target' or 'tracking: $target' instead (never 'fix:' or 'Upstream fix:')." >&2
    echo "   (Set JJ_ALLOW_EXTERNAL_CLOSE=1 to bypass if intentional.)" >&2
    return 1
}

# Rejects a single commit message (`jj-save`) if it places a closing keyword
# before an external repository issue or PR reference.
jj_check_message_no_accidental_close() {
    [ "${JJ_ALLOW_EXTERNAL_CLOSE:-0}" = "1" ] && return 0
    local msg="${1:-}"
    [ -z "$msg" ] && return 0
    local hits remotes
    remotes=$(jj_github_remotes)
    if ! hits=$(printf '%s\036' "$msg" | jj_scan_external_closes "$remotes"); then
        echo "❌ External-close scanner failed; refusing to commit." >&2
        return 1
    fi
    jj_report_external_close "commit" "$hits"
}

# Fails when an unpushed commit puts a closing keyword (fix, closes, resolved, ...)
# before an issue or PR of a repo that isn't one of our remotes (owner/repo#N or a URL):
# GitHub closes it once the commit lands on the default branch. JJ_ALLOW_EXTERNAL_CLOSE=1 skips.
jj_check_no_accidental_close() {
    [ "${JJ_ALLOW_EXTERNAL_CLOSE:-0}" = "1" ] && return 0

    local revset='mutable() & ~::remote_bookmarks() & ~description(exact:"")'
    local commits
    if ! commits=$(jj log --no-pager -r "$revset" --no-graph -T 'description ++ "\x1e"'); then
        echo "⚠️  Could not list unpushed commits; skipping external-close check." >&2
        return 0
    fi
    [ -z "$commits" ] && return 0

    local hits remotes
    remotes=$(jj_github_remotes)
    if ! hits=$(printf '%s' "$commits" | jj_scan_external_closes "$remotes"); then
        echo "❌ External-close scanner failed; refusing to push." >&2
        return 1
    fi
    jj_report_external_close "push" "$hits"
}
