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
#        research_ctl.sh source add <dir> "<url>" "<title>" "<angle>" <high|medium|low>
#        research_ctl.sh source fetch <dir> <source id> <primary|secondary|blog|forum|unreliable|failed> ["<date>"]
#        research_ctl.sh claim add <dir> <source id> "<claim>" "<quote>" <central|supporting|tangential>
#        research_ctl.sh verify open <dir>            the claims to verify, one task each
#        research_ctl.sh verify task <dir> <claim id> <1-3>   the verifier's task text for that claim, from references/verify-task.tpl
#        research_ctl.sh verify vote <dir> <claim id> "<claim echo>" <1-3> <refuted|upheld|unverifiable> <high|medium|low> "<evidence>" ["<counter source>"]
#        research_ctl.sh verify done <dir>            the gate: every claim on the list has a verdict
#        research_ctl.sh report check <dir> <report file>   the report names only what the ledger lets it name
#        research_ctl.sh export <dir>                 the confirmed claims as TSV for another skill (exit 3 until the gate has passed)
#        research_ctl.sh archive <dir>                move a run of an intact ledger to docs/.local/backup/research-<time>/, so the directory can start a new question
#        research_ctl.sh status <dir> | resume <dir>
# env:  RESEARCH_NO_FETCH=1 skips the page check (every quote stays "unchecked"); RESEARCH_FETCH_CMD=<cmd> replaces
#       curl: it is called as <cmd> <url> <outfile> and prints the HTTP status (a retry after 403/406 adds a 3rd arg: alt).
# exit: 0 ok | 1 refused | 2 usage | 3 gate not met | 12 LEDGER TAMPER. bash 3.2, BSD tools, perl; no jq.
set -u
export LC_ALL=C

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
led="$here/_research_ledger.pl"
# shared helpers are used when that library sits next to research (symlinks resolved); without it every gate
# still works, only the hand-off line loses nothing but that environment hardening
r_lib="$(cd "$here/../../lib/scripts" 2>/dev/null && pwd -P)"
[[ -f "$r_lib/_next.sh" ]] || r_lib="${RESEARCH_SHARED_DIR:-}"
[[ -n "$r_lib" && -f "$r_lib/_env.sh" ]] && . "$r_lib/_env.sh"
if [[ -n "$r_lib" && -f "$r_lib/_next.sh" ]]; then . "$r_lib/_next.sh"; fi
usage='usage: research_ctl.sh init <dir> "<question>" [standard|light] | export <dir> | archive <dir> | angle add <dir> "<label>" "<query>" ["<rationale>"] | source add <dir> "<url>" "<title>" "<angle>" <high|medium|low> | source fetch <dir> <id> <quality> ["<date>"] | claim add <dir> <source id> "<claim>" "<quote>" <importance> | verify open|done <dir> | verify task <dir> <claim id> <1-3> | verify vote <dir> <claim id> "<claim echo>" <1-3> <refuted|upheld|unverifiable> <high|medium|low> "<evidence>" ["<counter source>"] | report check <dir> <report file> | status <dir> | resume <dir>'
die_usage() { echo "$usage" >&2; exit 2; }
[[ -f "$led" ]] || { echo "error: $led not found next to research_ctl.sh" >&2; exit 2; }
[[ $# -ge 1 ]] || die_usage

# ---- argument checks: how many arguments each subcommand takes (min and max), then the directory
sub="$1"; shift
sub2="${1:-}" # the second word of a two-word subcommand (angle add, source fetch, verify vote); "" for the others
n_min=1; n_max=1
case "$sub" in
    init) sub2=""; n_min=2; n_max=3 ;;
    export|archive) sub2="" ;;
    angle) [[ "$sub2" == add ]] || die_usage; shift; n_min=3; n_max=4 ;;
    source)
        case "$sub2" in
            add) shift; n_min=5; n_max=5 ;;
            fetch) shift; n_min=3; n_max=4 ;;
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
    status|resume) sub2="" ;;
    *) die_usage ;;
