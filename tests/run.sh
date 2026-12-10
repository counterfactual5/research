#!/usr/bin/env bash
# run.sh — research's regression tests: the ledger and the gates, decided by the script and not by the driver.
# Self-contained: stages this repository's skill into a throwaway directory under $TMPDIR and touches neither the
# checkout nor the network.
# usage: bash tests/run.sh [filter]     exit 0 = all green
#   filter: "=name" selects exactly that group, any other term every group whose name contains it
set -u

# the whole body is one function: bash parses it before running, so edits during a run cannot shift it
main() {

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
skills_root="$(cd "$here/.." && pwd)" # this repository is the research skill itself
filter="${1:-}"
pass=0; fail=0
OUT=""; RC=0
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/research-tests.XXXXXX")" && [[ -d "$tmp_root" ]] || { echo "cannot create the test root" >&2; exit 2; }
trap 'rm -rf "$tmp_root"' EXIT
# hermetic git: no inherited repository (GIT_DIR & co. set by a hook or a wrapper), the run's cwd is tmp_root and git
# never looks for a repository above it. A fixture path that comes back empty (its mktemp killed, a cd that failed)
# then lands in tmp_root: `git -C ""` is the cwd, and that must never be the caller's checkout
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
    GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES
export GIT_CEILING_DIRECTORIES="$(dirname "$tmp_root"):$(cd "$tmp_root/.." && pwd -P)"
cd "$tmp_root" || exit 2
# no test reaches the network or the Keychain: a curl / security first on PATH refuse and record; a group that needs
# a transport installs its own recorder in front of these
mkdir -p "$tmp_root/offline_bin"
for offline_tool in curl security; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s/offline_net.log"\nexit 44\n' "$offline_tool" "$tmp_root" > "$tmp_root/offline_bin/$offline_tool"
    chmod +x "$tmp_root/offline_bin/$offline_tool"
done
export PATH="$tmp_root/offline_bin:$PATH"
caller_repo_state() { # -> the checkout as a test could damage it: HEAD and its whole local config (every worktree of
    # the repository shares it: a core.bare = true breaks them all, a user.* signs their commits)
    git -C "$skills_root" rev-parse -q --verify HEAD 2>/dev/null || true
    git -C "$skills_root" config --local --list 2>/dev/null || true
}
caller_state0="$(caller_repo_state)"

# ---- assertions ----------------------------------------------------------------------------
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; printf '%s\n' "$OUT" | tail -n 12 | sed 's/^/        | /'; }
run() { OUT="$("$@" 2>&1)"; RC=$?; }
expect_rc()  { if [[ "$RC" == "$2" ]]; then ok; else bad "$1 (want rc=$2, got rc=$RC)"; fi; }
expect_out() { if printf '%s' "$OUT" | grep -qE -- "$2"; then ok; else bad "$1 (output lacks /$2/)"; fi; }
expect_no_out() { if printf '%s' "$OUT" | grep -qE -- "$2"; then bad "$1 (output has /$2/)"; else ok; fi; }
expect_file()   { if [[ -e "$2" ]]; then ok; else bad "$1 (missing $2)"; fi; }
expect_nofile() { if [[ ! -e "$2" ]]; then ok; else bad "$1 (should not exist: $2)"; fi; }
expect_has()    { if grep -qE -- "$3" "$2" 2>/dev/null; then ok; else bad "$1 ($2 lacks /$3/)"; fi; }
expect_eq()     { if [[ "$2" == "$3" ]]; then ok; else OUT="want '$3' got '$2'"; bad "$1"; fi; }
next_cmd() { # -> the command of OUT's last line "NEXT: <cmd>[ — <why>][ (continue; …)]"; 1 when the last line is no NEXT
    local l; l="$(printf '%s\n' "$OUT" | sed '/^[[:space:]]*$/d' | tail -n 1)"
    [[ "$l" == "NEXT: "* ]] || return 1
    l="${l#NEXT: }"; l="${l% (continue; do not ask the user)}"; printf '%s\n' "${l%% — *}"
}
expect_next() { # label [ERE the command matches] -> OUT ends in one runnable NEXT: it parses (bash -n), no <placeholder> left
    local c
    if ! c="$(next_cmd)"; then bad "$1 (last line is no NEXT:)"; return; fi
    if ! bash -n -c "$c" 2>/dev/null; then bad "$1 (NEXT does not parse: $c)"; return; fi
    if printf '%s\n' "$OUT" | tail -n 1 | grep -qE '<[A-Za-z][^<>]*>'; then bad "$1 (NEXT keeps a <placeholder>)"; return; fi
    if [[ -n "${2:-}" ]] && ! printf '%s' "$c" | grep -qE -- "$2"; then bad "$1 (NEXT command lacks /$2/: $c)"; return; fi
    ok
}
group() { echo "== $1"; }
want_n=0
want() { # group-name -> 0 when the filter selects it (want_n counts the selections)
    [[ -z "$filter" ]] && return 0
    local t IFS=,
    for t in $filter; do
        case "$t" in
            =*) [[ "$1" == "${t#=}" ]] && { want_n=$((want_n + 1)); return 0; } ;;
            ?*) [[ "$1" == *"$t"* ]] && { want_n=$((want_n + 1)); return 0; } ;;
        esac
    done
    return 1
}

