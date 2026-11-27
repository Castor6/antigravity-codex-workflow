#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd -P)"
WRAPPER="$ROOT_DIR/skills/codex-worker/scripts/run_codex.sh"

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
[[ -z "$TMP_BASE" ]] && TMP_BASE="/"
TMP_ROOT="$(mktemp -d "${TMP_BASE}/acw-test.XXXXXX")"
TMP_ROOT="$(CDPATH= cd -- "$TMP_ROOT" && pwd -P)"
trap 'rm -rf "$TMP_ROOT"' EXIT

FAKE_BIN="$TMP_ROOT/bin"
WORK_REPO="$TMP_ROOT/repo"
CALLER_DIR="$TMP_ROOT/caller"
EXTRA_DIR="$TMP_ROOT/extra"
mkdir -p "$FAKE_BIN" "$WORK_REPO" "$CALLER_DIR" "$EXTRA_DIR"

cat >"$FAKE_BIN/codex" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

OUT_PATH=""
ARGS_LOG="${MOCK_CODEX_ARGS_FILE:?}"
STDIN_LOG="${MOCK_CODEX_STDIN_FILE:-}"
: >"$ARGS_LOG"
printf 'PWD=%s\n' "$(pwd -P)" >>"$ARGS_LOG"

prev=""
READ_STDIN=0
for arg in "$@"; do
  printf 'ARG=%s\n' "$arg" >>"$ARGS_LOG"
  if [[ "$prev" == "-o" ]]; then
    OUT_PATH="$arg"
  fi
  if [[ "$arg" == "-" ]]; then
    READ_STDIN=1
  fi
  prev="$arg"
done

if [[ "$READ_STDIN" -eq 1 && -n "$STDIN_LOG" ]]; then
  cat >"$STDIN_LOG"
fi

echo "[mcp-noise] connecting to noisy server..."
echo "[hook-noise] session hook initialized"
echo "workdir: ${MOCK_CODEX_WORKDIR:-$(pwd -P)}"
echo "session id: 11111111-2222-3333-4444-555555555555"
if [[ "${MOCK_CODEX_PROMPT_TOKENS_NOISE:-0}" == "1" ]]; then
  echo "tokens used"
  echo "the reported count"
fi
echo "tokens used"
echo "12,345"

if [[ "${MOCK_CODEX_FAIL:-0}" == "1" ]]; then
  echo "fatal: simulated codex failure" >&2
  exit 17
fi

if [[ -n "$OUT_PATH" ]]; then
  printf 'CLEAN REPORT BODY\n' >"$OUT_PATH"
fi
EOF
chmod +x "$FAKE_BIN/codex"

PASS=0
FAIL=0

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if grep -Fq -- "$needle" <<<"$haystack"; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: $label (expected to find: $needle)" >&2
    echo "--- actual output ---" >&2
    echo "$haystack" >&2
    FAIL=$((FAIL + 1))
  fi
}

assert_not_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if grep -Fq -- "$needle" <<<"$haystack"; then
    echo "FAIL: $label (did not expect to find: $needle)" >&2
    echo "--- actual output ---" >&2
    echo "$haystack" >&2
    FAIL=$((FAIL + 1))
  else
    PASS=$((PASS + 1))
  fi
}

assert_eq() {
  local actual="$1"
  local expected="$2"
  local label="$3"
  if [[ "$actual" == "$expected" ]]; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: $label (expected '$expected', got '$actual')" >&2
    FAIL=$((FAIL + 1))
  fi
}

assert_line() {
  local haystack="$1"
  local expected_line="$2"
  local label="$3"
  if grep -Fxq -- "$expected_line" <<<"$haystack"; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: $label (expected exact line: $expected_line)" >&2
    echo "--- actual output ---" >&2
    echo "$haystack" >&2
    FAIL=$((FAIL + 1))
  fi
}