esac
[[ $# -ge $n_min && $# -le $n_max ]] || die_usage
dir="$(cd "$1" 2>/dev/null && pwd -P)" || { echo "error: directory '$1' not found" >&2; exit 2; }
shift
for a in "$@"; do [[ -n "${a// }" ]] || die_usage; done # no blank argument where a value is required

base="$dir/docs/.local/research"
led_run() { perl "$led" "$@"; } # the ledger script; its die() lines end on stderr with exit 255
q_file="$base/question.txt"
lock_take() { # one writer at a time: the ledger files are rewritten whole, so two writes at once would lose a row.
    # mkdir is atomic; a writer holds the lock for milliseconds, so one that is still there after 10 s is a crashed run.
    # The ledger directory is there: every caller has passed seal_check. Were it missing, mkdir below would fail forever
    # and this would wait forever, so that case is refused here too, never waited for
    [[ -d "$base" ]] || { echo "error: no research ledger in $base (research_ctl.sh init <dir> \"<question>\" starts one)" >&2; exit 12; }
    local i=0
    until mkdir "$base/.lock" 2>/dev/null; do
        i=$((i + 1))
        if [[ $i -ge 100 ]]; then rmdir "$base/.lock" 2>/dev/null; i=0; fi
        sleep 0.1
    done
}
run_led() { # ledger args... -> 0 and the output in $OUT, or 1 and the ledger's reason in $OUT (the caller exits)
    local w=0 rc
    case "$1" in angle_add|source_take|source_fetch|claim_add|vote) w=1 ;; esac
    [[ $w -eq 1 ]] && lock_take
    OUT="$(led_run "$@" 2>&1)"; rc=$?
    [[ $w -eq 1 ]] && rmdir "$base/.lock" 2>/dev/null
    [[ $rc -eq 0 ]] || { OUT="$(printf '%s\n' "$OUT" | sed 's/ at .*line [0-9]*.*$//')"; return 1; }
    return 0
}
need_led() { # ledger args... -> the output in $OUT, or the run stops: REFUSED, exit 1. Never inside $(…): that
    # subshell would swallow the exit, and a refused write would read as a successful one
    run_led "$@" || { echo "REFUSED: $OUT"; exit 1; }
}
fetch_once() { # url outfile alt -> the HTTP status of one request; alt=1 is the second header set (the default curl UA + Accept: text/html)
    if [[ -n "${RESEARCH_FETCH_CMD:-}" ]]; then
        if [[ "$3" == 1 ]]; then "$RESEARCH_FETCH_CMD" "$1" "$2" alt 2>/dev/null; else "$RESEARCH_FETCH_CMD" "$1" "$2" 2>/dev/null; fi
    elif [[ "$3" == 1 ]]; then
        curl -sSL --max-time 25 -A 'curl/8.4.0' -H 'Accept: text/html' -o "$2" -w '%{http_code}' "$1" 2>/dev/null
    else
        curl -sSL --max-time 25 -A 'Mozilla/5.0 (research_ctl page check)' -o "$2" -w '%{http_code}' "$1" 2>/dev/null
    fi
}
fetch_page() { # url outfile -> prints the HTTP status the page answered ("000" when it could not be reached)
    # Some sites refuse a browser-like UA (403) or a request with no Accept (406): that status alone is retried once, with
    # the other header set. Read-only, the same timeout, never a third request.
    local code=""
    code="$(fetch_once "$1" "$2" 0)"
    if [[ "$code" == 403 || "$code" == 406 ]]; then code="$(fetch_once "$1" "$2" 1)"; fi
    [[ "$code" =~ ^[0-9]{3}$ ]] || code=000
    printf '%s' "$code"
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

# ---- every subcommand but init reads the run, so each one checks the seal first: with no run here, or on a ledger
# edited by hand, it stops with exit 12 (ledger_broken says why, once). Before a write this comes before the lock:
# lock_take waits for the ledger directory, and in one that is not there it would wait forever; and a write into a
# hand-edited ledger then stops the way a read does, not as an ordinary refusal (exit 1), which is how the ledger's
# own check would report it
[[ "$sub" == init ]] || seal_check

# ---- one case for every subcommand: the ledger decides, this prints what it decided
case "$sub" in
init)
    prof="${2:-standard}"
    [[ "$prof" == standard || "$prof" == light ]] || { echo "error: the profile is standard or light" >&2; exit 2; }
    # the ledger's own reason travels with its exit status (die ends on stderr): it is said once, after "cannot start"
    out="$(led_run init "$dir" "$prof" 2>&1)" || { echo "error: cannot start the ledger: $(printf '%s\n' "$out" | sed 's/ at .*line [0-9]*.*$//')" >&2; exit 2; }
    if [[ "$out" == exists ]]; then
        echo "REFUSED: a research run already exists in $base (one question per directory; its question: $(head -c 200 "$q_file" 2>/dev/null))"
        say_next "bash $(sq "$here/research_ctl.sh") resume $(sq "$dir") — to go on with that run; for a new question use another directory"
        exit 1
    fi
    printf '%s\n' "$1" > "$q_file"
    printf 'started: %s\nquestion: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" | head -c 600
    if [[ "$prof" == light ]]; then
        echo "budget (light): 2-3 angles | 6 sources fetched (a high-relevance result may displace a lower one) | up to 6 central claims verified | 2 votes decide when they agree, 3rd on a split (2 refutations kill it)"
        say_next "bash $(sq "$here/research_ctl.sh") angle add $(sq "$dir") '<label>' '<search query>' — once per search angle, 2 or 3 of them"
    else
        echo "budget: 3-6 angles | 15 sources fetched (a high-relevance result may displace a lower one) | up to 25 central claims verified | 2 votes decide when they agree, 3rd on a split (2 refutations kill it)"
        say_next "bash $(sq "$here/research_ctl.sh") angle add $(sq "$dir") '<label>' '<search query>' — once per search angle, 3 to 6 of them"
    fi
    exit 0 ;;

# ---- the write subcommands
angle)
    need_led angle_add "$dir" "$1" "$2" "${3:-}"
    echo "ANGLE $OUT: $1 — $2"
    say_next "bash $(sq "$here/research_ctl.sh") angle add $(sq "$dir") '<next angle>' — or, with enough angles (3 or more; light: 2), the searches: one WebSearch agent per angle"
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
    need_led source_fetch "$dir" "$1" "$2" "${3:-}"; echo "$OUT"; exit 0 ;;
