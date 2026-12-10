# research-matrix-gates.sh — the enumeration gate decides by itself: the cells live outside the seal, so the
# gate resolves every bound reference against a confirmed claim (a cell written by hand that names a run which never
# existed does not close it), and a reason with a newline in it is refused instead of splitting the cells file.
# Sourced by tests/run.sh inside main(): uses its fixtures.

mg_ctl() { printf '%s\n' "$tmp_root/skills/research/scripts/research_ctl.sh"; }
mg_new() { # -> a fresh empty directory (a run is started by the caller, so that run's OUT and RC stay in this shell)
    local d; d="$(tmp_dir research-mg)" || exit 2
    mkdir -p "$d"
    printf '%s\n' "$d"
}
mg_lctl() { env -u RESEARCH_FETCH_CMD bash "$(mg_ctl)" "$@"; } # a local locator is read by local_fetch.sh, never by the http stub
mg_src() { # dir locator -> the source id, from a taken line
    run mg_lctl source add "$1" "$2" "a title" "an angle" high
    printf '%s\n' "$OUT" | sed -n 's/^SOURCE taken \(s[0-9]*\).*/\1/p'
}
mg_claim() { # dir source id claim quote -> the claim id
    run mg_lctl claim add "$1" "$2" "$3" "$4" clause
    printf '%s\n' "$OUT" | sed -n 's/^CLAIM \(c[0-9]*\).*/\1/p'
}
mg_text() { awk -F'\t' -v c="$2" '$1 == c { print $4 }' "$1/docs/.local/research/claims.tsv"; } # dir claim id -> the claim's text
mg_votes() { # dir claim id verdict vote number... -> one vote of that verdict per number given
    local d="$1" c="$2" v="$3"; shift 3
    local n; for n in "$@"; do run bash "$(mg_ctl)" verify vote "$d" "$c" "$(mg_text "$d" "$c")" "$n" "$v" high "reason $n"; done
}

if want research-matrix-gates; then
group "research-matrix-gates: the gate resolves every bound reference itself, and refuses a reason with a newline"
need_skill research

mg_tab="$(printf '\t')"
# a page on disk: the quote is checked against it, so the fixture never touches the network
mg_note="$(tmp_dir research-mg-note)" || exit 2; mkdir -p "$mg_note"
mg_quote="the retention window is 15 days after the account falls into arrears"
printf '%s\n' "$mg_quote" > "$mg_note/notes.txt"

# a parent with a 2x1 grid, and a child run under it with one confirmed clause
mg_parent="$(mg_new)"
run bash "$(mg_ctl)" matrix init "$mg_parent" "aliyun,tencent" "retention"
expect_rc "matrix init creates the grid" 0
mg_cells="$mg_parent/docs/.local/research-matrix/cells.tsv"
expect_file "the cells are on disk" "$mg_cells"
mg_child="$mg_parent/aliyun"; mkdir -p "$mg_child"
run bash "$(mg_ctl)" init "$mg_child" "aliyun retention"
expect_rc "the child run starts" 0
mg_sid="$(mg_src "$mg_child" "file:$mg_note/notes.txt")"
expect_eq "the local source is taken" "$mg_sid" "s01"
run mg_lctl source fetch "$mg_child" "$mg_sid" primary
expect_rc "a local source is fetched like a page" 0
mg_cid="$(mg_claim "$mg_child" "$mg_sid" "$mg_quote" "$mg_quote")"
expect_eq "the clause is taken" "$mg_cid" "c01"
mg_rid="$(bash "$(mg_ctl)" run "$mg_child")"
expect_has "the run id names the run" "$mg_child/docs/.local/research/run.id" "^$mg_rid$"

# ---- the gate is met by a confirmed claim and by nothing else
run bash "$(mg_ctl)" matrix bind "$mg_parent" "aliyun" "retention" "$mg_rid/$mg_cid"
expect_rc "bind takes the confirmed claim" 0
expect_out "... and says it is bound" "BOUND aliyun × retention -> $mg_rid/$mg_cid"
mg_reason="no retention clause published for this object in the sources of this run"
run bash "$(mg_ctl)" matrix absent "$mg_parent" "tencent" "retention" "$mg_reason"
expect_rc "absent marks the other cell with a reason" 0
run bash "$(mg_ctl)" matrix check "$mg_parent"
expect_rc "a grid of one bound and one absent cell passes the gate" 0
expect_out "... and reports the settled cells" "MATRIX OK: 2/2 cells settled \(1 bound, 1 absent\)"
expect_no_out "... and the machine-readable lines are not shown" "^ref${mg_tab}"
# the perl stays standalone: it prints the bound references, and the caller resolves them
run perl "$tmp_root/skills/research/scripts/_research_matrix.pl" check "$mg_parent"
expect_rc "the matrix script checks the grid on its own" 0
expect_out "... and prints the bound reference for the caller to resolve" "^ref${mg_tab}"

