#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(CDPATH= cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
WRAPPER="$ROOT_DIR/skills/codex-worker/scripts/run_codex.sh"
SKILL_FILE="$ROOT_DIR/skills/codex-worker/SKILL.md"

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
[[ -z "$TMP_BASE" ]] && TMP_BASE="/"
TMP_ROOT="$(mktemp -d "${TMP_BASE}/acw-test.XXXXXX")"
TMP_ROOT="$(CDPATH= cd -P -- "$TMP_ROOT" && pwd -P)"
trap 'rm -rf -- "$TMP_ROOT"' EXIT

# Keep all default wrapper temp files contained inside TMP_ROOT so the test leaves no leftovers.
export TMPDIR="$TMP_ROOT"
# Isolate tests from any real ~/.codex-worker/config.toml and audit ledger on the host machine.
export CODEX_WORKER_CONFIG=""
export CODEX_WORKER_AUDIT="off"
export CODEX_WORKER_AUDIT_DIR="$TMP_ROOT/audit-isolated"
# Isolate caller detection from the host agent running this test (e.g. Claude Code or Antigravity).
unset CLAUDECODE CLAUDE_CODE_SESSION_ID CLAUDE_CODE_ENTRYPOINT CLAUDE_CONFIG_DIR ANTIGRAVITY_AGENT ANTIGRAVITY_CONVERSATION_ID ANTIGRAVITY_TRAJECTORY_ID ANTIGRAVITY_PROJECT_ID ANTIGRAVITY_LS_ADDRESS ANTIGRAVITY_CSRF_TOKEN 2>/dev/null || true

FAKE_BIN="$TMP_ROOT/bin"
WORK_REPO="$TMP_ROOT/repo"
CALLER_DIR="$TMP_ROOT/caller"
EXTRA_DIR="$TMP_ROOT/extra"
SYM_PARENT="$TMP_ROOT/real-parent/nested"
mkdir -p -- "$FAKE_BIN" "$WORK_REPO" "$CALLER_DIR" "$EXTRA_DIR" "$SYM_PARENT" "$CALLER_DIR/-"
ln -s "$SYM_PARENT" "$TMP_ROOT/link-nested"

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

if [[ -n "${MOCK_CODEX_WRITE_FILE:-}" ]]; then
  printf 'partial edit before interrupt\n' >"$MOCK_CODEX_WRITE_FILE"
fi
if [[ -n "${MOCK_CODEX_NESTED_WRAPPER:-}" ]]; then
  nested_status=0
  MOCK_CODEX_NESTED_WRAPPER= bash "$MOCK_CODEX_NESTED_WRAPPER" --prompt "Nested task" || nested_status=$?
  printf 'nested exit: %s\n' "$nested_status"
fi
if [[ -n "${MOCK_CODEX_LATE_FILE:-}" ]]; then
  if [[ "${MOCK_CODEX_LATE_NEW_SESSION:-0}" == "1" ]] && command -v perl >/dev/null 2>&1; then
    perl -MPOSIX=setsid -e 'setsid(); exec @ARGV' sh -c 'sleep 0.6; echo late > "$1"' _ "$MOCK_CODEX_LATE_FILE" &
  else
    (sleep 0.6; echo late >"$MOCK_CODEX_LATE_FILE") &
  fi
fi
if [[ "${MOCK_CODEX_IGNORE_TERM:-0}" == "1" ]]; then
  trap '' TERM
fi
if [[ -n "${MOCK_CODEX_PID_FILE:-}" ]]; then
  printf '%s %s\n' "$$" "$PPID" >"$MOCK_CODEX_PID_FILE"
fi
if [[ "${MOCK_CODEX_SLEEP:-0}" -gt 0 ]]; then
  exec sleep "$MOCK_CODEX_SLEEP"
fi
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

