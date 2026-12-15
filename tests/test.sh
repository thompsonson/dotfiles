#!/usr/bin/env bash
#
# Local test runner for dotfiles repository
#
# Usage:
#   ./tests/test.sh           # Run all tests
#   ./tests/test.sh quick     # Lint + syntax only (no template rendering)
#   ./tests/test.sh lint      # Shellcheck only
#   ./tests/test.sh templates # Template tests only
#   ./tests/test.sh syntax    # Syntax checks only
#   ./tests/test.sh smoke     # Smoke tests only (execute scripts)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

pass_count=0
fail_count=0
skip_count=0

print_header() {
    echo -e "\n${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BLUE}  $1${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}\n"
}

pass() {
    echo -e "  ${GREEN}✓${NC} $1"
    ((pass_count++))
}

fail() {
    echo -e "  ${RED}✗${NC} $1"
    ((fail_count++))
}

skip() {
    echo -e "  ${YELLOW}○${NC} $1 (skipped)"
    ((skip_count++))
}

info() {
    echo -e "  ${BLUE}→${NC} $1"
}

# Check if a command exists
has_cmd() {
    command -v "$1" >/dev/null 2>&1
}

# Run shellcheck on shell scripts
run_lint() {
    print_header "Shellcheck Lint"

    if ! has_cmd shellcheck; then
        skip "shellcheck not installed"
        return 0
    fi

    local scripts=(
        "$REPO_DIR/dot_local/bin/executable_sysup"
        "$REPO_DIR/dot_local/bin/executable_dev"
        "$REPO_DIR/dot_local/bin/executable_sysmon"
        "$REPO_DIR/dot_local/bin/executable_sysbak"
        "$REPO_DIR/dot_local/bin/executable_claude-tmp-clean"
    )

    # Add run_once scripts (only pure shell, not .tmpl - Go templates confuse shellcheck)
    while IFS= read -r -d '' script; do
        scripts+=("$script")
    done < <(find "$REPO_DIR" -maxdepth 1 -name "run_once_*.sh" ! -name "*.tmpl" -print0 2>/dev/null || true)

    local lint_failed=0
    for script in "${scripts[@]}"; do
        if [[ -f "$script" ]]; then
            local name
            name=$(basename "$script")
            if shellcheck -x -s bash "$script" 2>/dev/null; then
                pass "$name"
            else
                fail "$name"
                lint_failed=1
            fi
        fi
    done

    return $lint_failed
}

# Run syntax checks
run_syntax() {
    print_header "Syntax Checks"

    local syntax_failed=0

    # Zsh syntax check (render the template first, chezmoi falls back to
    # blank defaults for prompted values when non-interactive)
    if has_cmd zsh && has_cmd chezmoi; then
        if [[ -f "$REPO_DIR/dot_zshrc.tmpl" ]]; then
            rendered_zshrc="$(mktemp)"
            if chezmoi execute-template < "$REPO_DIR/dot_zshrc.tmpl" > "$rendered_zshrc" 2>/dev/null \
                && zsh -n "$rendered_zshrc" 2>/dev/null; then
                pass "dot_zshrc.tmpl (rendered, zsh -n)"
            else
                fail "dot_zshrc.tmpl (rendered, zsh -n)"
                syntax_failed=1
            fi
            rm -f "$rendered_zshrc"
        fi
    else
        skip "zsh or chezmoi not installed"
    fi

    # Bash syntax check on shell scripts
    local scripts=(
        "$REPO_DIR/dot_local/bin/executable_sysup"
        "$REPO_DIR/dot_local/bin/executable_dev"
        "$REPO_DIR/dot_local/bin/executable_sysmon"
        "$REPO_DIR/dot_local/bin/executable_sysbak"
        "$REPO_DIR/dot_local/bin/executable_claude-tmp-clean"
    )

    if has_cmd python3; then
        # compile() checks syntax without writing a .pyc next to the script
        if python3 -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' \
            "$REPO_DIR/dot_local/bin/executable_review-round" 2>/dev/null; then
            pass "executable_review-round (python syntax)"
        else
            fail "executable_review-round (python syntax)"
            syntax_failed=1
        fi
    fi

    for script in "${scripts[@]}"; do
        if [[ -f "$script" ]]; then
            local name
            name=$(basename "$script")
            if bash -n "$script" 2>/dev/null; then
                pass "$name (bash -n)"
            else
                fail "$name (bash -n)"
                syntax_failed=1
            fi
        fi
    done

    return $syntax_failed
}

# Run template tests
run_templates() {
    print_header "Template Validation"

    if [[ -x "$SCRIPT_DIR/test-templates.sh" ]]; then
        if "$SCRIPT_DIR/test-templates.sh"; then
            pass "All templates validated"
        else
            fail "Template validation failed"
            return 1
        fi
    else
        skip "test-templates.sh not found or not executable"
    fi

    return 0
}

# Run smoke tests (actually execute scripts)
run_smoke() {
    print_header "Smoke Tests"

    local sysmon="$REPO_DIR/dot_local/bin/executable_sysmon"
    local smoke_failed=0

    if [[ ! -f "$sysmon" ]]; then
        skip "executable_sysmon not found"
        return 0
    fi

    # help: exit 0, output contains USAGE
    local output
    if output=$(bash "$sysmon" help 2>&1); then
        if echo "$output" | grep -q "USAGE"; then
            pass "sysmon help"
        else
            fail "sysmon help (missing USAGE in output)"
            smoke_failed=1
        fi
    else
        fail "sysmon help (non-zero exit)"
        smoke_failed=1
    fi

    # version: exit 0, output matches sysmon [0-9]
    if output=$(bash "$sysmon" version 2>&1); then
        if echo "$output" | grep -q "sysmon [0-9]"; then
            pass "sysmon version"
        else
            fail "sysmon version (unexpected output: $output)"
            smoke_failed=1
        fi
    else
        fail "sysmon version (non-zero exit)"
        smoke_failed=1
    fi

    # Subcommands that should exit 0
    local cmd
    for cmd in status disk mem proc net; do
        if bash "$sysmon" "$cmd" >/dev/null 2>&1; then
            pass "sysmon $cmd"
        else
            fail "sysmon $cmd (exit $?)"
            smoke_failed=1
        fi
    done

    # warn: exit 0 (healthy), 1 (warnings), or 2 (critical) are all valid health statuses
    local rc
    bash "$sysmon" warn >/dev/null 2>&1
    rc=$?
    if [[ $rc -le 2 ]]; then
        pass "sysmon warn (exit $rc)"
    else
        fail "sysmon warn (exit $rc)"
        smoke_failed=1
    fi

    # Invalid subcommand should exit non-zero
    if bash "$sysmon" bogus >/dev/null 2>&1; then
        fail "sysmon bogus (expected non-zero exit)"
        smoke_failed=1
    else
        pass "sysmon bogus (rejected invalid subcommand)"
    fi

    smoke_sysbak_doctor || smoke_failed=1
    smoke_claude_tmp_clean || smoke_failed=1
    smoke_review_round || smoke_failed=1

    return $smoke_failed
}

