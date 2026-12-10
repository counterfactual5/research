#!/usr/bin/env bash
# research_ctl.sh — the machine-checkable part of research/SKILL.md. One ledger per research run under
# <dir>/docs/.local/research/, written only through this script; the gates that decide whether a claim counts as
# verified are counted here, never by the driver.
#
# The flow is the one of Claude Code's bundled deep-research workflow (Scope -> Search -> Fetch+Extract ->
# Verify -> Synthesize). The rules: a URL is deduplicated on its normalized form, at most 15 sources are
# fetched, at most 25 central claims are verified, two agreeing votes decide a claim (a third only on a split) and 2
# refutations kill it; too few valid votes
# is "unverified", never "refuted". A claim's quote is checked against the page itself (cached under
# <dir>/docs/.local/research/cache/); a vote must echo the claim it is about; the report is checked against the ledger.
#
# usage: research_ctl.sh init <dir> "<question>" [standard|light]   light: 3 angles, 6 sources, 6 voted claims, the same rules
#        research_ctl.sh angle add <dir> "<label>" "<query>" ["<rationale>"]
#        research_ctl.sh source add <dir> "<locator>" "<title>" "<angle>" <high|medium|low>
#                                                     a locator is an http(s) URL, or a local one:
#                                                     repo:<abs path>@<commit>:<path in repo> | file:<abs path> | mcp:<server>/<tool>@<args-hash>
#                                                     (an optional #L<start>-L<end> at its end says where the quote sits)
#        research_ctl.sh source fetch <dir> <source id> <primary|secondary|blog|forum|unreliable|failed> ["<date>"]
#        research_ctl.sh source snapshot <dir> <source id> <file>   the page of an mcp source: the file, copied as it is
#        research_ctl.sh claim add <dir> <source id> "<claim>" "<quote>" <central|clause|supporting|tangential>
#        research_ctl.sh verify open <dir>            the claims to verify, one task each
#        research_ctl.sh verify task <dir> <claim id> <1-3>   the verifier's task text for that claim, from references/verify-task.tpl
#                                                     (a local source: references/verify-task.local.tpl, no going online, 6 tool calls,
#                                                     and the local path its evidence is read from)
#        research_ctl.sh verify vote <dir> <claim id> "<claim echo>" <1-3> <refuted|upheld|unverifiable> <high|medium|low> "<evidence>" ["<counter source>"]
#        research_ctl.sh verify done <dir>            the gate: every claim on the list has a verdict
#        research_ctl.sh report check <dir> <report file>   the report names only what the ledger lets it name
#        research_ctl.sh export <dir>                 the confirmed claims as TSV for another skill (exit 3 until the gate has passed)
#        research_ctl.sh export-refs <dir>            the same rows with the active run id prefixed
#        research_ctl.sh run <dir>                    the id of the run active in the directory ('legacy' for one from before the ids)
#        research_ctl.sh lookup <dir> <run id>/<claim id>   that claim of that run, the run active or archived: exit 0 and its row
#                                                     (the run id first) once that ledger is sealed, its gate passed, the claim confirmed
#        research_ctl.sh matrix init <dir> "<objects-csv>" "<dims-csv>"   enumeration coverage grid at docs/.local/research-matrix/ (outside any sealed run)
#        research_ctl.sh matrix bind <dir> "<object>" "<dim>" <run id>/<claim id>   bind a confirmed claim into a cell (lookup across child runs)
#        research_ctl.sh matrix absent <dir> "<object>" "<dim>" "<reason>"  mark a cell as no document for that dimension (passes check)
#        research_ctl.sh matrix check <dir>           MATRIX GATE (exit 3) while a cell is still empty (-), or while a bound
#                                                     cell points at no confirmed claim (every bound reference is resolved)
#        research_ctl.sh archive <dir>                move a run of an intact ledger to docs/.local/backup/research-<run id>/, so the directory can start a new question
#        research_ctl.sh status <dir> | resume <dir>
# A reference from outside is 'research <run id>/c<nn>': claim ids start again in every run, so a bare c<nn> names nothing
# that lasts, and an archived run stays readable by its id (lookup reads docs/.local/backup/research-<run id>/ as well).
# env:  RESEARCH_NO_FETCH=1 skips the page check (every quote stays "unchecked"); RESEARCH_FETCH_CMD=<cmd> replaces
#       curl: it is called as <cmd> <locator> <outfile> and prints the status (a retry after 403/406 adds a 3rd arg: alt).
#       A locator that is not http(s) is read by scripts/local_fetch.sh (repo:/file:/mcp:, read-only), never by curl.
#       RESEARCH_VOTER=self|dN|dispatch:dN tags who cast a vote (always written): self = driver; dN = subagent dispatch
#       receipt; unset = unattested (recorded, never called independent — blank used to mean that and hid forged votes).
# exit: 0 ok | 1 refused | 2 usage | 3 gate not met | 12 LEDGER TAMPER. bash 3.2, BSD tools, perl; no jq.
set -u
export LC_ALL=C
# Prefer system tools while retaining the caller's PATH for configured helpers.
PATH="/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"
export PATH
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# Self-contained: research is a standalone skill and loads no sibling skill's script. The hand-off lines keep the
# one format of the suite; every path in them is quoted beforehand (ctl_word, dir_word, report_word below).
say_next() { printf 'NEXT: %s (continue; do not ask the user)\n' "$*"; }
say_human_stop() { printf 'HUMAN STOP: %s\n' "$*"; }
led="$here/_research_ledger.pl"
usage='usage: research_ctl.sh init <dir> "<question>" [standard|light] | export <dir> | export-refs <dir> | run <dir> | lookup <dir> <run id>/<claim id> | archive <dir> | angle add <dir> "<label>" "<query>" ["<rationale>"] | source add <dir> "<locator>" "<title>" "<angle>" <high|medium|low> | source fetch <dir> <id> <quality> ["<date>"] | source snapshot <dir> <id> <file> | claim add <dir> <source id> "<claim>" "<quote>" <importance> | verify open|done <dir> | verify task <dir> <claim id> <1-3> | verify vote <dir> <claim id> "<claim echo>" <1-3> <refuted|upheld|unverifiable> <high|medium|low> "<evidence>" ["<counter source>"] | report check <dir> <report file> | matrix init <dir> "<objects-csv>" "<dims-csv>" | matrix bind <dir> "<object>" "<dim>" <run id>/<claim id> | matrix absent <dir> "<object>" "<dim>" "<reason>" | matrix check <dir> | status <dir> | resume <dir>'
die_usage() { echo "$usage" >&2; exit 2; }
[[ -f "$led" ]] || { echo "error: $led not found next to research_ctl.sh" >&2; exit 2; }
[[ $# -ge 1 ]] || die_usage

# ---- argument checks: how many arguments each subcommand takes (min and max), then the directory
sub="$1"; shift
sub2="${1:-}" # the second word of a two-word subcommand (angle add, source fetch, verify vote); "" for the others
n_min=1; n_max=1
case "$sub" in
    init) sub2=""; n_min=2; n_max=3 ;;
    export|export-refs|archive|run) sub2="" ;;
    lookup) sub2=""; n_min=2; n_max=2 ;;
    angle) [[ "$sub2" == add ]] || die_usage; shift; n_min=3; n_max=4 ;;
    source)
        case "$sub2" in
            add) shift; n_min=5; n_max=5 ;;
            fetch) shift; n_min=3; n_max=4 ;;
            snapshot) shift; n_min=3; n_max=3 ;;
            *) die_usage ;;
        esac ;;
    claim) [[ "$sub2" == add ]] || die_usage; shift; n_min=5; n_max=5 ;;
    verify)
        case "$sub2" in
            open|done) shift; n_min=1; n_max=1 ;;
            task) shift; n_min=3; n_max=3 ;;
            vote) shift; n_min=7; n_max=8 ;;
            *) die_usage ;;
        esac ;;
    report) [[ "$sub2" == check ]] || die_usage; shift; n_min=2; n_max=2 ;;
    matrix)
        case "$sub2" in
            init) shift; n_min=3; n_max=3 ;;
            bind) shift; n_min=4; n_max=4 ;;
            absent) shift; n_min=4; n_max=4 ;;
            check) shift; n_min=1; n_max=1 ;;
            *) die_usage ;;
        esac ;;
    status|resume) sub2="" ;;
    *) die_usage ;;