# 1. exec mode: --color never, noise isolation, session_id/tokens extraction, relative & dash-prefixed paths, CDPATH safety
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
    --out "-out/report.md" \
    --log "-logs/raw.log" \
    --prompt "--help or - Audit this"
)"
ARGS_1_CONTENT="$(cat "$ARGS_1")"
assert_contains "$OUT_1" "status: ok (exit 0)" "exec status ok"
assert_contains "$OUT_1" "session_id: 11111111-2222-3333-4444-555555555555" "exec extracts session_id"
assert_contains "$OUT_1" "tokens_used: 12,345" "exec extracts last valid numeric tokens_used"
assert_contains "$OUT_1" "CLEAN REPORT BODY" "exec prints clean -o report"
assert_not_contains "$OUT_1" "[mcp-noise]" "exec isolates MCP noise out of stdout"
assert_contains "$ARGS_1_CONTENT" "PWD=$WORK_REPO" "exec runs inside --cwd even with CDPATH=."
assert_adjacent_args "$ARGS_1" "--color" "never" "exec passes --color never"
assert_adjacent_args "$ARGS_1" "-m" "gpt-6.2-sol" "exec passes -m gpt-6.2-sol"
assert_adjacent_args "$ARGS_1" "-c" 'model_reasoning_effort="high"' "exec passes quoted effort"
assert_contains "$ARGS_1_CONTENT" "ARG=--worktree" "exec passes --worktree"
assert_adjacent_args "$ARGS_1" "-s" "read-only" "exec passes -s read-only"
assert_adjacent_args "$ARGS_1" "--add-dir" "$EXTRA_DIR" "exec resolves --add-dir relative to caller"
assert_line "$ARGS_1_CONTENT" "ARG=-" "exec passes '-' so dash-prefixed prompts are not parsed as flags"
assert_eq "$(cat "$STDIN_1")" "--help or - Audit this" "dash-prefixed prompt forwarded via stdin"
assert_eq "$(cat "$CALLER_DIR/-out/report.md")" "CLEAN REPORT BODY" "dash-prefixed relative --out resolves cleanly"
assert_contains "$(cat "$CALLER_DIR/-logs/raw.log")" "[mcp-noise]" "dash-prefixed relative --log resolves cleanly"

# 1b. physical --cwd resolution (symlink/.. and directory literally named '-')
ARGS_1B="$TMP_ROOT/args1b.txt"
OUT_1B="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_1B" \
  bash "$WRAPPER" --cwd "$TMP_ROOT/link-nested/.." --prompt "Physical symlink parent"
)"
assert_contains "$(cat "$ARGS_1B")" "PWD=$TMP_ROOT/real-parent" "--cwd resolves symlink/.. physically"
assert_contains "$OUT_1B" "status: ok (exit 0)" "physical symlink --cwd succeeds"

ARGS_1C="$TMP_ROOT/args1c.txt"
OUT_1C="$(
  cd "$CALLER_DIR" && \
  OLDPWD="$WORK_REPO" PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_1C" \
  bash "$WRAPPER" --cwd "-" --prompt "Dash directory check"
)"
assert_contains "$(cat "$ARGS_1C")" "PWD=$CALLER_DIR/-" "--cwd '-' resolves literal directory instead of OLDPWD"
assert_contains "$OUT_1C" "status: ok (exit 0)" "--cwd '-' succeeds"

# 2. resume mode: requires --session, passes -C/-s before subcommand, env defaults, stdin prompt
ARGS_2="$TMP_ROOT/args2.txt"
STDIN_2="$TMP_ROOT/stdin2.txt"
OUT_2="$(
  printf 'Trim bloated tests' | \
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_2" MOCK_CODEX_STDIN_FILE="$STDIN_2" \
  CODEX_WORKER_MODEL="gpt-6.2-sol" CODEX_WORKER_EFFORT="medium" \
  bash "$WRAPPER" --mode resume --session "11111111-2222-3333-4444-555555555555" --cwd "$WORK_REPO" --sandbox read-only
)"
ARGS_2_CONTENT="$(cat "$ARGS_2")"
assert_contains "$OUT_2" "mode: resume" "resume mode header"
assert_adjacent_args "$ARGS_2" "--color" "never" "resume passes --color never"
assert_adjacent_args "$ARGS_2" "-C" "$WORK_REPO" "resume passes -C before subcommand when --cwd set"
assert_adjacent_args "$ARGS_2" "-s" "read-only" "resume passes -s read-only when --sandbox set"
assert_contains "$ARGS_2_CONTENT" "ARG=resume" "resume subcommand"
assert_adjacent_args "$ARGS_2" "11111111-2222-3333-4444-555555555555" "-" "resume passes session id and stdin marker"
assert_adjacent_args "$ARGS_2" "-m" "gpt-6.2-sol" "env CODEX_WORKER_MODEL applies"
assert_adjacent_args "$ARGS_2" "-c" 'model_reasoning_effort="medium"' "env CODEX_WORKER_EFFORT applies"
assert_eq "$(cat "$STDIN_2")" "Trim bloated tests" "stdin prompt forwarded in resume"

