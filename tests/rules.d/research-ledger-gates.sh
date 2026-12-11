# research-ledger-gates.sh — the gates that hold when the driver is careless: a quote with nothing to check, a
# clause claim that is not its own quote, a part of a quote nobody checked, one verifier voting twice, and a file in a
# repository written two ways. The rules are the script's, so every case here is a refusal (exit 1) or a label that
# claims no more than the ledger knows.
# Sourced by tests/run.sh inside main(): uses its fixtures. Its own helpers (rlg_*) and its own offline page stub, so
# it stands on its own whatever order the rule files are read in.

rlg_ctl() { printf '%s\n' "$tmp_root/skills/research/scripts/research_ctl.sh"; }
rlg_new() { # -> a fresh empty directory (a run is started by the caller, so that run's OUT and RC stay in this shell)
    local d; d="$(tmp_dir research-gates)" || exit 2
    mkdir -p "$d"
    printf '%s\n' "$d"
}
rlg_src() { # dir locator [relevance] -> the source id
    run bash "$(rlg_ctl)" source add "$1" "$2" "a title" "an angle" "${3:-high}"
    printf '%s\n' "$OUT" | sed -n 's/^SOURCE taken \(s[0-9]*\).*/\1/p'
}
rlg_claim() { # dir source id claim quote importance -> the claim id
    run bash "$(rlg_ctl)" claim add "$1" "$2" "$3" "$4" "$5"
    printf '%s\n' "$OUT" | sed -n 's/^CLAIM \(c[0-9]*\).*/\1/p'
}
rlg_text() { sed -n "/^$2[^0-9]/p" "$1/docs/.local/research/claims.tsv" | cut -f4; } # dir claim id -> the claim's text
rlg_votes() { # dir claim id verdict vote number... -> one vote of that verdict per number given (honours RESEARCH_VOTER)
    local d="$1" c="$2" v="$3"; shift 3
    local n; for n in "$@"; do run bash "$(rlg_ctl)" verify vote "$d" "$c" "$(rlg_text "$d" "$c")" "$n" "$v" high "reason $n"; done
}

if want research-ledger-gates; then
group "research-ledger-gates: a quote with nothing to check, a clause that is not its quote, one voter one vote, a repo path written two ways"
need_skill research

# the page the quotes are checked against: it is read by the stub below, never from the network
rlg_fx="$(tmp_dir research-gates-fixture)" || exit 2; mkdir -p "$rlg_fx"
cat > "$rlg_fx/page.html" <<'PAGE'
<html><head><title>Annual report 2024</title></head><body>
<h1>Annual report</h1>
<p>Revenue grew 10% in 2024 according to the annual report filed with the regulator. The retention window is 15 days
after the arrears are settled, and it is not extended by the type of storage. The audit record is kept for seven years and
the summary is published every quarter, so that a reader can check the figures against the filings themselves.</p>
<p>保留期限为删除后十五天，且不会因账号欠费而延长，也不随存储类型变化，该条款适用于所有区域。</p>
</body></html>
PAGE
cat > "$rlg_fx/fetch.sh" <<'STUB'
#!/usr/bin/env bash
cat "$RLG_PAGE" > "$2"; printf 200
STUB
chmod +x "$rlg_fx/fetch.sh"
export RESEARCH_FETCH_CMD="$rlg_fx/fetch.sh" RLG_PAGE="$rlg_fx/page.html"

rlg_quote="Revenue grew 10% in 2024 according to the annual report filed with the regulator."