# ---- the cells live outside the seal: a cell written by hand that names a run which never existed does not close
# the gate, even though the grid is otherwise full
mg_fake="r0123456789abcdef/c01"
printf 'aliyun\tretention\t%s\ntencent\tretention\tabsent:%s\n' "$mg_fake" "$mg_reason" > "$mg_cells"
run bash "$(mg_ctl)" matrix check "$mg_parent"
expect_rc "a cell hand-edited to a run that never existed does not close the gate" 3
expect_out "... and the message names the offending reference" "$mg_fake"
expect_no_out "... and the gate is not reported as met" "MATRIX OK"
expect_out "... and the driver is told to bind a real claim" "^NEXT: .*matrix bind"

# the same reference through bind is refused as well: the gate and the bind ask the ledger the same question
run bash "$(mg_ctl)" matrix bind "$mg_parent" "aliyun" "retention" "$mg_fake"
expect_rc "the fabricated reference is refused by bind" 1
expect_out "... and says there is no such run" "NO RUN"

# a real claim in the cell closes the gate again: the gate is not stuck
run bash "$(mg_ctl)" matrix bind "$mg_parent" "aliyun" "retention" "$mg_rid/$mg_cid"
expect_rc "the cell is bound to the real claim again" 0
run bash "$(mg_ctl)" matrix check "$mg_parent"
expect_rc "the gate is met again" 0
expect_out "... and reports the settled cells" "MATRIX OK: 2/2 cells settled \(1 bound, 1 absent\)"

# ---- a reference to a claim of a run that has not passed its verify gate does not close the gate either
mg_child2="$mg_parent/tencent"; mkdir -p "$mg_child2"
run bash "$(mg_ctl)" init "$mg_child2" "tencent retention"
expect_rc "the second child run starts" 0
mg_sid2="$(mg_src "$mg_child2" "file:$mg_note/notes.txt")"
run mg_lctl source fetch "$mg_child2" "$mg_sid2" primary
run mg_lctl claim add "$mg_child2" "$mg_sid2" "a central claim that nobody has voted on yet" "$mg_quote" central
expect_rc "the central claim is taken" 0
mg_rid2="$(bash "$(mg_ctl)" run "$mg_child2")"
run bash "$(mg_ctl)" matrix bind "$mg_parent" "tencent" "retention" "$mg_rid2/c01"
expect_rc "bind refuses a claim whose run has not passed its verify gate" 3
expect_out "... and says the run is not finished" "VERIFY GATE"
# written into the cell by hand, the same reference does not close the gate
printf 'aliyun\tretention\t%s\ntencent\tretention\t%s/c01\n' "$mg_rid/$mg_cid" "$mg_rid2" > "$mg_cells"
run bash "$(mg_ctl)" matrix check "$mg_parent"
expect_rc "a cell hand-edited to an unconfirmed claim does not close the gate" 3
expect_out "... and the message names the offending reference" "$mg_rid2/c01"
expect_no_out "... and the gate is not reported as met" "MATRIX OK"

# the grid is back to a bound cell and an absent cell
run bash "$(mg_ctl)" matrix absent "$mg_parent" "tencent" "retention" "$mg_reason"
expect_rc "the cell is marked absent again" 0

# ---- an absent reason with a newline in it is refused: it would split the cells file and brick the gate
run bash "$(mg_ctl)" matrix absent "$mg_parent" "tencent" "retention" "no document
second line"
expect_rc "a reason with a newline is refused" 1
expect_out "... and says the reason must be one line" "must be one line"
expect_eq "... and the cells file keeps its two rows" "$(wc -l < "$mg_cells" | tr -d ' ')" "2"
expect_has "... and the cell keeps its old value" "$mg_cells" "^tencent${mg_tab}retention${mg_tab}absent:"
run bash "$(mg_ctl)" matrix check "$mg_parent"
expect_rc "the gate still works after the refused reason" 0
expect_out "... and reports the settled cells" "MATRIX OK: 2/2 cells settled \(1 bound, 1 absent\)"
expect_no_out "... and the cells file is not broken" "bad cell line"
fi