# 2b. resume without --session is rejected (prevents silent new-thread fallback)
set +e
ERR_NO_SESS="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --mode resume --cwd "$WORK_REPO" --prompt "Continue" 2>&1)"
RC_NO_SESS=$?
set -e
assert_eq "$RC_NO_SESS" "2" "resume without --session fails fast with exit 2"
assert_contains "$ERR_NO_SESS" "--session <id> is required" "resume missing-session error is clear"

RC_INVALID_SESS=0
ERR_INVALID_SESS="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --mode resume --session "abc-123" --prompt "Continue" 2>&1)" || RC_INVALID_SESS=$?
assert_eq "$RC_INVALID_SESS" "2" "resume rejects a non-UUID --session"
assert_contains "$ERR_INVALID_SESS" "expected an 8-4-4-4-12 hex UUID" "resume invalid-session error is clear"

# 3. resume mode without --cwd omits -C and reports actual workdir from Codex log
ARGS_2B="$TMP_ROOT/args2b.txt"
OUT_2B="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_2B" MOCK_CODEX_WORKDIR="/original/session/repo" \
  bash "$WRAPPER" --mode resume --session "ABCDEF01-2222-3333-4444-555555555555" --prompt "Check status"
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
assert_adjacent_args "$ARGS_3" "--color" "never" "review passes --color never"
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

# 7. failed run preserves existing --out; --out/--log collisions via direct path, symlink, hardlink, and directory are rejected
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

ln -s "$STALE_OUT" "$TMP_ROOT/sym-log.log"
ln "$STALE_OUT" "$TMP_ROOT/hard-log.log"
ln -s "$TMP_ROOT/dangling-target.md" "$TMP_ROOT/dangling-log.log"

set +e
ERR_SAME="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --cwd "$WORK_REPO" --out "$TMP_ROOT/same.txt" --log "$TMP_ROOT/same.txt" --prompt "hi" 2>&1)"
RC_SAME=$?
ERR_SYM="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --cwd "$WORK_REPO" --out "$STALE_OUT" --log "$TMP_ROOT/sym-log.log" --prompt "hi" 2>&1)"
RC_SYM=$?
ERR_HARD="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --cwd "$WORK_REPO" --out "$STALE_OUT" --log "$TMP_ROOT/hard-log.log" --prompt "hi" 2>&1)"
RC_HARD=$?
ERR_DANG="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --cwd "$WORK_REPO" --out "$TMP_ROOT/dangling-target.md" --log "$TMP_ROOT/dangling-log.log" --prompt "hi" 2>&1)"
RC_DANG=$?
ERR_DIR="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --cwd "$WORK_REPO" --out "$WORK_REPO" --prompt "hi" 2>&1)"
RC_DIR=$?
set -e
assert_eq "$RC_SAME" "2" "rejects identical --out and --log"
assert_eq "$RC_SYM" "2" "rejects symlink --log pointing to --out"
assert_eq "$RC_HARD" "2" "rejects hardlink --log sharing inode with --out"
assert_eq "$RC_DANG" "2" "rejects dangling symlink --log pointing to --out"
assert_eq "$RC_DIR" "2" "rejects directory path passed to --out"
assert_eq "$(cat "$STALE_OUT")" "STALE PRIOR REPORT" "collision checks do not truncate existing --out"

# 8. relative TMPDIR resolves cleanly when --cwd differs
ARGS_TMP="$TMP_ROOT/args_tmp.txt"
OUT_TMP="$(
  cd "$CALLER_DIR" && \
  TMPDIR="." PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_TMP" \
  bash "$WRAPPER" --cwd "$WORK_REPO" --prompt "Relative tmpdir check"
)"
assert_contains "$OUT_TMP" "CLEAN REPORT BODY" "relative TMPDIR still captures -o report across --cwd"