# ---- a quote with no text to check is refused: an ellipsis is not a quote, and a claim resting on one would be
# confirmed by a check that checked nothing
d="$(rlg_new)"; run bash "$(rlg_ctl)" init "$d" "the gates of a careless driver"
s="$(rlg_src "$d" "https://gates.example.com/report")"
run bash "$(rlg_ctl)" source fetch "$d" "$s" primary
run bash "$(rlg_ctl)" claim add "$d" "$s" "the revenue grew" "..." clause
expect_rc "a quote of nothing but ellipses is refused" 1
expect_out "... and says what a quote is" "the quote has no text to check against the page"
run bash "$(rlg_ctl)" claim add "$d" "$s" "the revenue grew" "…" clause
expect_rc "the one-character ellipsis is refused as well" 1
expect_out "... with the same reason" "the quote has no text to check against the page"
run bash "$(rlg_ctl)" claim add "$d" "$s" "the revenue grew" "***" clause
expect_rc "a quote that is only markup is refused too: nothing to check" 1
expect_out "... with the same reason" "the quote has no text to check against the page"
expect_eq "... and nothing was written to the ledger" "$(grep -c . "$d/docs/.local/research/claims.tsv")" "0"
run bash "$(rlg_ctl)" status "$d"
expect_eq "... and no claim is confirmed out of nothing" "$(printf '%s\n' "$OUT" | grep -c '^confirmed[[:blank:]]*0$')" "1"

# ---- a clause claim must be a verbatim part of its quote: nobody votes on a clause, so the quote is all there is
d="$(rlg_new)"; run bash "$(rlg_ctl)" init "$d" "the gates of a careless driver"
s="$(rlg_src "$d" "https://gates.example.com/report")"
run bash "$(rlg_ctl)" source fetch "$d" "$s" primary
run bash "$(rlg_ctl)" claim add "$d" "$s" "the page says the revenue grew" "$rlg_quote" clause
expect_rc "a clause that paraphrases its quote is refused" 1
expect_out "... and says the claim must be a verbatim part of its quote" "a clause claim must be a verbatim part of its quote"
run bash "$(rlg_ctl)" claim add "$d" "$s" "$rlg_quote, therefore the company is financially healthy" "$rlg_quote" clause
expect_rc "a clause that draws an inference from its quote is refused" 1
expect_out "... with the same reason" "a clause claim must be a verbatim part of its quote"
run bash "$(rlg_ctl)" claim add "$d" "$s" "The retention window is 15 days" "$rlg_quote" clause
expect_rc "a clause about something else is refused" 1
expect_out "... with the same reason" "a clause claim must be a verbatim part of its quote"
run bash "$(rlg_ctl)" claim add "$d" "$s" "因此保留期限为删除后十五天" "保留期限为删除后十五天，且不会因账号欠费而延长" clause
expect_rc "the same rule in Chinese: a claim that is not a part of its quote is refused" 1
expect_out "... with the same reason" "a clause claim must be a verbatim part of its quote"
run bash "$(rlg_ctl)" claim add "$d" "$s" "Revenue grew 10% in 2024" "$rlg_quote" clause
expect_rc "a clause that is a verbatim part of its quote is taken" 0
run bash "$(rlg_ctl)" status "$d"
expect_eq "... and it is confirmed by its quote alone, without a vote" "$(printf '%s\n' "$OUT" | grep -c '^confirmed[[:blank:]]*1$')" "1"

# ---- punctuation is not compared: a clause that differs from its quote only in a comma or a full stop still has the
# source's own words, so it is not a paraphrase
d="$(rlg_new)"; run bash "$(rlg_ctl)" init "$d" "the gates of a careless driver"
s="$(rlg_src "$d" "https://gates.example.com/report")"
run bash "$(rlg_ctl)" source fetch "$d" "$s" primary
run bash "$(rlg_ctl)" claim add "$d" "$s" "Revenue grew 10% in 2024 according to the annual report filed with the regulator" "$rlg_quote" clause
expect_rc "a clause that differs from its quote only in the full stop is taken: the words are the source's own" 0
run bash "$(rlg_ctl)" claim add "$d" "$s" "保留期限为删除后十五天" "保留期限为删除后十五天，且不会因账号欠费而延长" clause
expect_rc "the same in Chinese: a claim that differs only in the comma is taken" 0
run bash "$(rlg_ctl)" status "$d"
expect_eq "... and both are confirmed by their quote alone" "$(printf '%s\n' "$OUT" | grep -c '^confirmed[[:blank:]]*2$')" "1"