# review-round against a throwaway repo and a fake claude.
smoke_review_round() {
    local script="$REPO_DIR/dot_local/bin/executable_review-round"
    if ! has_cmd python3; then
        skip "review-round (needs python3)"
        return 0
    fi
    local t failed=0
    t=$(mktemp -d)
    local g=(git -c user.name=t -c user.email=t@t -c init.defaultBranch=main)
    "${g[@]}" init -q "$t/origin.git" --bare
    "${g[@]}" clone -q "$t/origin.git" "$t/repo" 2>/dev/null
    printf 'a\nb\nc\n' > "$t/repo/f.txt"
    "${g[@]}" -C "$t/repo" add f.txt && "${g[@]}" -C "$t/repo" commit -q -m base
    "${g[@]}" -C "$t/repo" push -q origin main 2>/dev/null
    "${g[@]}" -C "$t/repo" checkout -q -b feat
    printf 'a\nb\nc\nd\n' > "$t/repo/f.txt"
    "${g[@]}" -C "$t/repo" commit -q -am "feat: add d"
    printf 'a\nb\nc\nd\ne\n' > "$t/repo/f.txt"
    "${g[@]}" -C "$t/repo" commit -q -am "fix: review round 1 - add e"

    # Fake claude: one finding on each of lines 1 (base), 4 (feat), 5 (round 1 fix)
    cat > "$t/claude" <<'FAKE'
#!/bin/sh
printf '%s\n' "$@" > "$(dirname "$0")/claude-args"
cat > "$(dirname "$0")/claude-prompt"
{ pwd; [ -e .git ] && echo HAS-GIT; [ -L out ] && echo LINK; [ -f out ] && cat out; } > "$(dirname "$0")/claude-saw"
[ -n "$SLOW" ] && sleep 1
cat <<'JSON'
{"session_id":"s1","total_cost_usd":0.5,"usage":{"input_tokens":10,"output_tokens":5},
 "structured_output":{"findings":[
  {"severity":"low","file":"f.txt","line":1,"summary":"old","scenario":"x"},
  {"severity":"medium","file":"f.txt","line":4,"summary":"new","scenario":"x"},
  {"severity":"high","file":"f.txt","line":5,"summary":"fixbug","scenario":"x","repeat_of":"r1.3"}]}}
JSON
FAKE
    chmod +x "$t/claude"
    # The pull request's description: a code round reviews against its Behaviours
    printf '## Summary\n\nAdds d.\n\n## Behaviours\n\n- B-1: f.txt lists a to e.\n' > "$t/desc.md"
    # Fake gh: answers pr view with that description; keeps a comment body, prints its address
    cat > "$t/gh" <<FAKE
#!/bin/sh
if [ "\$1 \$2" = "pr view" ]; then
  python3 -c 'import json, sys; print(json.dumps({"body": open(sys.argv[1]).read()}))' "\${DESC:-$t/desc.md}"
  exit 0
fi
cat > "$t/comment.md"
echo "https://github.com/o/r/pull/7#issuecomment-1"
FAKE
    chmod +x "$t/gh"
    local rr=(env REVIEW_ROUND_HOME="$t/log" REVIEW_ROUND_CLAUDE="$t/claude" REVIEW_ROUND_GH="$t/gh"
              REVIEW_ROUND_AGENT=smoke REVIEW_ROUND_LIMIT=2 python3 -B "$script")

    local out rc
    out=$(cd "$t/repo" && "${rr[@]}" run --pr 7 2>&1); rc=$?
    if [[ $rc -eq 1 ]] && grep -q "fix (round 1)" <<<"$out" && grep -q "round 1/2" <<<"$out" \
        && python3 - "$t/log/findings.jsonl" <<'PY'
import json, sys
o = {json.loads(l)["summary"]: json.loads(l)["origin"] for l in open(sys.argv[1])}
assert o == {"old": "pre-existing", "new": "original", "fixbug": "fix"}, o
PY
    then
        pass "review-round tags pre-existing, original and fix findings"
    else
        fail "review-round origins (rc=$rc): $out"; failed=1
    fi
    if grep -q "round 1/2" "$t/comment.md" && grep -q "| high | bug | fix (round 1) |" "$t/comment.md" \
        && grep -q '"posted": "https://github.com/o/r/pull/7#issuecomment-1"' "$t/log/runs.jsonl"; then
        pass "review-round comments on the PR and logs the comment"
    else
        fail "review-round PR comment: $(cat "$t/comment.md" 2>/dev/null)"; failed=1
    fi
    if ! grep -q Bash "$t/claude-args" && grep -qx dontAsk "$t/claude-args" \
        && grep -A1 -x -- --setting-sources "$t/claude-args" | tail -1 | grep -qx "" \
        && grep -q "## Diff" "$t/claude-prompt" && grep -qx "Read,Grep,Glob" "$t/claude-args" \
        && grep -qx -- --strict-mcp-config "$t/claude-args" \
        && grep -qx "Read(/$(head -1 "$t/claude-saw")/\*\*)" "$t/claude-args" \
        && head -1 "$t/claude-saw" | grep -q "review-round-" && ! grep -q HAS-GIT "$t/claude-saw"; then
        pass "review-round starts the reviewer read-only, in a copy of the tracked files"
    else
        fail "review-round origins (rc=$rc): $out"; failed=1
    fi

    # Round 2 sees round 1's findings by id, and a repeat shows in the comment
    (cd "$t/repo" && "${rr[@]}" allow feat 1 --by person >/dev/null)
    (cd "$t/repo" && "${rr[@]}" run --pr 7 >/dev/null 2>&1)
    if grep -q -- "- r1.3 \[high bug\] f.txt: fixbug" "$t/claude-prompt" \
        && grep -q "| r2.3 | high | bug | fix (round 1) | r1.3 |" "$t/comment.md"; then
        pass "review-round shows earlier findings and marks repeats"
    else
        fail "review-round repeats: $(cat "$t/comment.md")"; failed=1
    fi

    # A gh that can't start still leaves the run logged
    out=$(cd "$t/repo" && "${rr[@]/#REVIEW_ROUND_GH=*/REVIEW_ROUND_GH=$t/no-such-gh}" allow feat 1 --by person 2>&1)
    out=$(cd "$t/repo" && "${rr[@]/#REVIEW_ROUND_GH=*/REVIEW_ROUND_GH=$t/no-such-gh}" run --pr 7 --description "$t/desc.md" 2>&1); rc=$?
    if [[ $rc -eq 1 ]] && grep -q "could not comment" <<<"$out" && tail -1 "$t/log/runs.jsonl" | grep -q '"post_error"' \
        && tail -1 "$t/log/runs.jsonl" | grep -q '"result": "findings"'; then
        pass "review-round logs the run when the comment can't be posted"
    else
        fail "review-round post failure (rc=$rc): $out"; failed=1
    fi

    # A model round: the model method and a schema with a class; an unclassed finding is
    # logged so, and design findings count towards the result. Its own log, so the totals
    # checked further down stay as they are.
    local rrm=("${rr[@]/#REVIEW_ROUND_HOME=*/REVIEW_ROUND_HOME=$t/log-model}")
    rrm=("${rrm[@]/#REVIEW_ROUND_LIMIT=*/REVIEW_ROUND_LIMIT=9}")
    "${g[@]}" -C "$t/repo" checkout -q -b model
    (cd "$t/repo" && "${rrm[@]}" run --pr 7 >/dev/null 2>&1)
    out=$(cd "$t/repo" && "${rrm[@]}" run --review model --pr 7 2>&1); rc=$?
    if [[ $rc -eq 4 ]] && grep -q "The reference is the model's stated intent" "$t/claude-prompt" \
        && grep -A1 -x "## Earlier findings" "$t/claude-prompt" | tail -1 | grep -qx "(none)" \
        && grep -q '"class"' "$t/claude-args" && grep -q "findings — .*3 unclassed" <<<"$out" \
        && grep -q "| id | severity | kind | class | origin |" "$t/comment.md" \
        && tail -1 "$t/log-model/runs.jsonl" | grep -q '"review": "model"' \
        && tail -1 "$t/log-model/runs.jsonl" | grep -q '"method": "built-in model"'; then
        pass "review-round runs a model round: model method, classes, unclassed kept"
    else
        fail "review-round model round (rc=$rc): $out"; failed=1
    fi
    printf '{"findings":[{"severity":"low","kind":"bug","class":"text","summary":"t","scenario":"x"}]}' > "$t/model.json"
    out=$(cd "$t/repo" && "${rrm[@]}" record --review model --findings "$t/model.json" --pr 7 2>&1); rc=$?
    if [[ $rc -eq 1 ]] && tail -1 "$t/log-model/findings.jsonl" | grep -q '"class": "text"' \
        && ! grep -q "design for" <<<"$out"; then
        pass "review-round records a model finding's class, and a text bug is not clean"
    else
        fail "review-round model record (rc=$rc): $out"; failed=1
    fi
    printf '{"findings":[{"severity":"high","kind":"bug","class":"design","summary":"d","scenario":"s1","fix":"q1"},{"severity":"low","kind":"polish","class":"design","file":"f.txt","summary":"p","scenario":"s2"}]}' > "$t/design.json"
    out=$(cd "$t/repo" && "${rrm[@]}" record --review model --findings "$t/design.json" --pr 7 2>&1); rc=$?
    if [[ $rc -eq 4 ]] && grep -q "findings — 1 high, 0 medium, 1 low.*2 design for the person in charge" <<<"$out" \
        && grep -q "r4.2 \[low polish, design\] f.txt$" <<<"$out" \
        && ! grep -q "None" <<<"$out" && ! grep -q "None" "$t/comment.md" \
        && grep -q "## For the person in charge: a decision is needed" <<<"$out" \
        && grep -q "Scenario: s1" <<<"$out" && grep -q "Open question: q1" <<<"$out" \
        && tail -1 <<<"$out" | grep -q "Fix nothing on this branch until they decide"; then
        pass "review-round exits 4 on a design finding, with a block for the person in charge"
    else
        fail "review-round design-only round (rc=$rc): $out"; failed=1
    fi
    printf '{"findings":[{"severity":"low","kind":"polish","class":"design","summary":"p","scenario":"x"}]}' > "$t/polish.json"
    out=$(cd "$t/repo" && "${rrm[@]}" record --review model --findings "$t/polish.json" --pr 7 2>&1); rc=$?
    if [[ $rc -eq 4 ]] && grep -q "round 5/9: findings — 0 high, 0 medium, 1 low" <<<"$out"; then
        pass "review-round never logs a round with a finding to decide as clean"
    else
        fail "review-round polish design round (rc=$rc): $out"; failed=1
    fi
    out=$(cd "$t/repo" && "${rrm[@]}" record --findings "$t/model.json" --pr 7 2>&1); rc=$?
    if [[ $rc -eq 2 ]] && grep -q "use --review model" <<<"$out"; then
        pass "review-round refuses classed findings in a code round"
    else
        fail "review-round classed code record (rc=$rc): $out"; failed=1
    fi
    (cd "$t/repo" && "${rrm[@]}" run --review model --pr 7 >/dev/null 2>&1)
    if grep -q -- "- r3.1 \[low bug text\] -: t" "$t/claude-prompt" \
        && grep -q -- "- r4.1 \[high bug design\] -: d" "$t/claude-prompt" \
        && grep -q -- "- r2.1 \[low bug unclassed\]" "$t/claude-prompt" \
        && ! grep -q -- "- r1.1 " "$t/claude-prompt"; then
        pass "review-round shows a model round only earlier model findings, with their class"
    else
        fail "review-round model earlier findings: $(sed -n '/## Earlier findings/,/## Commits/p' "$t/claude-prompt")"; failed=1
    fi
    "${g[@]}" -C "$t/repo" checkout -q feat

    # With no --pr, the round finds the branch's open pull request and posts on it.
    # Only a GitHub origin is asked, so these name one, and put the real one back after.
    "${g[@]}" -C "$t/repo" remote set-url origin https://github.com/o/r.git
    # A fork's pull request from a branch of the same name comes first, and is not ours
    cat > "$t/gh-find" <<FAKE
#!/bin/sh
if [ "\$1 \$2" = "pr view" ]; then exec "$t/gh" "\$@"; fi
if [ "\$1 \$2" = "pr list" ]; then
  printf '%s\\n' "\$@" > "$t/gh-find-args"
  echo '[{"number":9,"isCrossRepository":true,"baseRefName":"main"},{"number":7,"isCrossRepository":false,"baseRefName":"main"}]'
  exit 0
fi
cat > "$t/comment.md"
echo "https://github.com/o/r/pull/7#issuecomment-2"
FAKE
    chmod +x "$t/gh-find"
    # (its own log, so the rounds counted by the tests below don't change)
    : > "$t/comment.md"
    out=$(cd "$t/repo" && env REVIEW_ROUND_HOME="$t/log-find" REVIEW_ROUND_CLAUDE="$t/claude" \
        REVIEW_ROUND_GH="$t/gh-find" REVIEW_ROUND_AGENT=smoke python3 -B "$script" run 2>&1); rc=$?
    if [[ $rc -eq 1 ]] && grep -q "round 1/5" "$t/comment.md" \
        && tail -1 "$t/log-find/runs.jsonl" | grep -q '"pr": 7' \
        && tail -1 "$t/log-find/runs.jsonl" | grep -q 'issuecomment-2' \
        && grep -qx -- --repo "$t/gh-find-args" && grep -qx feat "$t/gh-find-args" \
        && grep -qx open "$t/gh-find-args"; then
        pass "review-round finds the branch's open PR, not a fork's, and posts without --pr"
    else
        fail "review-round find PR (rc=$rc): $out"; failed=1
    fi

    # A fork's pull request alone is not posted on: it is named with --pr
    cat > "$t/gh-fork" <<FAKE
#!/bin/sh
if [ "\$1 \$2" = "pr list" ]; then
  echo '[{"number":8,"isCrossRepository":true,"baseRefName":"main"}]'
  exit 0
fi
cat > "$t/comment.md"
echo "https://github.com/o/r/pull/8#issuecomment-3"
FAKE
    chmod +x "$t/gh-fork"
    out=$(cd "$t/repo" && env REVIEW_ROUND_HOME="$t/log-fork" REVIEW_ROUND_CLAUDE="$t/claude" \
        REVIEW_ROUND_GH="$t/gh-fork" REVIEW_ROUND_AGENT=smoke python3 -B "$script" run 2>&1); rc=$?
    if grep -q "no open pull request for feat (use --pr N); not posted" <<<"$out" \
        && tail -1 "$t/log-fork/runs.jsonl" | grep -q '"pr": null'; then
        pass "review-round does not post on a fork's PR unless named"
    else
        fail "review-round fork PR (rc=$rc): $out"; failed=1
    fi

    # GitHub by host, or by the host an ssh alias resolves to; nothing else
    mkdir -p "$t/bin"
    printf '#!/bin/sh\n[ "$2" = gh-work ] && echo "hostname github.com" || echo "hostname $2"\n' > "$t/bin/ssh"
    chmod +x "$t/bin/ssh"
    if PATH="$t/bin:$PATH" python3 - "$script" <<'PY'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("rr", sys.argv[1])
spec = importlib.util.spec_from_loader("rr", loader)
rr = importlib.util.module_from_spec(spec)
loader.exec_module(rr)
cases = {
    "https://github.com/o/r.git": True,
    "git@github.com:o/r.git": True,
    "ssh://git@ssh.github.com:443/o/r.git": True,
    "git@gh-work:o/r.git": True,
    "ssh://git@gh-work/o/r.git": True,
    "git@gitlab.com:o/r.git": False,
    "https://gitlab.com/o/r.git": False,
    "/srv/git/r.git": False,
    "": False,
}
got = {u: rr.on_github(u) for u in cases}
assert got == cases, got
PY
    then
        pass "review-round knows a GitHub origin by host or ssh alias"
    else
        fail "review-round on_github"; failed=1
    fi

    # Of two open pull requests from the branch, the one into the reviewed base
    cat > "$t/gh-two" <<FAKE
#!/bin/sh
if [ "\$1 \$2" = "pr view" ]; then exec "$t/gh" "\$@"; fi
if [ "\$1 \$2" = "pr list" ]; then
  echo "\$TWO"
  exit 0
fi
cat > "$t/comment.md"
echo "https://github.com/o/r/pull/6#issuecomment-4"
FAKE
    chmod +x "$t/gh-two"
    local o_into o_none
    o_into=$(cd "$t/repo" && env TWO='[{"number":5,"isCrossRepository":false,"baseRefName":"dev"},{"number":6,"isCrossRepository":false,"baseRefName":"main"}]' \
        REVIEW_ROUND_HOME="$t/log-two" REVIEW_ROUND_CLAUDE="$t/claude" \
        REVIEW_ROUND_GH="$t/gh-two" REVIEW_ROUND_AGENT=smoke python3 -B "$script" run 2>&1)
    local into_pr; into_pr=$(tail -1 "$t/log-two/runs.jsonl")
    o_none=$(cd "$t/repo" && env TWO='[{"number":5,"isCrossRepository":false,"baseRefName":"dev"},{"number":4,"isCrossRepository":false,"baseRefName":"next"}]' \
        REVIEW_ROUND_HOME="$t/log-two-none" REVIEW_ROUND_CLAUDE="$t/claude" \
        REVIEW_ROUND_GH="$t/gh-two" REVIEW_ROUND_AGENT=smoke python3 -B "$script" run 2>&1)
    if grep -q '"pr": 6' <<<"$into_pr" \
        && grep -q "no open pull request for feat into origin/main (#5 into dev, #4 into next); review against its base with --base, or name it with --pr; not posted$" <<<"$o_none" \
        && o_one=$(cd "$t/repo" && env TWO='[{"number":5,"isCrossRepository":false,"baseRefName":"dev"}]' \
            REVIEW_ROUND_HOME="$t/log-two-one" REVIEW_ROUND_CLAUDE="$t/claude" \
            REVIEW_ROUND_GH="$t/gh-two" REVIEW_ROUND_AGENT=smoke python3 -B "$script" run 2>&1; true) \
        && grep -q "(#5 into dev)" <<<"$o_one" && tail -1 "$t/log-two-one/runs.jsonl" | grep -q '"pr": null'; then
        pass "review-round posts only on the PR into the reviewed base, and names any other"
    else
        fail "review-round two PRs: $o_into / $o_none"; failed=1
    fi

    # A gh answer that is not a list of pull requests is logged, not a crash
    printf '#!/bin/sh\necho %s\n' "'[{\"number\":\"seven\",\"isCrossRepository\":false,\"baseRefName\":\"main\"}]'" > "$t/gh-odd"
    chmod +x "$t/gh-odd"
    out=$(cd "$t/repo" && env REVIEW_ROUND_HOME="$t/log-odd" REVIEW_ROUND_CLAUDE="$t/claude" \
        REVIEW_ROUND_GH="$t/gh-odd" REVIEW_ROUND_AGENT=smoke python3 -B "$script" run --description "$t/desc.md" 2>&1); rc=$?
    if [[ $rc -eq 1 ]] && grep -q "not a list of pull requests" <<<"$out" \
        && tail -1 "$t/log-odd/runs.jsonl" | grep -q '"result": "findings"'; then
        pass "review-round logs an odd gh answer rather than crashing"
    else
        fail "review-round odd gh answer (rc=$rc): $out"; failed=1
    fi

    # A gh that fails says so, and is logged, rather than reading as no pull request
    printf '#!/bin/sh\necho "gh: not logged in" >&2\nexit 4\n' > "$t/gh-fail"
    chmod +x "$t/gh-fail"
    out=$(cd "$t/repo" && env REVIEW_ROUND_HOME="$t/log-fail" REVIEW_ROUND_CLAUDE="$t/claude" \
        REVIEW_ROUND_GH="$t/gh-fail" REVIEW_ROUND_AGENT=smoke python3 -B "$script" run --description "$t/desc.md" 2>&1); rc=$?
    if grep -q "could not ask gh for the pull request: gh: not logged in; not posted" <<<"$out" \
        && tail -1 "$t/log-fail/runs.jsonl" | grep -q '"post_error": "could not ask gh'; then
        pass "review-round logs a failed PR lookup, rather than reporting no PR"
    else
        fail "review-round PR lookup failure (rc=$rc): $out"; failed=1
    fi
    "${g[@]}" -C "$t/repo" remote set-url origin "$t/origin.git"

    # An origin that is not on GitHub is not asked, and nothing is said about it
    out=$(cd "$t/repo" && env REVIEW_ROUND_HOME="$t/log-local" REVIEW_ROUND_CLAUDE="$t/claude" \
        REVIEW_ROUND_GH="$t/gh-fail" REVIEW_ROUND_AGENT=smoke python3 -B "$script" run --description "$t/desc.md" 2>&1); rc=$?
    if ! grep -q "not posted" <<<"$out" && ! grep -q post_error "$t/log-local/runs.jsonl"; then
        pass "review-round looks for no PR when origin is not on GitHub"
    else
        fail "review-round non-GitHub origin (rc=$rc): $out"; failed=1
    fi

    # A symlink is a note in the reviewer's copy, never followed; the copy is removed
    ln -s /etc/hostname "$t/repo/out" && "${g[@]}" -C "$t/repo" add out && "${g[@]}" -C "$t/repo" commit -q -m link
    (cd "$t/repo" && "${rr[@]}" allow feat 1 --by person >/dev/null)
    out=$(cd "$t/repo" && "${rr[@]}" run --description "$t/desc.md" --no-post 2>&1); rc=$?
    "${g[@]}" -C "$t/repo" reset -q --hard HEAD~1
    if [[ $rc -eq 1 ]] && ! grep -q LINK "$t/claude-saw" \
        && grep -q "a symlink to /etc/hostname, not followed" "$t/claude-saw" \
        && [[ ! -e "$(head -1 "$t/claude-saw")" ]]; then
        pass "review-round shows the reviewer symlinks as notes, and removes its copy"
    else
        fail "review-round symlink (rc=$rc): $out / $(cat "$t/claude-saw")"; failed=1
    fi

    # An exit inside the run (here a missing --method file) still closes its line
    out=$(cd "$t/repo" && "${rr[@]}" run --description "$t/desc.md" --no-post --method "$t/no-such-method" 2>&1); rc=$?
    if [[ $rc -eq 2 ]] && tail -1 "$t/log/runs.jsonl" | grep -q '"result": "error"'; then
        pass "review-round closes the run when it exits early"
    else
        fail "review-round early exit (rc=$rc): $out"; failed=1
    fi

    # A reply with no findings data is an error, and errors use up no rounds
    printf '#!/bin/sh\necho "{\\"result\\": \\"no data\\"}"\n' > "$t/claude-bad"
    chmod +x "$t/claude-bad"
    out=$(cd "$t/repo" && "${rr[@]/#REVIEW_ROUND_CLAUDE=*/REVIEW_ROUND_CLAUDE=$t/claude-bad}" run --description "$t/desc.md" 2>&1); rc=$?
    if [[ $rc -eq 2 ]] && grep -q "round 5/5: error" <<<"$out"; then
        pass "review-round logs an empty reply as an error"
    else
        fail "review-round empty reply (rc=$rc): $out"; failed=1
    fi
    printf '[]' > "$t/none.json"
    out=$(cd "$t/repo" && "${rr[@]}" record --findings "$t/none.json" --round 1 2>&1); rc=$?
    if [[ $rc -eq 2 ]] && grep -q "already recorded" <<<"$out"; then
        pass "review-round won't record a round number already used"
    else
        fail "review-round record --round (rc=$rc): $out"; failed=1
    fi

    # A low bug is a finding to fix; low polish alone is clean; no kind counts as a bug
    local rk=("${rr[@]/#REVIEW_ROUND_HOME=*/REVIEW_ROUND_HOME=$t/log-kind}")
    printf '[{"severity":"low","kind":"polish","summary":"p","scenario":"x"}]' > "$t/polish.json"
    printf '[{"severity":"low","kind":"bug","summary":"b","scenario":"x"}]' > "$t/bug.json"
    printf '[{"severity":"low","summary":"u","scenario":"x"}]' > "$t/nokind.json"
    local o1 o2 o3 rc1 rc2
    o1=$(cd "$t/repo" && "${rk[@]}" record --findings "$t/polish.json" 2>&1); rc1=$?
    o2=$(cd "$t/repo" && "${rk[@]}" record --findings "$t/bug.json" 2>&1); rc2=$?
    (cd "$t/repo" && "${rk[@]}" allow feat 1 --by person >/dev/null)
    o3=$(cd "$t/repo" && "${rk[@]}" record --findings "$t/nokind.json" 2>&1)
    if [[ $rc1 -eq 0 && $rc2 -eq 1 ]] && grep -q "round 1/2: clean — 0 high, 0 medium, 1 low$" <<<"$o1" \
        && grep -q "round 2/2: findings — 0 high, 0 medium, 1 low; 1 bug" <<<"$o2" \
        && grep -q "round 3/3: findings — .*; 1 bug" <<<"$o3" \
        && grep -q '"kind": "polish"' "$t/log-kind/findings.jsonl" \
        && python3 -c 'import sys; p = sys.argv[1]; s = open(p).read(); open(p, "w").write(s.replace("\"kind\": \"polish\", ", ""))' "$t/log-kind/findings.jsonl" \
        && ! grep -q '"kind": "polish"' "$t/log-kind/findings.jsonl" \
        && (cd "$t/repo" && "${rk[@]}" allow feat 1 --by person >/dev/null \
            && "${rk[@]}" run --description "$t/desc.md" --no-post >"$t/kind-run" 2>&1; grep -q -- "- r1.1 \[low bug\]" "$t/claude-prompt"); then
        pass "review-round counts a low bug as a finding, and low polish as clean"
    else
        fail "review-round kinds (rc $rc1 $rc2): $o1 / $o2 / $o3 / $(cat "$t/kind-run" 2>/dev/null) / $(grep -A5 '## Earlier' "$t/claude-prompt")"; failed=1
    fi

    # A code round reviews against the description's Behaviours, which reach the prompt
    if grep -q "^## The pull request's description" "$t/claude-prompt" \
        && grep -q -- "- B-1: f.txt lists a to e." "$t/claude-prompt" \
        && grep -q "| where | behaviour | finding |" "$t/comment.md"; then
        pass "review-round gives the reviewer the PR description's behaviours"
    else
        fail "review-round description in prompt: $(grep -A8 'description' "$t/claude-prompt" | head -12)"; failed=1
    fi

    # A description with no Behaviours section, or only a template comment under it, is
    # not reviewed: exit 5, a comment saying so, and no round used
    local rd=("${rr[@]/#REVIEW_ROUND_HOME=*/REVIEW_ROUND_HOME=$t/log-desc}")
    printf '## Summary\n\nAdds d.\n' > "$t/desc-none.md"
    printf '## Behaviours\n\n<!-- The behaviours this change must meet. -->\n\n## Evidence\n\nran it\n' > "$t/desc-empty.md"
    : > "$t/comment.md"
    local on oe og rn re rg
    on=$(cd "$t/repo" && DESC="$t/desc-none.md" "${rd[@]}" run --pr 7 2>&1); rn=$?
    cp "$t/comment.md" "$t/comment-refused.md"
    oe=$(cd "$t/repo" && "${rd[@]}" run --no-post --description "$t/desc-empty.md" 2>&1); re=$?
    local ou ru ox rx
    printf '\377\376## Behaviours\n' > "$t/desc-bytes.md"
    ou=$(cd "$t/repo" && "${rd[@]}" run --no-post --description "$t/desc-bytes.md" 2>&1); ru=$?
    ox=$(cd "$t/repo" && "${rd[@]}" run --no-post --description "$t/no-such-desc.md" 2>&1); rx=$?
    og=$(cd "$t/repo" && "${rd[@]}" run --pr 7 2>&1); rg=$?
    if [[ $rn -eq 5 && $re -eq 5 && $ru -eq 5 && $rx -eq 5 && $rg -eq 1 ]] \
        && grep -q "could not read --description" <<<"$ou" && grep -q "could not read --description" <<<"$ox" \
        && grep -q "not reviewed: the description has no Behaviours section, or leaves it empty" <<<"$on" \
        && grep -q "Not reviewed: .*Give this pull request's description a Behaviours section" "$t/comment-refused.md" \
        && grep -q "round 1/2: refused" <<<"$oe" && grep -q "round 1/2: findings" <<<"$og" \
        && grep -q '"refused_because"' "$t/log-desc/runs.jsonl"; then
        pass "review-round won't review a PR whose description lacks its behaviours (exit 5)"
    else
        fail "review-round needs behaviours ($rn $re $ru $rx $rg): $on / $oe / $ou / $ox / $og"; failed=1
    fi

    # Headings of any level, either spelling; a deeper heading stays inside the section;
    # a model round needs no Behaviours section
    if python3 - "$script" <<'PY2'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("rr", sys.argv[1])
spec = importlib.util.spec_from_loader("rr", loader)
rr = importlib.util.module_from_spec(spec)
loader.exec_module(rr)
assert rr.missing_from("# Behaviors\nB-1 x\n") == []
assert rr.missing_from("## Behaviours (B-1 to B-3)\nB-1 x\n") == []
assert rr.missing_from("## Behavioural notes\nx\n") == ["Behaviours"]
assert rr.missing_from("## Behaviours\n### B-1\n## Next\n") == []
assert rr.missing_from("## Behaviours\n## Next\nB-1 x\n") == ["Behaviours"]
assert rr.missing_from("## Behaviours\n<!--\nfill in\n-->\n") == ["Behaviours"]
assert rr.missing_from("Behaviours: B-1\n") == ["Behaviours"]
assert rr.missing_from("```sh\n# Behaviours\nx\n```\n") == ["Behaviours"]
assert rr.missing_from("## Behaviours\n```py\n# a comment\n```\n") == []
assert rr.section("## Behaviours\nB-1\n~~~\n## not a heading\n~~~\nB-2\n## Next\n", rr.NEEDED_SECTIONS["Behaviours"]).endswith("B-2")
PY2
    then
        pass "review-round finds the Behaviours section by heading, ignoring template comments"
    else
        fail "review-round Behaviours section parsing"; failed=1
    fi
    out=$(cd "$t/repo" && DESC="$t/desc-none.md" "${rd[@]/#REVIEW_ROUND_HOME=*/REVIEW_ROUND_HOME=$t/log-desc-model}" \
        run --review model --pr 7 2>&1); rc=$?
    if [[ $rc -ne 5 ]] && ! grep -q "not reviewed" <<<"$out"; then
        pass "review-round reviews a model without a Behaviours section"
    else
        fail "review-round model round needs no behaviours (rc=$rc): $out"; failed=1
    fi

    # Two runs at once take different rounds
    (cd "$t/repo" && "${rr[@]}" allow feat 2 --by person >/dev/null)
    (cd "$t/repo" && SLOW=1 "${rr[@]}" run --description "$t/desc.md" --no-post >"$t/p1" 2>&1) &
    (cd "$t/repo" && SLOW=1 "${rr[@]}" run --description "$t/desc.md" --no-post >"$t/p2" 2>&1) &
    wait
    # grep reads the files: piping cat into grep -q fails under pipefail when
    # grep exits on its match while cat is still writing (SIGPIPE).
    if grep -q "round 5/7" "$t/p1" "$t/p2" && grep -q "round 6/7" "$t/p1" "$t/p2"; then
        pass "review-round gives parallel runs different rounds"
    else
        fail "review-round parallel: $(cat "$t/p1" "$t/p2")"; failed=1
    fi

    printf '[{"severity":"low","summary":"r","scenario":"x"}]' > "$t/f.json"
    (cd "$t/repo" && "${rr[@]}" record --findings "$t/f.json" --reviewer sub >/dev/null 2>&1)
    out=$(cd "$t/repo" && "${rr[@]}" run --description "$t/desc.md" 2>&1); rc=$?
    if [[ $rc -eq 3 ]] && grep -q refused <<<"$out"; then
        pass "review-round refuses a round past the limit"
    else
        fail "review-round limit (rc=$rc): $out"; failed=1
    fi
    (cd "$t/repo" && "${rr[@]}" allow feat 1 --by person >/dev/null)
    out=$(cd "$t/repo" && "${rr[@]}" run --description "$t/desc.md" 2>&1); rc=$?
    if [[ $rc -eq 1 ]] && grep -q "round 8/8" <<<"$out"; then
        pass "review-round runs again once a person allows it"
    else
        fail "review-round allow (rc=$rc): $out"; failed=1
    fi

    local before after
    before=$("${rr[@]}" stats 2>&1)
    "${rr[@]}" rotate --force >/dev/null
    (cd "$t/repo" && "${rr[@]}" allow feat 1 --by person >/dev/null)
    (cd "$t/repo" && "${rr[@]}" run --description "$t/desc.md" >/dev/null 2>&1)
    "${rr[@]}" rotate --force >/dev/null
    "${rr[@]}" rotate --keep 1 >/dev/null
    (cd "$t/repo" && "${rr[@]}" allow feat 1 --by person >/dev/null)
    (cd "$t/repo" && "${rr[@]}" run --description "$t/desc.md" >/dev/null 2>&1)
    "${rr[@]}" rotate --force >/dev/null
    "${rr[@]}" rotate --keep 1 >/dev/null
    after=$("${rr[@]}" stats 2>&1)
    if [[ ! -s "$t/log/runs.jsonl" ]] && grep -q "Runs: 8 rounds" <<<"$before" \
        && grep -q "Runs: 10 rounds" <<<"$after" && grep -q "Introduced by fixes: 9 of 28" <<<"$after"; then
        pass "review-round rotate archives and keeps running totals"
    else
        fail "review-round rotate: before=[$before] after=[$after]"; failed=1
    fi
    if "${rr[@]}" status | grep -q "feat"; then
        pass "review-round status lists the branch"
    else
        fail "review-round status"; failed=1
    fi
    rm -rf "$t"
    return $failed
}