# 9. Both signals cancel descendants before reporting. A TERM-ignoring child requires KILL.
assert_interruption() {
  local label="$1" signal="$2" expected_rc="$3" ignore_term="$4"
  local worktree="$TMP_ROOT/sig-$label" pid_file="$TMP_ROOT/$label.pid"
  local report="$TMP_ROOT/$label.stdout" late_file="" wrapper_pid child_pid parent_pid watchdog_pid
  local rc=0 timed_out=0 child_alive=0
  mkdir -p -- "$worktree"
  git -C "$worktree" init -q
  [[ "$ignore_term" == "1" ]] || late_file="$worktree/late.txt"

  # Job control gives the asynchronous wrapper a normal SIGINT disposition.
  set -m
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$TMP_ROOT/$label.args" MOCK_CODEX_PID_FILE="$pid_file" \
    MOCK_CODEX_WORKDIR="$worktree" MOCK_CODEX_WRITE_FILE="$worktree/todo.txt" MOCK_CODEX_SLEEP=30 \
    MOCK_CODEX_IGNORE_TERM="$ignore_term" MOCK_CODEX_LATE_FILE="$late_file" CODEX_WORKER_TERM_GRACE_MS=200 \
    bash "$WRAPPER" --cwd "$WORK_REPO" --prompt "Long task" >"$report" 2>&1 &
  wrapper_pid=$!
  set +m
  for _ in {1..40}; do
    [[ -s "$pid_file" ]] && break
    sleep 0.05
  done
  if ! read -r child_pid parent_pid 2>/dev/null <"$pid_file"; then
    kill -KILL "$wrapper_pid" 2>/dev/null || true
    wait "$wrapper_pid" 2>/dev/null || true
    echo "FAIL: $label: mock Codex did not start" >&2
    cat "$report" >&2
    FAIL=$((FAIL + 1))
    return
  fi

  assert_eq "$parent_pid" "$wrapper_pid" "$label: Codex is the direct child of the wrapper"
  if command -v setsid >/dev/null 2>&1 || command -v perl >/dev/null 2>&1 || command -v python3 >/dev/null 2>&1; then
    local isolated=0
    kill -0 -- "-$child_pid" 2>/dev/null && isolated=1
    assert_eq "$isolated" "1" "$label: Codex PID matches its process group ID"
  fi

  kill -"$signal" "$wrapper_pid"
  sleep 1.8 &
  watchdog_pid=$!
  while kill -0 "$wrapper_pid" 2>/dev/null && kill -0 "$watchdog_pid" 2>/dev/null; do
    sleep 0.05
  done
  if kill -0 "$wrapper_pid" 2>/dev/null; then
    timed_out=1
    kill -KILL "$wrapper_pid" 2>/dev/null || true
  fi
  kill -TERM "$watchdog_pid" 2>/dev/null || true
  wait "$watchdog_pid" 2>/dev/null || true
  wait "$wrapper_pid" 2>/dev/null || rc=$?
  if kill -0 "$child_pid" 2>/dev/null; then
    child_alive=1
    kill -KILL "$child_pid" 2>/dev/null || true
  fi

  assert_eq "$timed_out" "0" "$label: wrapper exits within 1.8 seconds of cancellation"
  assert_eq "$child_alive" "0" "$label: Codex PID is gone when wrapper exits"
  assert_eq "$rc" "$expected_rc" "$label: wrapper propagates the interruption exit code"
  local output
  output="$(cat "$report")"
  assert_contains "$output" "status: interrupted (SIG$signal) (exit $expected_rc)" "$label: interrupted status"
  assert_contains "$output" "cwd: $worktree" "$label: reports the actual worktree path"
  assert_contains "$output" "session_id: 11111111-2222-3333-4444-555555555555" "$label: emits session_id for resume"
  assert_contains "$output" "log_file:" "$label: reports the log file path"
  assert_contains "$output" "--- WORKTREE CHANGES ---" "$label: reports worktree changes"
  assert_contains "$output" "?? todo.txt" "$label: lists the partial edit"
  if [[ -n "$late_file" ]]; then
    sleep 0.85
    assert_eq "$([[ -e "$late_file" ]] && echo present || echo absent)" "absent" "$label: descendant never writes late.txt"
    assert_not_contains "$output" "?? late.txt" "$label: snapshot has no late write"
  fi
}

assert_interruption term-descendant TERM 143 0
MOCK_CODEX_LATE_NEW_SESSION=1 assert_interruption term-setsid-descendant TERM 143 0
assert_interruption int-descendant INT 130 0
assert_interruption stubborn TERM 143 1