# ---- every part of a quote is checked against the page, the short ones included: an unchecked part is a part the
# report may quote and that nobody ever verified
d="$(rlg_new)"; run bash "$(rlg_ctl)" init "$d" "the gates of a careless driver"
s="$(rlg_src "$d" "https://gates.example.com/report")"
run bash "$(rlg_ctl)" source fetch "$d" "$s" primary
run bash "$(rlg_ctl)" claim add "$d" "$s" "the company grew 99% in 2024" "99% ... $rlg_quote" clause
expect_rc "a part of the quote that is not on the page is refused, even when the other part is" 1
expect_out "... and says the quote is not on the page" "the quote is not on the page of source $s"
run bash "$(rlg_ctl)" claim add "$d" "$s" "the revenue" "$rlg_quote ... 99%" clause
expect_rc "a short part is checked too: it is not skipped for being short" 1
expect_out "... with the same reason" "the quote is not on the page of source $s"
run bash "$(rlg_ctl)" claim add "$d" "$s" "the revenue" "Revenue grew 10% ... the regulator." central
expect_rc "a quote whose parts are all on the page is taken" 0
expect_no_out "... and needs no note: the quote was found" "NOTE:"

# ---- one voter, one vote per claim: the two votes that settle a claim must come from two different verifiers
d="$(rlg_new)"; run bash "$(rlg_ctl)" init "$d" "the gates of a careless driver"
s="$(rlg_src "$d" "https://gates.example.com/report")"
run bash "$(rlg_ctl)" source fetch "$d" "$s" primary
c="$(rlg_claim "$d" "$s" "revenue grew 10% in 2024" "$rlg_quote" central)"
RESEARCH_VOTER=d1 run bash "$(rlg_ctl)" verify vote "$d" "$c" "revenue grew 10%" 1 upheld high "checked the page"
expect_rc "the first vote of a verifier is taken" 0
RESEARCH_VOTER=d1 run bash "$(rlg_ctl)" verify vote "$d" "$c" "revenue grew 10%" 2 upheld high "checked the page again"
expect_rc "the same verifier cannot vote twice on the same claim" 1
expect_out "... and says the rule" "one voter, one vote per claim"
expect_out "... and names the voter" "the voter dispatch:d1 already voted on $c"
RESEARCH_VOTER=dispatch:d1 run bash "$(rlg_ctl)" verify vote "$d" "$c" "revenue grew 10%" 2 upheld high "checked the page again"
expect_rc "the dispatch: prefix names the same verifier" 1
expect_eq "... and only the first vote is in the ledger" "$(grep -c "^$c" "$d/docs/.local/research/votes.tsv")" "1"
run bash "$(rlg_ctl)" verify vote "$d" "$c" "revenue grew 10%" 2 upheld high "an anonymous vote"
expect_rc "an anonymous vote is still allowed: nothing shows it is the same person" 0
run bash "$(rlg_ctl)" verify vote "$d" "$c" "revenue grew 10%" 3 upheld high "another anonymous vote"
expect_rc "... and a second anonymous one too" 0
run bash "$(rlg_ctl)" status "$d"
expect_eq "... and the run stays unattested: an anonymous vote proves nothing" "$(printf '%s\n' "$OUT" | grep -c '^independence.*unattested$')" "1"