assert_not_line() {
  local haystack="$1"
  local forbidden_line="$2"
  local label="$3"
  if grep -Fxq -- "$forbidden_line" <<<"$haystack"; then
    echo "FAIL: $label (did not expect exact line: $forbidden_line)" >&2
    echo "--- actual output ---" >&2
    echo "$haystack" >&2
    FAIL=$((FAIL + 1))
  else
    PASS=$((PASS + 1))
  fi
}

assert_adjacent_args() {
  local file="$1"
  local first="$2"
  local second="$3"
  local label="$4"
  if awk -v a="ARG=$first" -v b="ARG=$second" '
    prev == a && $0 == b { found = 1; exit }
    { prev = $0 }
    END { exit (found ? 0 : 1) }
  ' "$file"; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: $label (expected adjacent args: $first -> $second)" >&2
    cat "$file" >&2
    FAIL=$((FAIL + 1))
  fi
}

echo "Running offline tests for run_codex.sh..."

# 1. exec mode: noise isolation, session_id/tokens extraction (ignoring prompt noise),
#    relative --out/--log/--add-dir resolution, CDPATH safety, and stdin prompt passing via '-'
ARGS_1="$TMP_ROOT/args1.txt"
STDIN_1="$TMP_ROOT/stdin1.txt"
OUT_1="$(
  CDPATH=.
  export CDPATH
  cd "$CALLER_DIR" && \
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_1" MOCK_CODEX_STDIN_FILE="$STDIN_1" \
  MOCK_CODEX_PROMPT_TOKENS_NOISE=1 \
  bash "$WRAPPER" \
    --mode exec \
    --sandbox read-only \
    --model gpt-6.2-sol \
    --effort high \
    --worktree \
    --cwd "$WORK_REPO" \
    --add-dir "../extra" \
    --out "./nested/report.md" \
    --log "./nested/raw.log" \
    --prompt "--help or - Audit this"
)"
ARGS_1_CONTENT="$(cat "$ARGS_1")"
assert_contains "$OUT_1" "status: ok (exit 0)" "exec status ok"
assert_contains "$OUT_1" "session_id: 11111111-2222-3333-4444-555555555555" "exec extracts session_id"
assert_contains "$OUT_1" "tokens_used: 12,345" "exec extracts last valid numeric tokens_used"
assert_contains "$OUT_1" "CLEAN REPORT BODY" "exec prints clean -o report"
assert_not_contains "$OUT_1" "[mcp-noise]" "exec isolates MCP noise out of stdout"
assert_contains "$ARGS_1_CONTENT" "PWD=$WORK_REPO" "exec runs inside --cwd even with CDPATH=."
assert_adjacent_args "$ARGS_1" "-m" "gpt-6.2-sol" "exec passes -m gpt-6.2-sol"
assert_adjacent_args "$ARGS_1" "-c" 'model_reasoning_effort="high"' "exec passes quoted effort"
assert_contains "$ARGS_1_CONTENT" "ARG=--worktree" "exec passes --worktree"
assert_adjacent_args "$ARGS_1" "-s" "read-only" "exec passes -s read-only"
assert_adjacent_args "$ARGS_1" "--add-dir" "$EXTRA_DIR" "exec resolves --add-dir relative to caller"
assert_line "$ARGS_1_CONTENT" "ARG=-" "exec passes '-' so dash-prefixed prompts are not parsed as flags"
assert_eq "$(cat "$STDIN_1")" "--help or - Audit this" "dash-prefixed prompt forwarded via stdin"
assert_eq "$(cat "$CALLER_DIR/nested/report.md")" "CLEAN REPORT BODY" "relative --out resolves against caller dir"
assert_contains "$(cat "$CALLER_DIR/nested/raw.log")" "[mcp-noise]" "raw log captures isolated noise"