# 9b. A child that invokes the wrapper again is rejected by the inherited guard.
NESTED_LOG="$TMP_ROOT/nested.log"
NESTED_OUTPUT="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$TMP_ROOT/nested.args" MOCK_CODEX_NESTED_WRAPPER="$WRAPPER" \
  CODEX_WORKER_ACTIVE=0 bash "$WRAPPER" --cwd "$WORK_REPO" --log "$NESTED_LOG" --prompt "Outer task"
)"
assert_contains "$NESTED_OUTPUT" "status: ok (exit 0)" "outer worker succeeds"
assert_contains "$(cat "$NESTED_LOG")" "nested exit: 2" "nested worker exits 2"
assert_contains "$(cat "$NESTED_LOG")" "nested run_codex.sh invocation is not allowed" "nested worker error is clear"

# 10. argument validation: invalid --effort, --sandbox, --worktree in review, duplicate --review-flag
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

# 10b. --scene and ~/.codex-worker/config.toml resolution, priority, comments, CRLF, and validation
CFG_FILE="$TMP_ROOT/config.toml"
printf '# Global and per-scene config\r\n[default]\r\nmodel = "cfg-default-model" # inline comment\r\neffort = ""\r\n\r\n[plan]\r\nmodel = "gpt-plan"\r\neffort = "max" # override built-in xhigh\r\n\r\n[backend]\r\nmodel = \x27gpt-backend\x27\r\neffort = ""\r\n\r\n[review.l1]\r\nmodel = "gpt-l1"\r\neffort = medium # unquoted with comment\r\n\r\n[review.l2]\r\nmodel = "gpt-l2"\r\n\r\n[review.l3]\r\nmodel = "gpt-l3"\r\n\r\n[imagegen]\r\nmodel = ""\r\n' >"$CFG_FILE"

# Scene config model + effort override built-in scene default
ARGS_CFG_PLAN="$TMP_ROOT/args_cfg_plan.txt"
OUT_CFG_PLAN="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_CFG_PLAN" CODEX_WORKER_CONFIG="$CFG_FILE" \
  bash "$WRAPPER" --scene plan --cwd "$WORK_REPO" --prompt "Design schema"
)"
assert_contains "$OUT_CFG_PLAN" "scene: plan" "report prints active scene"
assert_adjacent_args "$ARGS_CFG_PLAN" "-m" "gpt-plan" "config.toml [plan] model applies"
assert_adjacent_args "$ARGS_CFG_PLAN" "-c" 'model_reasoning_effort="max"' "config.toml [plan] effort overrides built-in xhigh"

# Scene with empty effort falls back to built-in scene default when [default] effort is empty
ARGS_CFG_BE="$TMP_ROOT/args_cfg_be.txt"
OUT_CFG_BE="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_CFG_BE" CODEX_WORKER_CONFIG="$CFG_FILE" \
  bash "$WRAPPER" --scene backend --cwd "$WORK_REPO" --prompt "Build API"
)"
assert_adjacent_args "$ARGS_CFG_BE" "-m" "gpt-backend" "single-quoted [backend] model applies"
assert_adjacent_args "$ARGS_CFG_BE" "-c" 'model_reasoning_effort="high"' "backend falls back to built-in high effort"

# review.l1 / review.l2 / review.l3 all resolve independently and override review_model in review mode
ARGS_CFG_L1="$TMP_ROOT/args_cfg_l1.txt"
OUT_CFG_L1="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_CFG_L1" CODEX_WORKER_CONFIG="$CFG_FILE" \
  bash "$WRAPPER" --mode review --scene review.l1 --cwd "$WORK_REPO" --review-flag --uncommitted </dev/null
)"
assert_adjacent_args "$ARGS_CFG_L1" "-m" "gpt-l1" "config.toml [review.l1] model applies"
assert_adjacent_args "$ARGS_CFG_L1" "-c" 'review_model="gpt-l1"' "config.toml [review.l1] also overrides review_model"
assert_adjacent_args "$ARGS_CFG_L1" "-c" 'model_reasoning_effort="medium"' "unquoted [review.l1] effort with comment applies"