# ---- the driver checking the claim itself twice (a host with no subagents to dispatch): a disclosure, not a gate.
# It must not be refused, and it must never be called attested
d="$(rlg_new)"; run bash "$(rlg_ctl)" init "$d" "no subagents here"
s="$(rlg_src "$d" "https://gates.example.com/self")"
run bash "$(rlg_ctl)" source fetch "$d" "$s" primary
c="$(rlg_claim "$d" "$s" "the retention window is 15 days" "The retention window is 15 days after the arrears are settled" central)"
RESEARCH_VOTER=self run bash "$(rlg_ctl)" verify vote "$d" "$c" "$(rlg_text "$d" "$c")" 1 upheld high "first pass"
expect_rc "the driver's own first vote is taken" 0
RESEARCH_VOTER=self run bash "$(rlg_ctl)" verify vote "$d" "$c" "$(rlg_text "$d" "$c")" 2 upheld high "second pass"
expect_rc "the driver may check a claim itself twice when it has no subagents to dispatch" 0
run bash "$(rlg_ctl)" verify done "$d"
expect_rc "... and the gate passes" 0
expect_out "... and says the driver cast the votes" "were cast by the driver itself"
run bash "$(rlg_ctl)" export "$d"
expect_out "... and the claim is exported as self" "^$c	$s	.*	self	"
expect_no_out "... and never as attested" "^$c	$s	.*	attested	"

# ---- one dispatch id is not two verifiers: the old "the same voter twice" shape is not attested any more
d="$(rlg_new)"; run bash "$(rlg_ctl)" init "$d" "the gates of a careless driver"
s="$(rlg_src "$d" "https://gates.example.com/report")"
run bash "$(rlg_ctl)" source fetch "$d" "$s" primary
c="$(rlg_claim "$d" "$s" "revenue grew 10% in 2024" "$rlg_quote" central)"
RESEARCH_VOTER=d1 run bash "$(rlg_ctl)" verify vote "$d" "$c" "revenue grew 10%" 1 upheld high "checked the page"
RESEARCH_VOTER=d1 run bash "$(rlg_ctl)" verify vote "$d" "$c" "revenue grew 10%" 2 upheld high "checked the page again"
expect_rc "the second vote of the same verifier is refused" 1
run bash "$(rlg_ctl)" status "$d"
expect_eq "one dispatch id is not two verifiers: the run is not attested" "$(printf '%s\n' "$OUT" | grep -c '^independence.*single-dispatch$')" "1"
expect_eq "... and it is not called attested either" "$(printf '%s\n' "$OUT" | grep -c '^independence.*attested$')" "0"
run bash "$(rlg_ctl)" verify done "$d"
expect_rc "... and one vote does not settle the claim" 3

# ---- two different dispatch ids still settle a claim, and that is what attested means
d="$(rlg_new)"; run bash "$(rlg_ctl)" init "$d" "the gates of a careless driver"
s="$(rlg_src "$d" "https://gates.example.com/report")"
run bash "$(rlg_ctl)" source fetch "$d" "$s" primary
c="$(rlg_claim "$d" "$s" "revenue grew 10% in 2024" "$rlg_quote" central)"
RESEARCH_VOTER=d1 run bash "$(rlg_ctl)" verify vote "$d" "$c" "revenue grew 10%" 1 upheld high "checked the page"
RESEARCH_VOTER=d2 run bash "$(rlg_ctl)" verify vote "$d" "$c" "revenue grew 10%" 2 upheld high "checked a counter search"
run bash "$(rlg_ctl)" verify done "$d"
expect_rc "two verifiers settle the claim" 0
run bash "$(rlg_ctl)" export "$d"
expect_rc "the export follows the gate" 0
expect_eq "... and the claim is attested: two different dispatch ids" "$(printf '%s\n' "$OUT" | grep "^$c" | cut -f6)" "attested"
run bash "$(rlg_ctl)" status "$d"
expect_eq "... and the run is attested" "$(printf '%s\n' "$OUT" | grep -c '^independence.*attested$')" "1"