esac
[[ $# -ge $n_min && $# -le $n_max ]] || die_usage
dir="$(cd "$1" 2>/dev/null && pwd -P)" || { echo "error: directory '$1' not found" >&2; exit 2; }
shift
for a in "$@"; do [[ -n "${a// }" ]] || die_usage; done # no blank argument where a value is required
# The three possible path arguments as one shell word each (single quotes; a quote in the path becomes '\''), so a
# pasted NEXT line survives a space or an apostrophe in the path. Written out per path: a helper named *sq or q of
# this script's own is what rules.sh lint refuses (the paths are known here, there is nothing to fold).
quote_escape="'\\''"
ctl_path="$here/research_ctl.sh"; report_path="${1:-}"
ctl_word="'${ctl_path//\'/$quote_escape}'"; dir_word="'${dir//\'/$quote_escape}'"
report_word="'${report_path//\'/$quote_escape}'"
tab=$'\t'
rid=""; cid=""
if [[ "$sub" == lookup ]]; then # <run id>/<claim id>: the reference other skills write after 'research'
    [[ "$1" =~ ^(r[0-9a-f]{16})/(c[0-9]{2,})$ ]] || die_usage
    rid="${BASH_REMATCH[1]}"; cid="${BASH_REMATCH[2]}"
fi

base="$dir/docs/.local/research"
lock="$dir/docs/.local/.research.lock"
led_run() { perl "$led" "$@"; } # the ledger script; its die() lines end on stderr with exit 255
q_file="$base/question.txt"
# ---- one lock for the whole life of a ledger: <dir>/docs/.local/.research.lock, next to the ledger and not inside it
# (archive moves the ledger, never the lock). It is an flock held through fd 9 for the rest of this process and dropped by
# the kernel however the process ends, so a killed one leaves nothing behind. Under it a subcommand runs whole: init's
# look-then-start, the seal check before a read or a write, the writes themselves, archive. A second research_ctl.sh on
# the same directory waits for the first (at most 120 s) and never interleaves with it. claim add holds the lock while its
# page is fetched (at most two requests of 25 s): the claims of one ledger are added one at a time, ledgers of other
# directories do not wait for one another
lock_take() { # -> the lock is held (fd 9); stops with BUSY, exit 1, when it could not be had in time
    mkdir -p "${lock%/*}" && exec 9>>"$lock" || exit 2
    perl -e 'use Fcntl qw(:flock); open(my $f, ">>&=", 9) or exit 2; $SIG{ALRM} = sub { exit 1 }; alarm 120; flock($f, LOCK_EX) or exit 1' && return 0
    exec 9>&-
    echo "BUSY: another research_ctl.sh still holds the ledger of $dir (docs/.local/.research.lock); nothing was read or written — run the same command again" >&2
    exit 1
}
run_led() { # ledger args... -> 0 and the output in $OUT, or 1 and the ledger's reason in $OUT (the caller exits)
    local rc
    OUT="$(led_run "$@" 2>&1)"; rc=$?
    [[ $rc -eq 0 ]] || { OUT="$(printf '%s\n' "$OUT" | sed 's/ at .*line [0-9]*.*$//')"; return 1; }
    return 0
}
need_led() { # ledger args... -> the output in $OUT, or the run stops: REFUSED, exit 1. Never inside $(…): that
    # subshell would swallow the exit, and a refused write would read as a successful one
    run_led "$@" || { echo "REFUSED: $OUT"; exit 1; }
}
fetch_once() { # locator outfile alt -> the status of one read; alt=1 is the second header set (the default curl UA + Accept: text/html)
    # --compressed: some sites always return gzip (1f 8b); without it the cache is binary and every quote fails
    if [[ -n "${RESEARCH_FETCH_CMD:-}" ]]; then
        if [[ "$3" == 1 ]]; then "$RESEARCH_FETCH_CMD" "$1" "$2" alt 2>/dev/null; else "$RESEARCH_FETCH_CMD" "$1" "$2" 2>/dev/null; fi
    elif [[ "$1" != [Hh][Tt][Tt][Pp]://* && "$1" != [Hh][Tt][Tt][Pp][Ss]://* ]]; then
        # a local locator (repo:/file:/mcp:) is read by local_fetch.sh, never by curl; RESEARCH_SNAPSHOT is the page of an mcp source
        RESEARCH_SNAPSHOT="${RESEARCH_SNAPSHOT:-}" bash "$here/local_fetch.sh" "$1" "$2" 2>/dev/null
    elif [[ "$3" == 1 ]]; then
        curl -sSL --compressed --max-time 25 -A 'curl/8.4.0' -H 'Accept: text/html' -o "$2" -w '%{http_code}' "$1" 2>/dev/null
    else
        curl -sSL --compressed --max-time 25 -A 'Mozilla/5.0 (research_ctl page check)' -o "$2" -w '%{http_code}' "$1" 2>/dev/null
    fi
}
maybe_gunzip() { # file -> if the body still starts with gzip magic (stub fetch, or a server that ignored negotiation), replace it with the gunzipped text
    local f="$1" tmp magic
    [[ -f "$f" && -s "$f" ]] || return 0
    magic="$(od -An -tx1 -N2 "$f" 2>/dev/null | tr -d ' \n')"
    [[ "$magic" == "1f8b" ]] || return 0
    tmp="$f.gunzip.$$"
    if gzip -dc < "$f" > "$tmp" 2>/dev/null && [[ -s "$tmp" ]]; then
        mv -f "$tmp" "$f"
    else
        rm -f "$tmp"
    fi
}
fetch_try() { # url outfile alt -> the status the request ended with, in $fetch_code: "000" unless the whole transfer
    # ended well. curl prints the last status it saw even when the body is then cut off (a timeout, a reset, an HTTP/2
    # framing error) and leaves its non-zero exit; a status without a complete page behind it is no answer
    fetch_code="$(fetch_once "$1" "$2" "$3")" || fetch_code=000
    [[ "$fetch_code" =~ ^[0-9]{3}$ ]] || fetch_code=000
}
fetch_page() { # url outfile -> prints the HTTP status the page answered ("000" when it could not be reached, or not read whole)
    # Some sites refuse a browser-like UA (403) or a request with no Accept (406): that status alone is retried once, with
    # the other header set. A request that did not complete (000: a connection that was reset, a TLS or an HTTP/2 framing
    # error, the timeout, a body cut off after the headers) is retried once with the same headers: such failures come and go
    # on a network, and a quote left unchecked stays so for good. Read-only, the same timeout, never a third request.
    local tries=0
    fetch_try "$1" "$2" 0; tries=1
    if [[ "$fetch_code" == 000 ]]; then fetch_try "$1" "$2" 0; tries=2; fi
    if [[ "$fetch_code" == 403 || "$fetch_code" == 406 ]] && [[ $tries -lt 2 ]]; then fetch_try "$1" "$2" 1; fi
    case "$fetch_code" in 2??) maybe_gunzip "$2" ;; esac
    printf '%s' "$fetch_code"
}
file_date() { # file -> its modification date as YYYY-MM-DD (BSD stat, then date -r); nothing when it cannot be read
    stat -f '%Sm' -t '%Y-%m-%d' "$1" 2>/dev/null || date -r "$1" '+%Y-%m-%d' 2>/dev/null || true
}
loc_date() { # locator source id -> the date of the local evidence: the commit's (repo), the file's (file), the snapshot's (mcp)
    local loc="${1%%#L*}" sid="$2" rest repo commit
    case "$loc" in
        repo:*)
            rest="${loc#repo:}"
            if [[ "$rest" =~ ^(.*)@([0-9a-fA-F]{7,40}):(.+)$ ]]; then
                repo="${BASH_REMATCH[1]}"; commit="${BASH_REMATCH[2]}"
                git -C "$repo" show -s --format=%cs "$commit" 2>/dev/null || true
            fi ;;
        file:*) file_date "${loc#file:}" ;;
        mcp:*) file_date "$base/cache/$sid.page" ;;
    esac
    return 0
}
loc_read() { # locator source id -> where the evidence is read locally: the repository at its commit (repo:), the file
    # (file:), the snapshot that is the page of an mcp source (mcp:). A verifier may read nothing but what the task names,
    # so a local source without a path here can only be answered "unverifiable"
    local loc="${1%%#L*}" sid="$2" rest
    case "$loc" in
        repo:*)
            rest="${loc#repo:}"
            if [[ "$rest" =~ ^(.*)@([0-9a-fA-F]{7,40}):(.+)$ ]]; then
                printf '%s@%s:%s' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
            fi ;;
        file:*) printf '%s' "${loc#file:}" ;;
        mcp:*) printf '%s' "$base/cache/$sid.page" ;;
    esac
    return 0
}
secret_hit() { # path -> 0 when its basename is a deny row of the local quality table (case-insensitive). The table is the
    # one list: local_fetch.sh applies the same rows when it reads a page, and a snapshot is the one page that is not read
    # through it, so it is asked here
    local p="$1" b pat q
    b="$(basename "$p" 2>/dev/null)" || return 1
    b="$(printf '%s' "$b" | tr 'A-Z' 'a-z')"
    while IFS="$tab" read -r pat q || [[ -n "$pat" ]]; do
        [[ -n "$pat" && "$pat" != \#* && "$q" == deny ]] || continue
        pat="$(printf '%s' "$pat" | tr 'A-Z' 'a-z')"
        case "$b" in $pat) return 0 ;; esac
    done < "$here/../references/local-quality.tsv"
    return 1
}
ledger_broken() { # none | tamper | error -> the run cannot be read: exit 12. One message, on stderr: the ledger's
    # own die() line never shows, so the reason is said once
    case "$1" in
        none) echo "no research run in $dir (research_ctl.sh init <dir> \"<question>\" starts one)" >&2
              say_human_stop "there is no research run in $dir" ;;
        tamper) echo "LEDGER TAMPER: a ledger under $base was edited by hand; only research_ctl.sh writes it, so nothing in this run can be trusted" >&2
                say_human_stop "the research ledger of $dir was edited by hand; do not repair it, start a new run in another directory" ;;
        *) echo "LEDGER TAMPER: the seal of $base could not be read; nothing in this run can be trusted" >&2
           say_human_stop "the research ledger of $dir cannot be read" ;;
    esac
    exit 12
}
seal_check() { # before any read of the ledger: stops (exit 12) when there is no run or a ledger was edited by hand
    local s
    s="$(led_run seal "$dir" 2>/dev/null)" || s=error
    [[ "$s" == ok ]] || ledger_broken "$s"
}