ARGS_CFG_L2="$TMP_ROOT/args_cfg_l2.txt"
OUT_CFG_L2="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_CFG_L2" CODEX_WORKER_CONFIG="$CFG_FILE" \
  bash "$WRAPPER" --mode review --scene review.l2 --cwd "$WORK_REPO" --review-flag --uncommitted </dev/null
)"
assert_adjacent_args "$ARGS_CFG_L2" "-m" "gpt-l2" "config.toml [review.l2] model applies"
assert_adjacent_args "$ARGS_CFG_L2" "-c" 'model_reasoning_effort="xhigh"' "review.l2 falls back to built-in xhigh"

ARGS_CFG_L3="$TMP_ROOT/args_cfg_l3.txt"
OUT_CFG_L3="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_CFG_L3" CODEX_WORKER_CONFIG="$CFG_FILE" \
  bash "$WRAPPER" --scene review.l3 --sandbox read-only --cwd "$WORK_REPO" --prompt "Final gate"
)"
assert_adjacent_args "$ARGS_CFG_L3" "-m" "gpt-l3" "config.toml [review.l3] model applies"
assert_adjacent_args "$ARGS_CFG_L3" "-c" 'model_reasoning_effort="max"' "review.l3 falls back to built-in max"

# Empty scene model falls back to [default] model; env overrides [default]; CLI overrides everything
ARGS_CFG_IMG="$TMP_ROOT/args_cfg_img.txt"
OUT_CFG_IMG="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_CFG_IMG" CODEX_WORKER_CONFIG="$CFG_FILE" \
  bash "$WRAPPER" --scene imagegen --cwd "$WORK_REPO" --prompt "Draw hero"
)"
assert_adjacent_args "$ARGS_CFG_IMG" "-m" "cfg-default-model" "empty [imagegen] model falls back to [default]"
assert_adjacent_args "$ARGS_CFG_IMG" "-c" 'model_reasoning_effort="medium"' "imagegen falls back to built-in medium"

ARGS_CFG_ENV="$TMP_ROOT/args_cfg_env.txt"
OUT_CFG_ENV="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_CFG_ENV" CODEX_WORKER_CONFIG="$CFG_FILE" \
  CODEX_WORKER_MODEL="env-model" CODEX_WORKER_EFFORT="low" \
  bash "$WRAPPER" --scene imagegen --cwd "$WORK_REPO" --prompt "Env beats default"
)"
assert_adjacent_args "$ARGS_CFG_ENV" "-m" "env-model" "env CODEX_WORKER_MODEL beats [default] model"
assert_adjacent_args "$ARGS_CFG_ENV" "-c" 'model_reasoning_effort="low"' "env CODEX_WORKER_EFFORT beats built-in scene default"

ARGS_CFG_CLI="$TMP_ROOT/args_cfg_cli.txt"
OUT_CFG_CLI="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_CFG_CLI" CODEX_WORKER_CONFIG="$CFG_FILE" \
  bash "$WRAPPER" --scene plan --model cli-model --effort high --cwd "$WORK_REPO" --prompt "CLI wins"
)"
assert_adjacent_args "$ARGS_CFG_CLI" "-m" "cli-model" "CLI --model overrides config.toml [plan]"
assert_adjacent_args "$ARGS_CFG_CLI" "-c" 'model_reasoning_effort="high"' "CLI --effort overrides config.toml [plan]"

# Invalid --scene and invalid effort inside config.toml are rejected with exit 2
BAD_CFG="$TMP_ROOT/bad-config.toml"
printf '[plan]\neffort = "turbo"\n' >"$BAD_CFG"
set +e
ERR_SCENE="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --scene unknown --cwd "$WORK_REPO" --prompt "hi" 2>&1)"
RC_SCENE=$?
ERR_BAD_CFG="$(PATH="$FAKE_BIN:$PATH" CODEX_WORKER_CONFIG="$BAD_CFG" bash "$WRAPPER" --scene plan --cwd "$WORK_REPO" --prompt "hi" 2>&1)"
RC_BAD_CFG=$?
set -e
assert_eq "$RC_SCENE" "2" "rejects unsupported --scene with exit 2"
assert_contains "$ERR_SCENE" "unsupported --scene" "prints scene error message"
assert_eq "$RC_BAD_CFG" "2" "rejects invalid effort from config.toml with exit 2"
assert_contains "$ERR_BAD_CFG" "unsupported --effort" "prints effort validation error for config.toml"