# sysbak doctor: backup_dirs and exclude_patterns against rsnapshot.conf
smoke_sysbak_doctor() {
    local script="$REPO_DIR/dot_local/bin/executable_sysbak"
    local t failed=0 out
    t=$(mktemp -d)
    mkdir -p "$t/cfg/sysbak" "$t/a" "$t/b"
    # $t/b/ ends in a slash; setup then writes $t/b// to rsnapshot.conf.
    # x\\y in the config becomes x\y in rsnapshot.conf, through setup's printf %b.
    printf 'backup_dirs=(\n    %s\n    %s\n    %s\n)\nexclude_patterns=(\n    "target/"\n    %s\n)\n' \
        "$t/a" "$t/b/" "$t/gone" "'x\\\\y'" > "$t/cfg/sysbak/config"
    doctor() { XDG_CONFIG_HOME="$t/cfg" SYSBAK_RSNAPSHOT_CONF="$t/rs.conf" bash "$script" doctor 2>&1 || true; }

    # No newline after the last line, as an edited file may have.
    printf 'backup\t%s/\tlocalhost/\nbackup\t%s//\tlocalhost/\nexclude\tx\\y\nexclude\ttarget/' "$t/a" "$t/b" > "$t/rs.conf"
    out=$(doctor)
    if [[ "$out" == *"Matches config:"*"2 backup points, 2 excludes"* && "$out" == *"Not on disk:"*"$t/gone"* ]]; then
        pass "sysbak doctor: rsnapshot.conf matches the config"
    else
        fail "sysbak doctor: matching rsnapshot.conf not reported as a match"; failed=1
    fi

    # Escapes that act across setup's single printf %b: \t splits a line into
    # more fields, and \c ends the output, so z/ is never written.
    local cfg="$t/cfg/sysbak/config"
    cp "$cfg" "$t/config.saved"
    # And \n in an exclude starts a line of its own, here a backup line.
    printf 'backup_dirs=(\n    %s\n)\nexclude_patterns=(\n    %s\n    %s\n    %s\n    "z/"\n)\n' \
        "$t/a" "'a\\tb'" "'q\\nbackup\\t$t/b/'" "'p\\cq'" > "$cfg"
    printf 'exclude\ta\tb\nexclude\tq\nbackup\t%s/\nexclude\tp\nbackup\t%s/\tlocalhost/\n' "$t/b" "$t/a" > "$t/rs.conf"
    out=$(doctor)
    if [[ "$out" == *"Matches config:"*"2 backup points, 3 excludes"* ]]; then
        pass "sysbak doctor: escapes act as setup's printf %b makes them act"
    else
        fail "sysbak doctor: escapes in exclude_patterns read unlike setup writes them"; failed=1
    fi
    mv "$t/config.saved" "$cfg"

    printf 'backup\t%s/\tlocalhost/\nbackup\t%s/\tlocalhost/\nexclude\t*.tmp\n' "$t/a" "$t/other" > "$t/rs.conf"
    out=$(doctor)
    if [[ "$out" == *"Not backed up:"*"$t/b"* && "$out" == *"Extra backup:"*"$t/other"* \
        && "$out" == *"Not excluded:"*"target/"* && "$out" == *"Extra exclude:"*"*.tmp"* ]]; then
        pass "sysbak doctor: each difference from rsnapshot.conf reported"
    else
        fail "sysbak doctor: a difference from rsnapshot.conf went unreported"; failed=1
    fi

    # An empty rsnapshot.conf: every array it fills is empty.
    : > "$t/rs.conf"
    out=$(doctor)
    if [[ "$out" == *"Not backed up:"*"$t/a"* && "$out" != *"unbound variable"* ]]; then
        pass "sysbak doctor: empty rsnapshot.conf reported"
    else
        fail "sysbak doctor: empty rsnapshot.conf not handled"; failed=1
    fi

    rm -f "$t/rs.conf"
    out=$(doctor)
    if [[ "$out" == *"missing or unreadable"* ]]; then
        pass "sysbak doctor: missing rsnapshot.conf reported"
    else
        fail "sysbak doctor: missing rsnapshot.conf not reported"; failed=1
    fi

    unset -f doctor
    rm -rf "$t"
    return $failed
}