# ---- one file in a repository is one source: the path is normalised before it is deduplicated
rlg_repo="$(tmp_dir research-gates-repo)" || exit 2; mkdir -p "$rlg_repo/docs"
printf 'the retention window is 15 days\n' > "$rlg_repo/docs/a.md"
git -C "$rlg_repo" init -q; git -C "$rlg_repo" config user.email t@t; git -C "$rlg_repo" config user.name t
git -C "$rlg_repo" add -A; git -C "$rlg_repo" commit -qm "a document"
rlg_head="$(git -C "$rlg_repo" rev-parse HEAD)"
d="$(rlg_new)"; run bash "$(rlg_ctl)" init "$d" "the gates of a careless driver"
run bash "$(rlg_ctl)" source add "$d" "repo:$rlg_repo@$rlg_head:docs/a.md" "a document" "an angle" high
expect_rc "a repo source is taken" 0
expect_out "... with its id" "SOURCE taken s01"
run bash "$(rlg_ctl)" source add "$d" "repo:$rlg_repo@$rlg_head:docs/../docs/a.md" "a document" "an angle" high
expect_rc "the same file written with a .. in it is not a second source" 0
expect_out "... it is a dupe" "NOTE: dupe s01"
run bash "$(rlg_ctl)" source add "$d" "repo:$rlg_repo@$rlg_head:./docs/a.md" "a document" "an angle" high
expect_out "a leading ./ is the same file too" "NOTE: dupe s01"
run bash "$(rlg_ctl)" source add "$d" "repo:$rlg_repo@$rlg_head:docs/../../docs/a.md" "a document" "an angle" high
expect_rc "a path that climbs above the repository root is refused" 1
expect_out "... and says so" "the path climbs above the repository root"
expect_eq "one file, one source: the ledger holds one row" "$(grep -c '^s01' "$d/docs/.local/research/sources.tsv")" "1"
expect_eq "... and its locator is the normalised one" "$(cut -f2 "$d/docs/.local/research/sources.tsv")" "repo:$rlg_repo@$rlg_head:docs/a.md"

# ---- a claim nobody could verify does not sit in the sources section either: the ids there are the report's own
# evidence, and an unverifiable claim is no evidence (it is not a refutation either: it belongs in the limitations)
d="$(rlg_new)"; run bash "$(rlg_ctl)" init "$d" "the gates of a careless driver"
s="$(rlg_src "$d" "https://gates.example.com/report")"
run bash "$(rlg_ctl)" source fetch "$d" "$s" primary
c1="$(rlg_claim "$d" "$s" "revenue grew 10% in 2024" "$rlg_quote" central)"
c2="$(rlg_claim "$d" "$s" "the pruning advice was never checked" "$rlg_quote" central)"
RESEARCH_VOTER=d1 rlg_votes "$d" "$c1" upheld 1
RESEARCH_VOTER=d2 rlg_votes "$d" "$c1" upheld 2
RESEARCH_VOTER=d1 rlg_votes "$d" "$c2" unverifiable 1
RESEARCH_VOTER=d2 rlg_votes "$d" "$c2" unverifiable 2
run bash "$(rlg_ctl)" verify done "$d"
expect_rc "every claim on the list has a verdict" 0
printf '# T\n## 发现\nRevenue grew 10%% in 2024 [c01].\n## 来源\n- s01 — the annual report; primary; 依据：c02。\n' > "$d/src.md"
run bash "$(rlg_ctl)" report check "$d" "$d/src.md"
expect_rc "a report that lists an unverifiable claim in its sources section is refused" 1
expect_out "... and says it belongs in the limitations" "claim $c2 is unverifiable"
printf '# T\n## 发现\nRevenue grew 10%% in 2024 [c01].\n## 局限\nThe pruning advice [c02] could not be verified by anyone.\n' > "$d/lim.md"
run bash "$(rlg_ctl)" report check "$d" "$d/lim.md"
expect_rc "the same claim in the limitations is allowed" 0
expect_no_out "... and no problem is said about it" "is unverifiable"

unset RESEARCH_FETCH_CMD RLG_PAGE
fi