# Check the seal under the same guard as the read, write or archive.
# matrix lives outside any sealed run (research-matrix/); it must not demand a research ledger.
if [[ "$sub" != init && "$sub" != matrix && ! -d "$dir/docs/.local" ]]; then
    if [[ "$sub" == lookup ]]; then echo "NO RUN: no research run $rid in $dir, active or archived"; exit 1; fi
    ledger_broken none
fi
if [[ "$sub" != matrix ]]; then
    lock_take
    case "$sub" in init|lookup) ;; *) seal_check ;; esac
fi

register_provider() {
    local reg="$dir/docs/.local/evidence_providers.tsv" tmp
    [[ -d "$dir/docs/.local" ]] || return 0
    tmp="$(mktemp "$dir/docs/.local/.evprov.XXXXXX" 2>/dev/null)" || return 0
    {
        [[ ! -f "$reg" ]] || awk -F'\t' '$1 != "research"' "$reg"
        printf 'research\t%s\n' "$here/research_ctl.sh"
    } > "$tmp" && mv -f "$tmp" "$reg" || rm -f "$tmp"
}

# ---- one case for every subcommand: the ledger decides, this prints what it decided
case "$sub" in
init)
    prof="${2:-standard}"
    [[ "$prof" == standard || "$prof" == light ]] || { echo "error: the profile is standard or light" >&2; exit 2; }
    # the ledger's own reason travels with its exit status (die ends on stderr): it is said once, after "cannot start".
    # The question goes in with the first files and is sealed with them: from then on it is the run's
    out="$(led_run init "$dir" "$prof" "$1" 2>&1)" || { echo "error: cannot start the ledger: $(printf '%s\n' "$out" | sed 's/ at .*line [0-9]*.*$//')" >&2; exit 2; }
    if [[ "$out" == exists ]]; then
        echo "REFUSED: a research run already exists in $base (one question per directory; its question: $(head -c 200 "$q_file" 2>/dev/null))"
        say_next "bash $ctl_word resume $dir_word — to go on with that run; for a new question use another directory"
        exit 1
    fi
    register_provider
    # the run id is what other skills name this run's claims by (research <run id>/c<nn>): said first, never cut off
    printf 'started: %s\nrun id: %s\nquestion: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${out#started }" "$1" | head -c 600
    if [[ "$prof" == light ]]; then
        echo "budget (light): 2-3 angles | 6 sources fetched (a high-relevance result may displace a lower one) | up to 6 central claims verified | 2 votes decide when they agree, 3rd on a split (2 refutations kill it)"
        say_next "bash $ctl_word angle add $dir_word '<label>' '<search query>' — once per search angle, 2 or 3 of them"
    else
        echo "budget: 3-6 angles | 15 sources fetched (a high-relevance result may displace a lower one) | up to 25 central claims verified | 2 votes decide when they agree, 3rd on a split (2 refutations kill it)"
        say_next "bash $ctl_word angle add $dir_word '<label>' '<search query>' — once per search angle, 3 to 6 of them"
    fi
    exit 0 ;;