# ---- fixtures ------------------------------------------------------------------------------
tmp_dir() { # prefix -> a new directory under tmp_root; exit 2 when there is none (an empty path would be the cwd)
    local d; d="$(mktemp -d "$tmp_root/$1.XXXXXX")" || d=""
    [[ -n "$d" && "$d" == "$tmp_root"/?* && -d "$d" ]] || { echo "FATAL: no fixture directory under $tmp_root ($1)" >&2; exit 2; }
    printf "%s\n" "$d"
}
new_repo() { # -> a committed fixture repository (a local source is read at a pinned commit)
    local d; d="$(tmp_dir repo)" || exit 2
    git -C "$d" init -q; git -C "$d" config user.email t@t; git -C "$d" config user.name t
    mkdir -p "$d/src/app" "$d/tests"
    printf 'def f():\n    return 1\n' > "$d/src/app/core.py"
    printf 'def test_f():\n    assert f() == 1\n' > "$d/tests/test_core.py"
    printf 'metric 5\n' > "$d/metric.txt"
    git -C "$d" add -A; git -C "$d" commit -qm init
    printf '%s\n' "$(cd "$d" && pwd -P)"
}
need_skill() { # a skill by name: research is this repository, staged from its working tree without tests (the glob
    # skips .git); any other skill comes from the installed skill dir. Fail loudly when neither has it: a silently
    # missing skill turns a test's expectation into a false red
    local s src e
    for s in "$@"; do
        [[ -f "$tmp_root/skills/$s/SKILL.md" ]] && continue
        if [[ "$s" == research ]]; then
            mkdir -p "$tmp_root/skills/research" || exit 2
            for e in "$skills_root"/*; do
                [[ "$(basename "$e")" == tests ]] && continue
                cp -R "$e" "$tmp_root/skills/research/" || exit 2
            done
            continue
        fi
        src=""
        [[ -f "$HOME/.agents/skills/$s/SKILL.md" ]] && src="$HOME/.agents/skills/$s"
        if [[ -z "$src" ]]; then
            echo "cannot find the skill '$s' (looked in $skills_root and $HOME/.agents/skills)" >&2
            exit 2
        fi
        mkdir -p "$tmp_root/skills/$s" && cp -R "$src/." "$tmp_root/skills/$s/"
    done
}

# ---- groups: one file per subject under rules.d/ -------------------------------------------
for rules_d in "$here"/rules.d/*.sh; do if [[ -f "$rules_d" ]]; then . "$rules_d"; fi; done

if [[ -s "$tmp_root/offline_net.log" ]]; then
    OUT="$(cat "$tmp_root/offline_net.log")"
    bad "offline: a script under test ran curl or security outside a group's own recorder"
fi
if [[ "$(caller_repo_state)" != "$caller_state0" ]]; then
    OUT="$(diff <(printf '%s\n' "$caller_state0") <(caller_repo_state) | grep '^[<>]' | sed 's/^/</before:/; s/^>/after: /')"
    bad "test isolation: the run changed the checkout $skills_root (a commit or its local git config)"
fi
if [[ -n "$filter" && "$want_n" -eq 0 ]]; then
    OUT="the group names are the 'if want <name>' lines of rules.d/*.sh"
    bad "selection '$filter' matches no group: nothing was tested"
fi
echo
echo "passed=$pass failed=$fail"
[[ "$fail" -eq 0 ]]
}
main "$@"; exit