# 2. resume mode: explicit --cwd + --sandbox read-only before subcommand, env defaults, stdin prompt
ARGS_2="$TMP_ROOT/args2.txt"
STDIN_2="$TMP_ROOT/stdin2.txt"
OUT_2="$(
  printf 'Trim bloated tests' | \
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_2" MOCK_CODEX_STDIN_FILE="$STDIN_2" \
  CODEX_WORKER_MODEL="gpt-6.2-sol" CODEX_WORKER_EFFORT="medium" \
  bash "$WRAPPER" --mode resume --session "abc-123" --cwd "$WORK_REPO" --sandbox read-only
)"
ARGS_2_CONTENT="$(cat "$ARGS_2")"
assert_contains "$OUT_2" "mode: resume" "resume mode header"
assert_adjacent_args "$ARGS_2" "-C" "$WORK_REPO" "resume passes -C before subcommand when --cwd set"
assert_adjacent_args "$ARGS_2" "-s" "read-only" "resume passes -s read-only when --sandbox set"
assert_contains "$ARGS_2_CONTENT" "ARG=resume" "resume subcommand"
assert_adjacent_args "$ARGS_2" "abc-123" "-" "resume passes session id and stdin marker"
assert_adjacent_args "$ARGS_2" "-m" "gpt-6.2-sol" "env CODEX_WORKER_MODEL applies"
assert_adjacent_args "$ARGS_2" "-c" 'model_reasoning_effort="medium"' "env CODEX_WORKER_EFFORT applies"
assert_eq "$(cat "$STDIN_2")" "Trim bloated tests" "stdin prompt forwarded in resume"

# 3. resume mode without --cwd omits -C and reports actual workdir from Codex log
ARGS_2B="$TMP_ROOT/args2b.txt"
OUT_2B="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_2B" MOCK_CODEX_WORKDIR="/original/session/repo" \
  bash "$WRAPPER" --mode resume --session "abc-123" --prompt "Check status"
)"
assert_not_contains "$(cat "$ARGS_2B")" "ARG=-C" "resume without --cwd does not force -C"
assert_contains "$OUT_2B" "cwd: /original/session/repo" "resume reports workdir from Codex output"

# 4. review mode (scoped): omits prompt, enforces -s read-only, overrides review_model
ARGS_3="$TMP_ROOT/args3.txt"
OUT_3="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_3" \
  bash "$WRAPPER" \
    --mode review \
    --model gpt-6.2-sol \
    --effort xhigh \
    --cwd "$WORK_REPO" \
    --review-flag --base main </dev/null
)"
ARGS_3_CONTENT="$(cat "$ARGS_3")"
assert_contains "$OUT_3" "mode: review" "scoped review mode header"
assert_adjacent_args "$ARGS_3" "-s" "read-only" "review enforces -s read-only before subcommand"
assert_contains "$ARGS_3_CONTENT" "ARG=review" "review subcommand"
assert_adjacent_args "$ARGS_3" "-c" 'review_model="gpt-6.2-sol"' "review overrides review_model when --model is set"
assert_adjacent_args "$ARGS_3" "--base" "main" "review passes --base main"
assert_not_line "$ARGS_3_CONTENT" "ARG=--uncommitted" "review omits --uncommitted when --base is set"
assert_not_line "$ARGS_3_CONTENT" "ARG=-" "scoped review does not pass prompt arg"

# 5. review mode (custom prompt only, no --review-flag): passes '-' and omits --uncommitted
ARGS_3B="$TMP_ROOT/args3b.txt"
STDIN_3B="$TMP_ROOT/stdin3b.txt"
OUT_3B="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_3B" MOCK_CODEX_STDIN_FILE="$STDIN_3B" \
  bash "$WRAPPER" \
    --mode review \
    --model gpt-6.2-sol \
    --effort xhigh \
    --cwd "$WORK_REPO" \
    --prompt "Audit contract drift"
)"
ARGS_3B_CONTENT="$(cat "$ARGS_3B")"
assert_contains "$OUT_3B" "status: ok (exit 0)" "custom prompt review succeeds"
assert_not_line "$ARGS_3B_CONTENT" "ARG=--uncommitted" "custom prompt review omits --uncommitted"
assert_line "$ARGS_3B_CONTENT" "ARG=-" "custom prompt review reads prompt from stdin"
assert_eq "$(cat "$STDIN_3B")" "Audit contract drift" "custom review prompt forwarded"

