#!/usr/bin/env bash
# local_fetch.sh — the page of a local source (a repository file at a pinned commit, a file on disk, an mcp snapshot),
# read-only, for research_ctl.sh's page check. Same contract as RESEARCH_FETCH_CMD:
#   local_fetch.sh <locator> <outfile> [alt]     stdout: the status only
#     200 the page was read into <outfile> | 404 there is no such file / commit / snapshot | 403 a secret file (nothing
#     is written) | 000 the locator is malformed or the page could not be read. Always exits 0: the status is the answer.
# A repo source is read with `git show <commit>:<path>`: the working tree is never touched and nothing is checked out.
# bash 3.2, BSD tools; no jq, no python.
set -u
export LC_ALL=C
PATH="/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"
export PATH
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
tbl="$here/../references/local-quality.tsv"
tab="$(printf '\t')"

loc="${1:-}"; out="${2:-}"
[[ -n "$loc" && -n "$out" ]] || { echo "usage: local_fetch.sh <locator> <outfile> [alt]" >&2; printf 000; exit 0; }

secret_hit() { # path -> 0 when its basename is a deny row of the local quality table (case-insensitive)
    local p="$1" b pat q
    b="$(basename "$p" 2>/dev/null)" || return 1
    b="$(printf '%s' "$b" | tr 'A-Z' 'a-z')"
    [[ -f "$tbl" ]] || return 1
    while IFS="$tab" read -r pat q || [[ -n "$pat" ]]; do
        [[ -n "$pat" && "$pat" != \#* && "$q" == deny ]] || continue
        pat="$(printf '%s' "$pat" | tr 'A-Z' 'a-z')"
        case "$b" in $pat) return 0 ;; esac
    done < "$tbl"
    return 1
}
refuse_secret() { # path -> 403 on stdout, a line on stderr, and no outfile
    echo "local_fetch: $1 looks like a secret file; it is never fetched or cached" >&2
    printf 403; exit 0
}
not_there() { rm -f "$out"; printf 404; exit 0; }

bare="${loc%%#L*}" # a trailing #L<start>-L<end> only tells the reader where the quote sits
case "$bare" in
    repo:*)
        rest="${bare#repo:}"
        if [[ "$rest" =~ ^(.*)@([0-9a-fA-F]{7,40}):(.+)$ ]]; then
            repo="${BASH_REMATCH[1]}"; commit="${BASH_REMATCH[2]}"; fpath="${BASH_REMATCH[3]}"
        else
            echo "local_fetch: a repo locator must pin a commit (repo:<path>@<commit>:<file>)" >&2
            printf 000; exit 0
        fi
        [[ "$repo" == /* ]] || { echo "local_fetch: the repository path must be absolute" >&2; printf 000; exit 0; }
        secret_hit "$fpath" && refuse_secret "$fpath"
        [[ -d "$repo" ]] || not_there
        git -C "$repo" show "$commit:$fpath" > "$out" 2>/dev/null || not_there
        printf 200; exit 0 ;;
    file:*)
        fpath="${bare#file:}"
        [[ "$fpath" == /* ]] || { echo "local_fetch: the file path must be absolute" >&2; printf 000; exit 0; }
        secret_hit "$fpath" && refuse_secret "$fpath"
        [[ -f "$fpath" && -r "$fpath" ]] || not_there
        cat "$fpath" > "$out" 2>/dev/null || { rm -f "$out"; printf 000; exit 0; }
        printf 200; exit 0 ;;
    mcp:*)
        # an mcp source has no page of its own: research_ctl.sh hands the snapshot it took for that source in
        snap="${RESEARCH_SNAPSHOT:-}"
        [[ -n "$snap" ]] || not_there
        secret_hit "$snap" && refuse_secret "$snap"
        [[ -f "$snap" && -s "$snap" ]] || not_there
        cat "$snap" > "$out" 2>/dev/null || { rm -f "$out"; printf 000; exit 0; }
        printf 200; exit 0 ;;
    *)
        echo "local_fetch: not a local locator: $loc" >&2
        printf 000; exit 0 ;;
esac