# 10b. --label is sanitized to a single line, printed in wrapper report, and not forwarded to codex
ARGS_LABEL="$TMP_ROOT/args_label.txt"
OUT_LABEL="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_LABEL" \
  bash "$WRAPPER" --scene backend --label $'  Backend:\n  billing\tservice  ' --cwd "$WORK_REPO" --prompt "Label test"
)"
assert_contains "$OUT_LABEL" "label: Backend: billing service" "wrapper prints sanitized single-line label"
assert_not_contains "$(cat "$ARGS_LABEL")" "--label" "wrapper does not forward --label to codex CLI"
set +e
ERR_EMPTY_LABEL="$(PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" --label "" --cwd "$WORK_REPO" --prompt "hi" 2>&1)"
RC_EMPTY_LABEL=$?
set -e
assert_eq "$RC_EMPTY_LABEL" "2" "rejects empty --label with exit 2"
assert_contains "$ERR_EMPTY_LABEL" "missing value for --label" "prints missing value error for --label"

# 10c. Host fallback records caller=other and Claude Code session title is read fail-open from CLAUDE_CONFIG_DIR
HOST_AUDIT_DIR="$TMP_ROOT/audit-host-meta"
ARGS_OTHER="$TMP_ROOT/args_other.txt"
OUT_OTHER="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_OTHER" \
  CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$HOST_AUDIT_DIR" \
  bash "$WRAPPER" --scene plan --cwd "$WORK_REPO" --prompt "No host env run"
)"
RUN_OTHER="$(grep -m1 '^run_id:' <<<"$OUT_OTHER" | sed 's/^run_id:[[:space:]]*//')"
LINE_OTHER="$(grep -F "\"run_id\":\"$RUN_OTHER\"" "$HOST_AUDIT_DIR/audit.jsonl")"
assert_contains "$LINE_OTHER" '"caller":"other"' "run with no host env records caller=other"
assert_contains "$LINE_OTHER" '"claude_session_title":""' "non-Claude run records empty claude_session_title"

CC_CFG_DIR="$TMP_ROOT/fake-claude"
CC_UUID_1="11111111-aaaa-bbbb-cccc-111111111111"
mkdir -p -- "$CC_CFG_DIR/projects/proj-one"
printf '{"type":"ai-title","aiTitle":"Wrapper AI Title","sessionId":"%s"}\n' "$CC_UUID_1" \
  >"$CC_CFG_DIR/projects/proj-one/${CC_UUID_1}.jsonl"
ARGS_CC_TITLE="$TMP_ROOT/args_cc_title.txt"
OUT_CC_TITLE="$(
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_ARGS_FILE="$ARGS_CC_TITLE" \
  CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$HOST_AUDIT_DIR" \
  CLAUDECODE="1" CLAUDE_CODE_SESSION_ID="$CC_UUID_1" CLAUDE_CONFIG_DIR="$CC_CFG_DIR" \
  bash "$WRAPPER" --scene review.l1 --cwd "$WORK_REPO" --prompt "Claude title run"
)"
RUN_CC_TITLE="$(grep -m1 '^run_id:' <<<"$OUT_CC_TITLE" | sed 's/^run_id:[[:space:]]*//')"
LINE_CC_TITLE="$(grep -F "\"run_id\":\"$RUN_CC_TITLE\"" "$HOST_AUDIT_DIR/audit.jsonl")"
assert_contains "$LINE_CC_TITLE" '"claude_session_title":"Wrapper AI Title"' "run_codex.sh records claude_session_title from CLAUDE_CONFIG_DIR"

# 11. Agent Skills spec guard: SKILL.md frontmatter description must be <= 1024 characters
DESC_LEN="$(awk '
  /^---$/ { fm++; next }
  fm == 1 && /^description:/ { in_desc = 1; next }
  fm == 1 && in_desc && /^[[:space:]]/ {
    sub(/^[[:space:]]+/, "")
    if (desc != "") desc = desc " "
    desc = desc $0
    next
  }
  fm == 1 && in_desc { in_desc = 0 }
  END { print length(desc) }
' "$SKILL_FILE")"
if [[ "$DESC_LEN" -gt 0 && "$DESC_LEN" -le 1024 ]]; then
  PASS=$((PASS + 1))
else
  echo "FAIL: SKILL.md description length ($DESC_LEN) must be between 1 and 1024 chars" >&2
  FAIL=$((FAIL + 1))
fi

echo "Passed: $PASS, Failed: $FAIL"
if [[ $FAIL -ne 0 ]]; then
  exit 1
fi