# 6. review mode rejects combining --review-flag with --prompt
set +e
ERR_CONFLICT="$(
  PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" \
    --mode review --cwd "$WORK_REPO" --review-flag --uncommitted --prompt "Audit" 2>&1
)"
RC_CONFLICT=$?
set -e
assert_eq "$RC_CONFLICT" "2" "review rejects combining --review-flag and --prompt"
assert_contains "$ERR_CONFLICT" "does not allow combining --review-flag" "review conflict prints actionable message"

# 7. failed run does not print stale --out file, and --out == --log is rejected
STALE_OUT="$TMP_ROOT/stale.md"
printf 'STALE PRIOR REPORT\n' >"$STALE_OUT"
ARGS_4="$TMP_ROOT/args4.txt"
set +e
OUT_4="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_4" MOCK_CODEX_FAIL=1 \
  bash "$WRAPPER" --cwd "$WORK_REPO" --out "$STALE_OUT" --prompt "Trigger error" 2>&1
)"
RC_4=$?
set -e
assert_eq "$RC_4" "17" "propagates codex non-zero exit code"
assert_contains "$OUT_4" "status: failed (exit 17)" "prints failed status"
assert_not_contains "$OUT_4" "STALE PRIOR REPORT" "failed run never prints stale --out content"
assert_contains "$OUT_4" "simulated codex failure" "prints error log tail on failure"
assert_eq "$(cat "$STALE_OUT")" "STALE PRIOR REPORT" "failed run does not corrupt pre-existing --out"

set +e
ERR_SAME="$(
  PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --cwd "$WORK_REPO" --out "$TMP_ROOT/same.txt" --log "$TMP_ROOT/same.txt" --prompt "hi" 2>&1
)"
RC_SAME=$?
set -e
assert_eq "$RC_SAME" "2" "rejects identical --out and --log"
assert_contains "$ERR_SAME" "must point to different files" "prints same-file error"

# 8. relative TMPDIR resolves cleanly when --cwd differs
ARGS_TMP="$TMP_ROOT/args_tmp.txt"
OUT_TMP="$(
  cd "$CALLER_DIR" && \
  TMPDIR="." PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_TMP" \
  bash "$WRAPPER" --cwd "$WORK_REPO" --prompt "Relative tmpdir check"
)"
assert_contains "$OUT_TMP" "CLEAN REPORT BODY" "relative TMPDIR still captures -o report across --cwd"

# 9. argument validation: invalid --effort, --sandbox, --worktree in review, duplicate --review-flag
set +e
ERR_EFFORT="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --cwd "$WORK_REPO" --effort turbo --prompt "hi" 2>&1)"
RC_EFFORT=$?
ERR_SANDBOX="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --cwd "$WORK_REPO" --sandbox bogus --prompt "hi" 2>&1)"
RC_SANDBOX=$?
ERR_WT="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --mode review --worktree --cwd "$WORK_REPO" </dev/null 2>&1)"
RC_WT=$?
ERR_DUP="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --mode review --review-flag --base main --review-flag --uncommitted --cwd "$WORK_REPO" </dev/null 2>&1)"
RC_DUP=$?
ERR_BADBASE="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --mode review --review-flag --base -h --cwd "$WORK_REPO" </dev/null 2>&1)"
RC_BADBASE=$?
set -e
assert_eq "$RC_EFFORT" "2" "rejects invalid --effort with exit 2"
assert_contains "$ERR_EFFORT" "unsupported --effort" "prints effort error message"
assert_eq "$RC_SANDBOX" "2" "rejects invalid --sandbox with exit 2"
assert_contains "$ERR_SANDBOX" "unsupported --sandbox" "prints sandbox error message"
assert_eq "$RC_WT" "2" "rejects --worktree outside exec mode"
assert_eq "$RC_DUP" "2" "rejects duplicate --review-flag"
assert_eq "$RC_BADBASE" "2" "rejects flag-like value for --base"

echo "Passed: $PASS, Failed: $FAIL"
if [[ $FAIL -ne 0 ]]; then
  exit 1
fi