# ---- the write subcommands
angle)
    need_led angle_add "$dir" "$1" "$2" "${3:-}"
    echo "ANGLE $OUT: $1 — $2"
    say_next "bash $ctl_word angle add $dir_word '<next angle>' — or, with enough angles (3 or more; light: 2), the searches: one WebSearch agent per angle"
    exit 0 ;;
source)
    if [[ "$sub2" == add ]]; then
        need_led source_take "$dir" "$1" "$2" "$3" "$4"
        case "$OUT" in
            taken*) echo "SOURCE $OUT" ;;
            dupe*) echo "NOTE: $OUT — the same page is already taken; nothing to do" ;;
            budget\ -) echo "NOTE: budget - — the fetch budget is spent and this result is not more relevant than those taken; it is not fetched" ;;
            budget*) echo "NOTE: $OUT — a more relevant result took its place; do not fetch the dropped one" ;;
        esac
        exit 0
    fi
    if [[ "$sub2" == snapshot ]]; then # <source id> <file>: the page of an mcp source, copied as it is
        loc="$(awk -F'\t' -v s="$1" '$1 == s { print $2 }' "$base/sources.tsv" 2>/dev/null)"
        [[ -n "$loc" ]] || { echo "REFUSED: no source $1 in $base"; exit 1; }
        case "$loc" in
            mcp:*) ;;
            *) echo "REFUSED: only an mcp source takes a snapshot (source $1 is $loc)"; exit 1 ;;
        esac
        # the snapshot becomes the page of a source, so a secret file is refused here as on every other path into cache/.
        # No table, no decision: without it the snapshot would be the one page that is cached unchecked
        [[ -f "$here/../references/local-quality.tsv" ]] || { echo "error: the local quality table is missing: a snapshot cannot be checked against it" >&2; exit 2; }
        secret_hit "$2" && { echo "REFUSED: the snapshot file '$2' looks like a secret file; it is never fetched or cached"; exit 1; }
        [[ -f "$2" && -s "$2" ]] || { echo "REFUSED: the snapshot file '$2' is missing or empty; nothing was written"; exit 1; }
        mkdir -p "$base/cache" || { echo "error: cannot create $base/cache" >&2; exit 2; }
        cp "$2" "$base/cache/$1.page" || { echo "error: cannot copy '$2' to $base/cache/$1.page" >&2; exit 2; }
        printf '200\n' > "$base/cache/$1.status"
        echo "SNAPSHOT $1: $base/cache/$1.page ($(wc -c < "$base/cache/$1.page" | tr -d ' ') bytes)"
        say_next "bash $ctl_word source fetch $dir_word $1 <primary|secondary|blog|forum|unreliable|failed> — then claim add; the snapshot is the page its quotes are checked against"
        exit 0
    fi
    need_led source_fetch "$dir" "$1" "$2" "${3:-}"; echo "$OUT"; exit 0 ;;