# claude-tmp-clean against a fake /tmp/claude-<uid> tree.
smoke_claude_tmp_clean() {
    local script="$REPO_DIR/dot_local/bin/executable_claude-tmp-clean"
    if [[ ! -d /proc/self/fd ]]; then
        skip "claude-tmp-clean (needs Linux /proc)"
        return 0
    fi

    local t failed=0
    t=$(mktemp -d)
    local root="$t/root" projects="$t/projects" p="-home-x-proj"
    local idle=11111111-1111-1111-1111-111111111111
    local recent=22222222-2222-2222-2222-222222222222
    local busy=33333333-3333-3333-3333-333333333333
    local keyring=44444444-4444-4444-4444-444444444444
    local tabbed=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa
    mkdir -p "$projects/$p" "$t/bin" "$t/sbin"
    for s in $idle $recent $busy $keyring $tabbed; do
        mkdir -p "$root/$p/$s/scratchpad"
        touch -d '10 days ago' "$projects/$p/$s.jsonl"
    done
    touch "$projects/$p/$recent.jsonl"

    # Git checkouts in idle folders, made from one parent repo.
    local wt_dirty=55555555-5555-5555-5555-555555555555
    local wt_detached=66666666-6666-6666-6666-666666666666
    local wt_clean=77777777-7777-7777-7777-777777777777
    local clone=88888888-8888-8888-8888-888888888888
    local stash=99999999-9999-9999-9999-999999999999
    local g=(git -c user.name=t -c user.email=t@t -c init.defaultBranch=main)
    "${g[@]}" init -q "$t/repo" && "${g[@]}" -C "$t/repo" commit -q --allow-empty -m one
    for s in $wt_dirty $wt_detached $wt_clean $clone $stash; do
        mkdir -p "$root/$p/$s/scratchpad"
        touch -d '10 days ago' "$projects/$p/$s.jsonl"
    done
    "${g[@]}" -C "$t/repo" worktree add -q -b dirty "$root/$p/$wt_dirty/scratchpad/w"
    echo edit > "$root/$p/$wt_dirty/scratchpad/w/file"
    "${g[@]}" -C "$t/repo" worktree add -q --detach "$root/$p/$wt_detached/scratchpad/w"
    "${g[@]}" -C "$root/$p/$wt_detached/scratchpad/w" commit -q --allow-empty -m detached
    "${g[@]}" -C "$t/repo" worktree add -q -b clean "$root/$p/$wt_clean/scratchpad/w"
    "${g[@]}" clone -q "$t/repo" "$root/$p/$clone/scratchpad/c"
    "${g[@]}" -C "$root/$p/$clone/scratchpad/c" commit -q --allow-empty -m unpushed
    "${g[@]}" -C "$t/repo" commit -q --allow-empty -m two
    "${g[@]}" clone -q "$t/repo" "$root/$p/$stash/scratchpad/c"
    echo work > "$root/$p/$stash/scratchpad/c/file"
    "${g[@]}" -C "$root/$p/$stash/scratchpad/c" stash push -q -u

    # Named gpg-agent so the process name matches. The orphan needs a
    # --homedir in its command line, so it is bash; -c keeps bash from exec'ing sleep.
    cp "$(command -v sleep)" "$t/sbin/gpg-agent"
    cp "$(command -v bash)" "$t/bin/gpg-agent"
    (cd "$root/$p/$busy" && exec sleep 60) &
    local busy_pid=$!
    # A process whose name holds a tab still counts as use.
    # bash, not sleep: sleep can be a multi-call binary that needs its own name.
    cp "$(command -v bash)" "$t/sbin/x"$'\t'"y"
    (cd "$root/$p/$tabbed" && exec "$t/sbin/x"$'\t'"y" -c 'sleep 60; :') &
    local tab_pid=$!
    (cd "$root/$p/$keyring" && exec "$t/sbin/gpg-agent" 60) &
    local agent_pid=$!
    "$t/bin/gpg-agent" -c 'sleep 60; :' --homedir "$root/$p/gone/h" &
    local orphan_pid=$!
    sleep 0.5

    # Build folders in the recent (kept) folder: an idle Cargo one, a fresh one,
    # one in use, and a folder named target that Cargo did not make.
    local tag='Signature: 8a477f597d28d172789f06886806bc55
# This file is a cache directory tag created by cargo.'
    local b="$root/$p/$recent/scratchpad"
    for d in old/target fresh/target busy/target; do
        mkdir -p "$b/$d/debug/deps" && echo "$tag" > "$b/$d/CACHEDIR.TAG"
        touch "$b/$d/debug/deps/lib.rlib"
    done
    mkdir -p "$b/src/target" && touch "$b/src/target/notes.md"
    find "$b/old" "$b/busy" "$b/src" -exec touch -d '3 days ago' {} +
    (cd "$b/busy/target/debug" && exec sleep 60) &
    local build_pid=$!
    # A program run from a build folder; neither its working directory nor its command line names it.
    mkdir -p "$b/run/target/debug" && echo "$tag" > "$b/run/target/CACHEDIR.TAG"
    # bash, not sleep: sleep can be a multi-call binary that needs its own name.
    cp "$(command -v bash)" "$b/run/target/debug/app"
    find "$b/run" -exec touch -d '3 days ago' {} +
    (cd "$t" && exec -a app "$b/run/target/debug/app" -c 'sleep 60; :') &
    local run_pid=$!
    sleep 0.3

    local run=(env CLAUDE_TMP_ROOT="$root" CLAUDE_PROJECTS_DIR="$projects" bash "$script")
    "${run[@]}" >/dev/null 2>&1
    if [[ -d "$root/$p/$idle" && -d "$b/old/target" ]] && kill -0 "$orphan_pid" 2>/dev/null; then
        pass "claude-tmp-clean dry run changes nothing"
    else
        fail "claude-tmp-clean dry run changed something"; failed=1
    fi

    "${run[@]}" --delete >/dev/null 2>&1
    sleep 0.2
    if [[ ! -e "$root/$p/$idle" ]]; then pass "claude-tmp-clean removes an idle folder"
    else fail "claude-tmp-clean left an idle folder"; failed=1; fi
    if [[ -d "$root/$p/$recent" ]]; then pass "claude-tmp-clean keeps a recent session"
    else fail "claude-tmp-clean removed a recent session"; failed=1; fi
    if [[ ! -e "$b/old/target" && -f "$b/fresh/target/CACHEDIR.TAG" ]]; then
        pass "claude-tmp-clean removes an idle build folder and keeps a fresh one"
    else
        fail "claude-tmp-clean got the idle or fresh build folder wrong"; failed=1
    fi
    if [[ -d "$b/busy/target" ]]; then pass "claude-tmp-clean keeps a build folder in use"
    else fail "claude-tmp-clean removed a build folder in use"; failed=1; fi
    if [[ -x "$b/run/target/debug/app" ]]; then pass "claude-tmp-clean keeps a build folder whose program runs"
    else fail "claude-tmp-clean removed a build folder whose program runs"; failed=1; fi
    if [[ -f "$b/src/target/notes.md" ]]; then pass "claude-tmp-clean keeps a target folder Cargo did not make"
    else fail "claude-tmp-clean removed a target folder Cargo did not make"; failed=1; fi
    kill "$build_pid" 2>/dev/null || true; wait "$build_pid" 2>/dev/null || true
    "${run[@]}" --delete --keep-builds >/dev/null 2>&1

    if [[ -d "$b/busy/target" ]]; then pass "claude-tmp-clean --keep-builds leaves build folders"
    else fail "claude-tmp-clean --keep-builds removed a build folder"; failed=1; fi
    # A newline in a folder name: find's output for "$b/a<NL>b/target" must not
    # be read as a second path, "b/target", relative to the working directory.
    mkdir -p "$b/a"$'\n'"b/target" "$t/b/target"
    echo "$tag" > "$b/a"$'\n'"b/target/CACHEDIR.TAG"
    echo "$tag" > "$t/b/target/CACHEDIR.TAG"
    # And a build folder with a newline in its path, in use.
    mkdir -p "$b/u"$'\n'"v/target/debug"
    echo "$tag" > "$b/u"$'\n'"v/target/CACHEDIR.TAG"
    find "$b/a"$'\n'"b" "$b/u"$'\n'"v" "$t/b" -exec touch -d '3 days ago' {} +
    (cd "$b/u"$'\n'"v/target/debug" && exec sleep 60) &
    local nl_pid=$!
    sleep 0.3
    (cd "$t" && "${run[@]}" --delete >/dev/null 2>&1)
    if [[ -f "$t/b/target/CACHEDIR.TAG" && ! -e "$b/a"$'\n'"b/target" ]]; then
        pass "claude-tmp-clean reads a folder name with a newline as one path"
    else
        fail "claude-tmp-clean split a folder name with a newline"; failed=1
    fi
    if [[ -d "$b/u"$'\n'"v/target" ]]; then
        pass "claude-tmp-clean keeps a build folder in use whose path has a newline"
    else
        fail "claude-tmp-clean removed a build folder in use whose path has a newline"; failed=1
    fi
    kill "$nl_pid" 2>/dev/null || true; wait "$nl_pid" 2>/dev/null || true
    if [[ -d "$root/$p/$tabbed" ]]; then pass "claude-tmp-clean keeps a folder used by a process with a tab in its name"
    else fail "claude-tmp-clean removed a folder used by a process with a tab in its name"; failed=1; fi
    if [[ -d "$root/$p/$busy" ]]; then pass "claude-tmp-clean keeps a folder in use"
    else fail "claude-tmp-clean removed a folder in use"; failed=1; fi
    if [[ ! -e "$root/$p/$keyring" ]]; then pass "claude-tmp-clean ignores gpg daemons as use"
    else fail "claude-tmp-clean kept a folder only gpg-agent used"; failed=1; fi
    if ! kill -0 "$orphan_pid" 2>/dev/null; then pass "claude-tmp-clean stops an orphaned gpg daemon"
    else fail "claude-tmp-clean left an orphaned gpg daemon"; failed=1; fi

    if [[ -d "$root/$p/$wt_dirty" ]]; then pass "claude-tmp-clean keeps a worktree with uncommitted changes"
    else fail "claude-tmp-clean removed a worktree with uncommitted changes"; failed=1; fi
    if [[ -d "$root/$p/$wt_detached" ]]; then pass "claude-tmp-clean keeps commits no branch holds"
    else fail "claude-tmp-clean removed commits no branch holds"; failed=1; fi
    if [[ -d "$root/$p/$clone" ]]; then pass "claude-tmp-clean keeps a clone with unpushed commits"
    else fail "claude-tmp-clean removed a clone with unpushed commits"; failed=1; fi
    if [[ -d "$root/$p/$stash" ]]; then pass "claude-tmp-clean keeps a clone with a stash"
    else fail "claude-tmp-clean removed a clone with a stash"; failed=1; fi
    if [[ ! -e "$root/$p/$wt_clean" ]] && ! git -C "$t/repo" worktree list | grep -qF "$wt_clean"; then
        pass "claude-tmp-clean removes a clean worktree and unregisters it"
    else
        fail "claude-tmp-clean left a clean worktree or its registration"; failed=1
    fi

    if CLAUDE_TMP_ROOT="$root" bash "$script" --days x >/dev/null 2>&1; then
        fail "claude-tmp-clean accepted --days x"; failed=1
    else
        pass "claude-tmp-clean rejects a bad --days"
    fi
    if CLAUDE_TMP_ROOT="$root" bash "$script" --build-days x >/dev/null 2>&1; then
        fail "claude-tmp-clean accepted --build-days x"; failed=1
    else
        pass "claude-tmp-clean rejects a bad --build-days"
    fi

    # The root moved (CLAUDE_CODE_TMPDIR): the old root is cleaned too, once,
    # even when the new root is reached through a symlink.
    local moved="$t/moved" legacy="$t/legacy"
    mkdir -p "$moved/claude-$(id -u)/$p" "$legacy/$p/$idle/scratchpad"
    ln -s "$legacy" "$t/legacy-link"
    if env -u CLAUDE_TMP_ROOT CLAUDE_CODE_TMPDIR="$moved" CLAUDE_TMP_LEGACY_ROOT="$legacy" \
           CLAUDE_PROJECTS_DIR="$projects" bash "$script" --delete >/dev/null 2>&1 &&
       [[ ! -e "$legacy/$p/$idle" ]]; then
        pass "claude-tmp-clean also cleans the old root after the root moved"
    else
        fail "claude-tmp-clean left the old root after the root moved"; failed=1
    fi
    local same
    same=$(env -u CLAUDE_TMP_ROOT CLAUDE_CODE_TMPDIR="$moved/" CLAUDE_TMP_LEGACY_ROOT="$t/legacy-link/../moved/claude-$(id -u)" \
           CLAUDE_PROJECTS_DIR="$projects" bash "$script" 2>&1 | grep -c '^Kept' || true)
    if [[ "$same" == 1 ]]; then pass "claude-tmp-clean cleans one root once when both paths name it"
    else fail "claude-tmp-clean cleaned one root $same times"; failed=1; fi

    pkill -P "$run_pid" 2>/dev/null || true   # its sleep
    pkill -P "$tab_pid" 2>/dev/null || true   # its sleep
    kill "$busy_pid" "$agent_pid" "$orphan_pid" "$build_pid" "$run_pid" "$tab_pid" 2>/dev/null || true
    wait 2>/dev/null || true
    rm -rf "$t"
    return $failed
}