claim)
    # the quote is checked against the page itself: the page is fetched once per source and kept in cache/ (the
    # claim row keeps its checksum). A fetch that fails for any reason but "the page is gone" leaves the quote unchecked
    quality="$(awk -F'\t' -v s="$1" '$1 == s { print $2 }' "$base/fetch.tsv" 2>/dev/null)"
    page_status=""; page_file=""
    if [[ "${RESEARCH_NO_FETCH:-}" != 1 ]]; then
        url="$(awk -F'\t' -v s="$1" '$1 == s { print $2 }' "$base/sources.tsv" 2>/dev/null)"
        if [[ -n "$url" && -n "$quality" && "$quality" != failed && "$quality" != unreliable ]]; then
            mkdir -p "$base/cache"
            page_file="$base/cache/$1.page"; st_file="$base/cache/$1.status"
            page_status="$(cat "$st_file" 2>/dev/null)"
            case "$page_status" in 2??|404|410) ;; *) # a definite answer is kept; anything else is asked again
                page_status="$(fetch_page "$url" "$page_file")"; printf '%s\n' "$page_status" > "$st_file" ;;
            esac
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
        tpl="$here/../references/verify-task.tpl"
        [[ -f "$tpl" ]] || { echo "error: $tpl not found" >&2; exit 2; }
        row="$(led_run verify_open "$dir" | awk -F'\t' -v c="$1" '$1 == c { print; exit }')"
        [[ -n "$row" ]] || { echo "REFUSED: $1 is not on the verify list (only central claims within the claim budget are verified)"; exit 1; }
        sid="$(printf '%s' "$row" | cut -f2)"
        qual="$(awk -F'\t' -v s="$sid" '$1 == s { print $2 }' "$base/fetch.tsv" 2>/dev/null)"
        cap=12; [[ "$qual" == primary && "$(printf '%s' "$row" | cut -f7)" == ok ]] && cap=8 # a primary source whose quote was found on its page needs less looking
        T_TOOLCAP="$cap" T_QUESTION="$(cat "$q_file")" T_N="$2" T_CID="$1" T_CLAIM="$(printf '%s' "$row" | cut -f4)" \
        T_URL="$(printf '%s' "$row" | cut -f6)" T_QUALITY="$qual" T_CHECK="$(printf '%s' "$row" | cut -f7)" \
        T_QUOTE="$(printf '%s' "$row" | cut -f5)" perl -0pe 's/\{\{(\w+)\}\}/exists $ENV{"T_$1"} ? $ENV{"T_$1"} : "{{$1}}"/ge' "$tpl"
        exit 0
    fi
    if [[ "$sub2" == open ]]; then # the central claims to verify, best first: votes 1 and 2 first, 3rd only on a split
        led_run verify_open "$dir"
        pnote="$(led_run pool_note "$dir")"
        [[ -n "$pnote" ]] && printf '%s\n' "$pnote" | sed 's/^/NOTE: /'
        say_next "bash $(sq "$here/research_ctl.sh") verify done $(sq "$dir") — after casting votes 1 and 2 per line above (3rd only on a split; research_ctl.sh verify vote, see references/verify.md)"
        exit 0
    fi
    # verify done: the gate. Exit 3 while a claim on the list still has no verdict (the lines name them);
    # a broken run (none here, or a ledger edited by hand) stops before the gate is read: exit 12
    open="$(led_run verify_gate "$dir")"; rc=$?
    if [[ $rc -eq 3 ]]; then
        echo "VERIFY GATE: $(printf '%s\n' "$open" | grep -c .) claim(s) on the verify list lack a verdict (claim id, votes cast, votes needed):"
        printf '%s\n' "$open" | awk -F'\t' '{ printf "    %s  %s of %s  %s\n", $1, $2, $3, $4 }'
        say_next "cast the missing votes, then: bash $(sq "$here/research_ctl.sh") verify done $(sq "$dir")"
        exit 3
    fi
    [[ $rc -eq 0 ]] || ledger_broken error
    echo "VERIFY DONE"
    led_run stats "$dir" | awk -F'\t' '$1 ~ /^(claims|confirmed|refuted|unverifiable|unvetted)$/ { printf "%s: %s\n", $1, $2 }'
    sv="$(led_run stats "$dir" | awk -F'\t' '$1 == "self_votes" { print $2 }')"
    [[ "${sv:-0}" -gt 0 ]] && echo "NOTE: $sv vote(s) were cast by the driver itself (RESEARCH_VOTER=self): the report's limitations must say verification was not independent"
    [[ "$(led_run stats "$dir" | awk -F'\t' '$1 == "confirmed" { print $2 }')" -gt 0 ]] \
        || echo "NOTE: no claim survived; the run is inconclusive and the report says so"
    say_next "write the report from the confirmed claims: bash $(sq "$here/research_ctl.sh") status $(sq "$dir") lists them"
    exit 0 ;;