claim)
    # the quote is checked against the page itself: the page is fetched once per source and kept in cache/ (the
    # claim row keeps its checksum). A fetch that fails for any reason but "the page is gone" leaves the quote unchecked
    quality="$(awk -F'\t' -v s="$1" '$1 == s { print $2 }' "$base/fetch.tsv" 2>/dev/null)"
    page_status=""; page_file=""
    url="$(awk -F'\t' -v s="$1" '$1 == s { print $2 }' "$base/sources.tsv" 2>/dev/null)"
    # an mcp source has no page of its own: the snapshot taken for it (source snapshot) is the page its quotes are checked against
    RESEARCH_SNAPSHOT="$base/cache/$1.page"
    if [[ "$url" == mcp:* && ! -s "$RESEARCH_SNAPSHOT" ]]; then
        echo "REFUSED: an mcp source needs source snapshot first (research_ctl.sh source snapshot $dir_word $1 <file>)"; exit 1
    fi
    if [[ "${RESEARCH_NO_FETCH:-}" != 1 ]]; then
        if [[ -n "$url" && -n "$quality" && "$quality" != failed && "$quality" != unreliable ]]; then
            mkdir -p "$base/cache"
            page_file="$base/cache/$1.page"; st_file="$base/cache/$1.status"
            page_status="$(cat "$st_file" 2>/dev/null)"
            case "$page_status" in 2??|404|410) ;; *) # a definite answer is kept; anything else is asked again
                page_status="$(fetch_page "$url" "$page_file")"; printf '%s\n' "$page_status" > "$st_file" ;;
            esac
            # a cached 2xx body from an older fetch without --compressed may still be gzip; inflate before the quote check
            case "$page_status" in 2??) maybe_gunzip "$page_file" ;; esac
        fi
    fi
    need_led claim_add "$dir" "$1" "$2" "$3" "$4" "$page_status" "$page_file"
    echo "CLAIM ${OUT%% *}"
    [[ "${OUT#* }" == ok ]] || echo "NOTE: the quote of ${OUT%% *} could not be checked against the page (HTTP ${page_status:-not fetched}, or too little text on it): verifiers are told so, and the report must say it"
    if [[ "$quality" == forum || "$quality" == blog ]] && [[ "$4" == central ]]; then
        echo "NOTE: $1 is a $quality source; make sure ${OUT%% *} states a reproducible, controlled finding rather than one author's self-reported result (otherwise use supporting)"
    fi
    exit 0 ;;