# Print summary
print_summary() {
    print_header "Summary"

    local total=$((pass_count + fail_count + skip_count))
    echo -e "  Total:   $total"
    echo -e "  ${GREEN}Passed:  $pass_count${NC}"
    if [[ $fail_count -gt 0 ]]; then
        echo -e "  ${RED}Failed:  $fail_count${NC}"
    else
        echo -e "  Failed:  $fail_count"
    fi
    if [[ $skip_count -gt 0 ]]; then
        echo -e "  ${YELLOW}Skipped: $skip_count${NC}"
    else
        echo -e "  Skipped: $skip_count"
    fi
    echo ""

    if [[ $fail_count -gt 0 ]]; then
        echo -e "${RED}Some tests failed!${NC}"
        return 1
    else
        echo -e "${GREEN}All tests passed!${NC}"
        return 0
    fi
}

# Main
main() {
    local mode="${1:-all}"

    echo -e "${BLUE}Dotfiles Test Runner${NC}"
    echo -e "Mode: $mode"

    cd "$REPO_DIR"

    local exit_code=0

    case "$mode" in
        all)
            run_lint || exit_code=1
            run_syntax || exit_code=1
            run_templates || exit_code=1
            run_smoke || exit_code=1
            ;;
        quick)
            run_lint || exit_code=1
            run_syntax || exit_code=1
            ;;
        lint)
            run_lint || exit_code=1
            ;;
        syntax)
            run_syntax || exit_code=1
            ;;
        templates)
            run_templates || exit_code=1
            ;;
        smoke)
            run_smoke || exit_code=1
            ;;
        *)
            echo "Unknown mode: $mode"
            echo "Usage: $0 [all|quick|lint|syntax|templates|smoke]"
            exit 1
            ;;
    esac

    print_summary || exit_code=1

    exit $exit_code
}

main "$@"