report)
    # the report check: the gate first (a report is written only once every claim has a verdict), then what the report
    # names against the ledger: ids, where each verdict may appear, numbers with a unit
    [[ -f "$1" ]] || { echo "error: report file '$1' not found" >&2; exit 2; }
    open="$(led_run verify_gate "$dir")"; rc=$?
    if [[ $rc -eq 3 ]]; then
        echo "VERIFY GATE: $(printf '%s\n' "$open" | grep -c .) claim(s) still lack a verdict, so there is no report to check yet:"
        printf '%s\n' "$open" | awk -F'\t' '{ printf "    %s  %s of %s  %s\n", $1, $2, $3, $4 }'
        say_next "cast the missing votes and pass: bash $(sq "$here/research_ctl.sh") verify done $(sq "$dir")"
        exit 3
    fi
    [[ $rc -eq 0 ]] || ledger_broken error
    out="$(led_run report_check "$dir" "$1" 2>&1)"; rc=$?
    [[ $rc -eq 0 || $rc -eq 1 ]] || { echo "error: ${out%% at *}" >&2; exit 2; }
    printf '%s\n' "$out" | awk -F'\t' '$1 == "note" { print "NOTE: " $2 }'
    if [[ $rc -eq 1 ]]; then
        echo "REPORT CHECK: $(printf '%s\n' "$out" | grep -c '^problem') problem(s) in $1 (line, what):"
        printf '%s\n' "$out" | awk -F'\t' '$1 == "problem" { printf "    %s: %s\n", ($2 == 0 ? "-" : "line " $2), $3 }'
        say_next "fix the lines above in the report, then: bash $(sq "$here/research_ctl.sh") report check $(sq "$dir") $(sq "$1")"
        exit 1
    fi
    echo "REPORT OK: cites $(printf '%s\n' "$out" | awk -F'\t' '$1 == "cited" { print $2 }') confirmed claim(s); every claim id and every number with a unit is the ledger's"
    exit 0 ;;
export)
    out="$(led_run export "$dir")"; rc=$?
    if [[ $rc -eq 3 ]]; then
        echo "VERIFY GATE: $(printf '%s' "$out" | cut -f2) claim(s) on the verify list lack a verdict: nothing is exported until research_ctl.sh verify done passes" >&2
        exit 3
    fi
    [[ $rc -eq 0 ]] || ledger_broken error
    [[ -z "$out" ]] || printf '%s\n' "$out"
    exit 0 ;;
archive)
    dest="$dir/docs/.local/backup/research-$(date -u +%Y%m%dT%H%M%SZ)"
    mkdir -p "$dir/docs/.local/backup" && mv "$base" "$dest" || { echo "error: cannot move $base to $dest" >&2; exit 2; }
    echo "ARCHIVED: $dest"
    say_next "bash $(sq "$here/research_ctl.sh") init $(sq "$dir") '<question>' [light] — the directory is free for a new question"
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