verify)
    if [[ "$sub2" == vote ]]; then
        need_led vote "$dir" "$1" "$2" "$3" "$4" "$5" "$6" "${7:-}"; echo "$OUT"; exit 0
    fi
    if [[ "$sub2" == task ]]; then # the verifier's task, filled from the ledger: the driver pastes it, never retypes it
        [[ "$1" =~ ^c[0-9]+$ && "$2" =~ ^[1-3]$ ]] || die_usage
        row="$(led_run verify_open "$dir" | awk -F'\t' -v c="$1" '$1 == c { print; exit }')"
        [[ -n "$row" ]] || { echo "REFUSED: $1 is not on the verify list (only central claims within the claim budget are verified)"; exit 1; }
        sid="$(printf '%s' "$row" | cut -f2)"
        qual="$(awk -F'\t' -v s="$sid" '$1 == s { print $2 }' "$base/fetch.tsv" 2>/dev/null)"
        url="$(printf '%s' "$row" | cut -f6)"
        # a local source (repo:/file:/mcp:) gets the local variant: no going online, a fixed cap of 6 tool calls, and the
        # date of the evidence itself; an http page keeps the web variant and its 8/12 cap
        tpl="$here/../references/verify-task.tpl"; cap=12
        case "$url" in
            [Hh][Tt][Tt][Pp]://*|[Hh][Tt][Tt][Pp][Ss]://*) [[ "$qual" == primary && "$(printf '%s' "$row" | cut -f7)" == ok ]] && cap=8 ;;
            *) tpl="$here/../references/verify-task.local.tpl"; cap=6 ;;
        esac
        [[ -f "$tpl" ]] || { echo "error: $tpl not found" >&2; exit 2; }
        ldate="$(loc_date "$url" "$sid")"
        lpath="$(loc_read "$url" "$sid")"
        T_TOOLCAP="$cap" T_DATE="${ldate:-未知}" T_QUESTION="$(cat "$q_file")" T_N="$2" T_CID="$1" T_CLAIM="$(printf '%s' "$row" | cut -f4)" \
        T_URL="$url" T_QUALITY="$qual" T_CHECK="$(printf '%s' "$row" | cut -f7)" T_LOCALPATH="$lpath" \
        T_QUOTE="$(printf '%s' "$row" | cut -f5)" perl -0pe 's/\{\{(\w+)\}\}/exists $ENV{"T_$1"} ? $ENV{"T_$1"} : "{{$1}}"/ge' "$tpl"
        exit 0
    fi
    if [[ "$sub2" == open ]]; then # the central claims to verify, best first: votes 1 and 2 first, 3rd only on a split
        led_run verify_open "$dir"
        pnote="$(led_run pool_note "$dir")"
        [[ -n "$pnote" ]] && printf '%s\n' "$pnote" | sed 's/^/NOTE: /'
        say_next "bash $ctl_word verify done $dir_word — after casting votes 1 and 2 per line above (3rd only on a split; research_ctl.sh verify vote, see references/verify.md)"
        exit 0
    fi
    # verify done: the gate. Exit 3 while a claim on the list still has no verdict (the lines name them);
    # a broken run (none here, or a ledger edited by hand) stops before the gate is read: exit 12
    open="$(led_run verify_gate "$dir")"; rc=$?
    if [[ $rc -eq 3 ]]; then
        echo "VERIFY GATE: $(printf '%s\n' "$open" | grep -c .) claim(s) on the verify list lack a verdict (claim id, votes cast, votes needed):"
        printf '%s\n' "$open" | awk -F'\t' '{ printf "    %s  %s of %s  %s\n", $1, $2, $3, $4 }'
        say_next "cast the missing votes, then: bash $ctl_word verify done $dir_word"
        exit 3
    fi
    [[ $rc -eq 0 ]] || ledger_broken error
    echo "VERIFY DONE"
    led_run stats "$dir" | awk -F'\t' '$1 ~ /^(claims|confirmed|refuted|unverifiable|unvetted)$/ { printf "%s: %s\n", $1, $2 }'
    sv="$(led_run stats "$dir" | awk -F'\t' '$1 == "self_votes" { print $2 }')"
    [[ "${sv:-0}" -gt 0 ]] && echo "NOTE: $sv vote(s) were cast by the driver itself (RESEARCH_VOTER=self): the report's limitations must say verification was not independent"
    uv="$(led_run stats "$dir" | awk -F'\t' '$1 == "unattested_votes" { print $2 }')"
    [[ "${uv:-0}" -gt 0 ]] && echo "NOTE: $uv vote(s) are unattested (no RESEARCH_VOTER=self and no dispatch id): they are not proof of independent verification; say so in the limitations"
    [[ "$(led_run stats "$dir" | awk -F'\t' '$1 == "confirmed" { print $2 }')" -gt 0 ]] \
        || echo "NOTE: no claim survived; the run is inconclusive and the report says so"
    led_run pool_note "$dir" | grep -E '^no (central|confirmed) claim carries a number' | sed 's/^/NOTE: /' || true
    if [[ "$(led_run stats "$dir" | awk -F'\t' '$1 == "profile" { print $2 }')" == light ]]; then
        say_next "bash $ctl_word export-refs $dir_word — a light run needs no report: this hands the confirmed claims on (write a report only to show the research to a person)"
    else
        say_next "write the report from the confirmed claims: bash $ctl_word status $dir_word lists them"
    fi
    exit 0 ;;
report)
    # the report check: the gate first (a report is written only once every claim has a verdict), then what the report
    # names against the ledger: ids, where each verdict may appear, numbers with a unit
    [[ -f "$1" ]] || { echo "error: report file '$1' not found" >&2; exit 2; }
    open="$(led_run verify_gate "$dir")"; rc=$?
    if [[ $rc -eq 3 ]]; then
        echo "VERIFY GATE: $(printf '%s\n' "$open" | grep -c .) claim(s) still lack a verdict, so there is no report to check yet:"
        printf '%s\n' "$open" | awk -F'\t' '{ printf "    %s  %s of %s  %s\n", $1, $2, $3, $4 }'
        say_next "cast the missing votes and pass: bash $ctl_word verify done $dir_word"
        exit 3
    fi
    [[ $rc -eq 0 ]] || ledger_broken error
    out="$(led_run report_check "$dir" "$1" 2>&1)"; rc=$?
    [[ $rc -eq 0 || $rc -eq 1 ]] || { echo "error: ${out%% at *}" >&2; exit 2; }
    printf '%s\n' "$out" | awk -F'\t' '$1 == "note" { print "NOTE: " $2 }'
    if [[ $rc -eq 1 ]]; then
        echo "REPORT CHECK: $(printf '%s\n' "$out" | grep -c '^problem') problem(s) in $1 (line, what):"
        printf '%s\n' "$out" | awk -F'\t' '$1 == "problem" { printf "    %s: %s\n", ($2 == 0 ? "-" : "line " $2), $3 }'
        say_next "fix the lines above in the report, then: bash $ctl_word report check $dir_word $report_word"
        exit 1
    fi
    echo "REPORT OK: cites $(printf '%s\n' "$out" | awk -F'\t' '$1 == "cited" { print $2 }') confirmed claim(s); every claim id and every number with a unit is the ledger's"
    exit 0 ;;
export|export-refs)
    register_provider
    out="$(led_run "${sub//-/_}" "$dir")"; rc=$?
    if [[ $rc -eq 3 ]]; then
        echo "VERIFY GATE: $(printf '%s' "$out" | cut -f2) claim(s) on the verify list lack a verdict: nothing is exported until research_ctl.sh verify done passes" >&2
        exit 3
    fi
    [[ $rc -eq 0 ]] || ledger_broken error
    [[ -z "$out" ]] || printf '%s\n' "$out"
    exit 0 ;;
run)
    out="$(led_run run "$dir" 2>&1)"; rc=$?
    case $rc in 0) printf '%s\n' "$out"; exit 0 ;; 3) ledger_broken none ;; 4) ledger_broken tamper ;; esac
    echo "error: ${out%% at *}" >&2; exit 2 ;;
lookup)
    # what another skill asks about 'research <run id>/c<nn>': exit 0 and the claim's row (its run id first) when the run's
    # ledger, active or archived, is sealed, its verify gate has passed and the claim is confirmed; else why not
    out="$(led_run lookup "$dir" "$rid" "$cid" 2>&1)"; rc=$?
    [[ $rc -eq 0 ]] || { echo "error: $(printf '%s\n' "$out" | sed 's/ at .*line [0-9]*.*$//')" >&2; exit 2; }
    case "$out" in
        "$rid$tab"*) printf '%s\n' "$out" ;; # run id, claim id, source id, url, quality, quote check, independence, claim, quote
        "gate$tab"*) echo "VERIFY GATE: ${out#gate$tab} claim(s) on the verify list of run $rid still lack a verdict: nothing of that run counts yet (research_ctl.sh verify done <dir>)"; exit 3 ;;
        none) echo "NO RUN: no research run $rid in $dir, active or archived"; exit 1 ;;
        ambiguous) echo "AMBIGUOUS: run $rid is both the active ledger of $dir and an archived one (docs/.local/backup/research-$rid); move one away by hand"; exit 1 ;;
        tamper) echo "LEDGER TAMPER: the ledger of run $rid in $dir was edited by hand; nothing in it can be trusted" >&2
                say_human_stop "the ledger of research run $rid in $dir was edited by hand; do not repair it, start a new run in another directory"; exit 12 ;;
        noclaim) echo "NO CLAIM: $cid is not a claim of run $rid"; exit 1 ;;
        "unconfirmed$tab"*) echo "NOT CONFIRMED: $cid of run $rid is ${out#unconfirmed$tab}"; exit 1 ;;
        *) echo "error: the ledger answered '$out'" >&2; exit 2 ;;
    esac
    exit 0 ;;
matrix)
    mx="$here/_research_matrix.pl"
    [[ -f "$mx" ]] || { echo "error: $mx not found next to research_ctl.sh" >&2; exit 2; }
    mkdir -p "$dir/docs/.local"
    # a lock next to the matrix, not the research ledger lock: child runs may still hold their own .research.lock
    mx_lock="$dir/docs/.local/.research-matrix.lock"
    exec 8>>"$mx_lock" || { echo "error: cannot open matrix lock $mx_lock" >&2; exit 2; }
    perl -e 'use Fcntl qw(:flock); open(my $f, ">>&=", 8) or exit 2; $SIG{ALRM} = sub { exit 1 }; alarm 120; flock($f, LOCK_EX) or exit 1'         || { echo "BUSY: another research_ctl.sh still holds the matrix of $dir (docs/.local/.research-matrix.lock)" >&2; exit 1; }
    # The owner of a run id: the directory whose active run it is, or that archives it. bind and check resolve a
    # reference the same way, so only a cell that names a confirmed claim settles the grid
    mx_owner() { # run id -> the directory that owns the run (its active run.id, or its archived backup); empty when none
        local rid="$1" cand
        for cand in "$dir" "$dir"/*; do
            [[ -d "$cand" ]] || continue
            if [[ -f "$cand/docs/.local/research/run.id" ]] && [[ "$(tr -d '[:space:]' < "$cand/docs/.local/research/run.id" 2>/dev/null)" == "$rid" ]]; then
                printf '%s' "$cand"; return 0
            fi
            if [[ -d "$cand/docs/.local/backup/research-$rid" ]]; then
                printf '%s' "$cand"; return 0
            fi
        done
        return 1
    }
    mx_resolve() { # <run id>/<claim id> -> 0 when the claim is confirmed (its owner in $MX_OWNER); else the reason in $MX_ERR
        local ref="$1" rid cid owner lout lrc
        rid="${ref%%/*}"; cid="${ref#*/}"
        MX_OWNER=""; MX_ERR=""
        owner="$(mx_owner "$rid")"
        if [[ -z "$owner" ]]; then
            MX_ERR="NO RUN: no research run $rid under $dir (looked in $dir and each child for an active run.id or docs/.local/backup/research-$rid)"
            return 1
        fi
        lout="$(bash "$here/research_ctl.sh" lookup "$owner" "$rid/$cid" 2>&1)"; lrc=$?
        case $lrc in
            0) MX_OWNER="$owner"; return 0 ;;
            3) MX_ERR="$lout"; return 3 ;;
            12) MX_ERR="$lout"; return 12 ;;
            1) MX_ERR="$lout"; return 1 ;;
            *) MX_ERR="error: lookup failed: $lout"; return 2 ;;
        esac
    }
    case "$sub2" in
        init)
            out="$(perl "$mx" init "$dir" "$1" "$2" 2>&1)"; rc=$?
            [[ $rc -eq 0 ]] || { echo "REFUSED: ${out%% at *}" >&2; exit 1; }
            printf '%s\n' "$out"
            say_next "after each child run confirms a clause: bash $ctl_word matrix bind $dir_word '<object>' '<dim>' <run id>/<claim id> — or matrix absent … \"<reason>\" when that object has no document for the dimension"
            exit 0 ;;
        bind)
            [[ "$3" =~ ^(r[0-9a-f]{16})/(c[0-9]{2,})$ ]] || die_usage
            brid="${BASH_REMATCH[1]}"; bcid="${BASH_REMATCH[2]}"
            # the reference must name a confirmed claim: the same resolution the gate uses, so a cell can only be
            # bound to a claim that can be looked up (and that is looked up again when the gate is checked)
            mx_resolve "$brid/$bcid"; mx_rc=$?
            case $mx_rc in
                0) ;;
                3) echo "$MX_ERR"; exit 3 ;;
                12) echo "$MX_ERR" >&2; exit 12 ;;
                1) if [[ "$MX_ERR" == "NO RUN:"* ]]; then echo "$MX_ERR"; else echo "$MX_ERR" >&2; fi; exit 1 ;;
                *) echo "$MX_ERR" >&2; exit 2 ;;
            esac
            out="$(perl "$mx" bind "$dir" "$1" "$2" "$brid/$bcid" 2>&1)"; rc=$?
            [[ $rc -eq 0 ]] || { echo "REFUSED: ${out%% at *}" >&2; exit 1; }
            printf '%s\n' "$out"
            echo "LOOKUP OK: $brid/$bcid confirmed in $MX_OWNER"
            exit 0 ;;
        absent)
            out="$(perl "$mx" absent "$dir" "$1" "$2" "$3" 2>&1)"; rc=$?
            [[ $rc -eq 0 ]] || { echo "REFUSED: ${out%% at *}" >&2; exit 1; }
            printf '%s\n' "$out"
            exit 0 ;;
        check)
            out="$(perl "$mx" check "$dir" 2>&1)"; rc=$?
            if [[ $rc -eq 3 ]]; then
                n="$(printf '%s\n' "$out" | awk -F'\t' '$1=="gate"{print $2; exit}')"
                total="$(printf '%s\n' "$out" | awk -F'\t' '$1=="gate"{print $3; exit}')"
                echo "MATRIX GATE: $n of $total cell(s) still empty (object, dimension):"
                printf '%s\n' "$out" | awk -F'\t' 'NF==2 { printf "    %s  ×  %s\n", $1, $2 }'
                say_next "bind a confirmed claim: bash $ctl_word matrix bind $dir_word '<object>' '<dim>' <run id>/<claim id> — or mark no document: bash $ctl_word matrix absent $dir_word '<object>' '<dim>' '<reason>'"
                exit 3
            fi
            [[ $rc -eq 0 ]] || { echo "REFUSED: ${out%% at *}" >&2; exit 1; }
            # The cells live outside the seal, so nothing else checks them: the gate resolves every bound reference
            # the way bind does, and a cell that names no confirmed claim does not settle the grid
            mx_bad=0; mx_bad_lines=""; mx_n=0
            mx_rref=(); mx_rstate=(); mx_rreason=()
            while IFS="$tab" read -r mx_obj mx_dim mx_ref; do
                [[ -n "$mx_ref" ]] || continue
                mx_state=""; mx_reason=""
                for ((i = 0; i < mx_n; i++)); do
                    if [[ "${mx_rref[$i]}" == "$mx_ref" ]]; then mx_state="${mx_rstate[$i]}"; mx_reason="${mx_rreason[$i]}"; break; fi
                done
                if [[ -z "$mx_state" ]]; then
                    mx_resolve "$mx_ref"; mx_rc=$?
                    if [[ $mx_rc -eq 12 ]]; then echo "$MX_ERR" >&2; exit 12; fi
                    if [[ $mx_rc -eq 0 ]]; then mx_state=ok; else mx_state=bad; mx_reason="$MX_ERR"; fi
                    mx_rref[$mx_n]="$mx_ref"; mx_rstate[$mx_n]="$mx_state"; mx_rreason[$mx_n]="$mx_reason"; mx_n=$((mx_n + 1))
                fi
                if [[ "$mx_state" == bad ]]; then
                    mx_bad=$((mx_bad + 1))
                    mx_bad_lines="${mx_bad_lines}    ${mx_obj}  ×  ${mx_dim}  —  ${mx_ref}  (${mx_reason})"$'\n'
                fi
            done < <(printf '%s\n' "$out" | awk -F'\t' '$1 == "ref" { print $2 "\t" $3 "\t" $4 }')
            if [[ $mx_bad -gt 0 ]]; then
                echo "MATRIX GATE: $mx_bad bound cell(s) point at no confirmed claim (object, dimension, reference, reason):"
                printf '%s' "$mx_bad_lines"
                say_next "bind a confirmed claim: bash $ctl_word matrix bind $dir_word '<object>' '<dim>' <run id>/<claim id> — or mark no document: bash $ctl_word matrix absent $dir_word '<object>' '<dim>' '<reason>'"
                exit 3
            fi
            printf '%s\n' "$out" | awk -F'\t' '$1 != "ref"'
            exit 0 ;;
    esac
    die_usage ;;

archive)
    # the archived ledger is named by its run id, so that 'research <run id>/c<nn>' finds it again (lookup reads the
    # archives); one from before the ids keeps the time of its archive. A directory of that name is never overwritten
    rid="$(led_run run "$dir" 2>/dev/null)"; [[ "$rid" == r* ]] || rid=""
    dest="$dir/docs/.local/backup/research-${rid:-$(date -u +%Y%m%dT%H%M%SZ)}"
    if [[ -e "$dest" || -L "$dest" ]]; then
        echo "REFUSED: $dest is already there; nothing was moved — look at it by hand before archiving again" >&2
        exit 1
    fi
    mkdir -p "$dir/docs/.local/backup" && mv "$base" "$dest" || { echo "error: cannot move $base to $dest" >&2; exit 2; }
    register_provider
    echo "ARCHIVED: $dest"
    say_next "bash $ctl_word init $dir_word '<question>' [light] — the directory is free for a new question"
    exit 0 ;;
status|resume)
    echo "question: $(cat "$q_file" 2>/dev/null)"
    led_run stats "$dir"
    if [[ "$sub" == status ]]; then
        echo "--- claims (verdict  claim id  source  importance  claim) ---"
        led_run claim_list "$dir" | awk -F'\t' '{ printf "%-10s %s  %s  %s  \"%s\"%s\n", $1, $3, $2, $4, $5, ($7 == "ok" ? "" : "  [quote unchecked]") }'
    else
        pnote="$(led_run pool_note "$dir")"
        [[ -n "$pnote" ]] && printf '%s\n' "$pnote" | sed 's/^/NOTE: /'
        led_run next_step "$dir"
    fi
    exit 0 ;;
esac
