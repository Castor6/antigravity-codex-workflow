#!/usr/bin/env bash
set -euo pipefail

# Offline end-to-end tests for codex-worker audit recording (run_codex.sh)
# and audit inspection / aggregation / pruning (audit_codex.sh).
# Compatible with macOS system /bin/bash 3.2 and Linux GNU Bash 5+.

ROOT_DIR="$(CDPATH= cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
WRAPPER="$ROOT_DIR/skills/codex-worker/scripts/run_codex.sh"
AUDITOR="$ROOT_DIR/skills/codex-worker/scripts/audit_codex.sh"

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
[[ -z "$TMP_BASE" ]] && TMP_BASE="/"
TMP_ROOT="$(mktemp -d "${TMP_BASE}/acw-audit-test.XXXXXX")"
TMP_ROOT="$(CDPATH= cd -P -- "$TMP_ROOT" && pwd -P)"
trap 'rm -rf -- "$TMP_ROOT"' EXIT

RUN_TMP="$TMP_ROOT/run-tmp"
FAKE_BIN="$TMP_ROOT/bin"
REPO_A="$TMP_ROOT/repo-alpha"
REPO_B="$TMP_ROOT/repo-beta"
AUDIT_DIR="$TMP_ROOT/audit-home"
mkdir -p -- "$RUN_TMP" "$FAKE_BIN" "$REPO_A/subdir" "$REPO_B"

# Isolate caller detection from the host agent running this test (e.g. Claude Code or Antigravity).
unset CLAUDECODE CLAUDE_CODE_SESSION_ID CLAUDE_CODE_ENTRYPOINT CLAUDE_CONFIG_DIR ANTIGRAVITY_AGENT ANTIGRAVITY_CONVERSATION_ID ANTIGRAVITY_TRAJECTORY_ID ANTIGRAVITY_PROJECT_ID ANTIGRAVITY_LS_ADDRESS ANTIGRAVITY_CSRF_TOKEN 2>/dev/null || true

# Isolate git commands from any caller GIT_DIR/GIT_WORK_TREE/signing/hook environment.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT 2>/dev/null || true
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$TMP_ROOT/empty-gitconfig"
: >"$GIT_CONFIG_GLOBAL"
EMPTY_HOOKS="$TMP_ROOT/empty-hooks"
mkdir -p -- "$EMPTY_HOOKS"

# Initialize real git repos so repo_root / git_branch / git_head are populated.
git -C "$REPO_A" init -q
git -C "$REPO_A" config user.email "test@example.com"
git -C "$REPO_A" config user.name "Test"
printf 'hello\n' >"$REPO_A/README.md"
git -C "$REPO_A" add README.md
git -C "$REPO_A" -c commit.gpgsign=false -c "core.hooksPath=$EMPTY_HOOKS" commit -q -m "init alpha"

git -C "$REPO_B" init -q
git -C "$REPO_B" config user.email "test@example.com"
git -C "$REPO_B" config user.name "Test"
printf 'beta\n' >"$REPO_B/README.md"
git -C "$REPO_B" add README.md
git -C "$REPO_B" -c commit.gpgsign=false -c "core.hooksPath=$EMPTY_HOOKS" commit -q -m "init beta"

cat >"$FAKE_BIN/codex" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

OUT_PATH=""
prev=""
READ_STDIN=0
for arg in "$@"; do
  if [[ "$prev" == "-o" ]]; then
    OUT_PATH="$arg"
  fi
  if [[ "$arg" == "-" ]]; then
    READ_STDIN=1
  fi
  prev="$arg"
done

if [[ "$READ_STDIN" -eq 1 ]]; then
  cat >/dev/null
fi

echo "[mcp-noise] connecting..."
echo "workdir: ${MOCK_CODEX_WORKDIR:-$(pwd -P)}"
echo "model: ${MOCK_CODEX_MODEL:-gpt-6.2-sol}"
echo "sandbox: ${MOCK_CODEX_SANDBOX:-read-only}"
echo "reasoning effort: ${MOCK_CODEX_EFFORT:-xhigh}"
echo "session id: ${MOCK_CODEX_SESSION:-11111111-2222-3333-4444-555555555555}"

if [[ -n "${MOCK_CODEX_PID_FILE:-}" ]]; then
  printf '%s\n' "$$" >"$MOCK_CODEX_PID_FILE"
fi
if [[ "${MOCK_CODEX_SLEEP:-0}" -gt 0 ]]; then
  exec sleep "$MOCK_CODEX_SLEEP"
fi
if [[ -n "${MOCK_CODEX_GATE_FILE:-}" ]]; then
  echo "LIVE_PROGRESS_MARKER_START"
  gate_tries=0
  while [[ ! -f "$MOCK_CODEX_GATE_FILE" && "$gate_tries" -lt 300 ]]; do
    sleep 0.05
    gate_tries=$((gate_tries + 1))
  done
fi

if [[ "${MOCK_CODEX_OMIT_TOKENS:-0}" != "1" ]]; then
  echo "tokens used"
  echo "${MOCK_CODEX_TOKENS:-20,000}"
fi

if [[ "${MOCK_CODEX_FAIL:-0}" == "1" ]]; then
  echo "fatal: simulated audit error" >&2
  exit 17
fi

if [[ -n "$OUT_PATH" ]]; then
  printf '%s\n' "${MOCK_CODEX_OUTPUT:-DEFAULT AUDIT OUTPUT}" >"$OUT_PATH"
fi
EOF
chmod +x "$FAKE_BIN/codex"

PASS=0
FAIL=0

assert_contains() {
  local haystack="$1" needle="$2" label="$3"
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
  local haystack="$1" needle="$2" label="$3"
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
  local actual="$1" expected="$2" label="$3"
  if [[ "$actual" == "$expected" ]]; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: $label (expected '$expected', got '$actual')" >&2
    FAIL=$((FAIL + 1))
  fi
}

assert_path_exists() {
  local p="$1" label="$2"
  if [[ -e "$p" ]]; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: $label (expected path to exist: $p)" >&2
    FAIL=$((FAIL + 1))
  fi
}

assert_path_missing() {
  local p="$1" label="$2"
  if [[ ! -e "$p" ]]; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: $label (expected path not to exist: $p)" >&2
    FAIL=$((FAIL + 1))
  fi
}

get_octal_mode() {
  local p="$1"
  if stat -f '%Lp' "$p" >/dev/null 2>&1; then
    stat -f '%Lp' "$p"
  else
    stat -c '%a' "$p"
  fi
}

echo "Running offline tests for audit recording & audit_codex.sh..."

# Isolate all test runs from real host config and Antigravity env unless set per test.
export CODEX_WORKER_CONFIG=""
export CODEX_WORKER_AUDIT="full"
export CODEX_WORKER_AUDIT_RAW_LOG="on-error"
export CODEX_WORKER_AUDIT_RETENTION_DAYS="0"
export CODEX_WORKER_AUDIT_DIR="$AUDIT_DIR"
export TMPDIR="$RUN_TMP"

# 1. Antigravity-triggered exec run with UTF-8 Chinese prompt, special JSON chars, and default raw_log=on-error
CONV_1="aaaaaaaa-1111-2222-3333-444444444444"
SESS_1="11111111-2222-3333-4444-555555555555"
CHINESE_PROMPT=$'设计离线同步方案："引号"\\反斜杠\n第二行\t含制表符，确认 DEEP_PROMPT_TOKEN_ALPHA 在正文里。'
OUT_1="$(
  PATH="$FAKE_BIN:$PATH" \
  ANTIGRAVITY_AGENT=1 \
  ANTIGRAVITY_CONVERSATION_ID="$CONV_1" \
  ANTIGRAVITY_TRAJECTORY_ID="traj-100" \
  ANTIGRAVITY_PROJECT_ID="proj-alpha" \
  MOCK_CODEX_MODEL="gpt-6.2-sol" \
  MOCK_CODEX_EFFORT="xhigh" \
  MOCK_CODEX_SESSION="$SESS_1" \
  MOCK_CODEX_TOKENS="20,000" \
  MOCK_CODEX_OUTPUT="PLAN REPORT: DEEP_OUTPUT_MARKER_OMEGA" \
  bash "$WRAPPER" \
    --mode exec \
    --scene plan \
    --sandbox read-only \
    --cwd "$REPO_A" \
    --prompt "$CHINESE_PROMPT"
)"
RUN_ID_1="$(grep -m1 '^run_id:' <<<"$OUT_1" | sed 's/^run_id:[[:space:]]*//')"
OUT_FILE_1="$(grep -m1 '^out_file:' <<<"$OUT_1" | sed 's/^out_file:[[:space:]]*//')"
assert_contains "$OUT_1" "status: ok (exit 0)" "run 1 succeeds"
assert_contains "$OUT_1" "model: gpt-6.2-sol" "run 1 emits effective model"
assert_contains "$OUT_1" "effort: xhigh" "run 1 emits effective effort"
assert_contains "$OUT_1" "duration_ms:" "run 1 emits duration_ms"
assert_not_contains "$OUT_1" "log_file:" "ok run with raw_log=on-error omits deleted temp log_file"
assert_contains "$OUT_FILE_1" "$AUDIT_DIR/runs/" "default out_file relocated to audit snapshot"
assert_path_exists "$AUDIT_DIR/audit.jsonl" "audit.jsonl created"
assert_path_exists "$OUT_FILE_1" "output.md snapshot created"
RUN_DIR_1="$(dirname -- "$OUT_FILE_1")"
assert_path_exists "$RUN_DIR_1/prompt.txt" "prompt.txt snapshot created"
assert_path_missing "$RUN_DIR_1/raw.log" "raw.log skipped on ok run under raw_log=on-error"
assert_eq "$(cat "$RUN_DIR_1/prompt.txt")" "$CHINESE_PROMPT" "prompt.txt preserves UTF-8 and special chars verbatim"
assert_eq "$(git -C "$REPO_A" status --short)" "" "target git repo remains completely clean"
# Zero stray temp files left in RUN_TMP when mode=full
STRAY_TMP="$(find "$RUN_TMP" -maxdepth 1 -name 'codex-*' | wc -l | tr -d ' ')"
assert_eq "$STRAY_TMP" "0" "zero stray codex-* temp files left in TMPDIR on mode=full"

# Unix permission checks (0700 dirs, 0600 files)
assert_eq "$(get_octal_mode "$AUDIT_DIR")" "700" "audit dir has 0700 permissions"
assert_eq "$(get_octal_mode "$RUN_DIR_1")" "700" "run dir has 0700 permissions"
assert_eq "$(get_octal_mode "$AUDIT_DIR/audit.jsonl")" "600" "audit.jsonl has 0600 permissions"
assert_eq "$(get_octal_mode "$RUN_DIR_1/prompt.txt")" "600" "prompt.txt has 0600 permissions"

# 2. Resume run on SAME session_id with cumulative tokens 20,000 -> 35,000 (tests dedup!)
OUT_2="$(
  PATH="$FAKE_BIN:$PATH" \
  ANTIGRAVITY_AGENT=1 \
  ANTIGRAVITY_CONVERSATION_ID="$CONV_1" \
  ANTIGRAVITY_TRAJECTORY_ID="traj-101" \
  ANTIGRAVITY_PROJECT_ID="proj-alpha" \
  MOCK_CODEX_MODEL="gpt-6.2-sol" \
  MOCK_CODEX_EFFORT="medium" \
  MOCK_CODEX_SESSION="$SESS_1" \
  MOCK_CODEX_TOKENS="35,000" \
  MOCK_CODEX_OUTPUT="TRIMMED BACKEND OUTPUT" \
  bash "$WRAPPER" \
    --mode resume \
    --scene backend \
    --session "$SESS_1" \
    --cwd "$REPO_A" \
    --effort medium \
    --prompt "Trim redundant null-checks"
)"
RUN_ID_2="$(grep -m1 '^run_id:' <<<"$OUT_2" | sed 's/^run_id:[[:space:]]*//')"
assert_contains "$OUT_2" "status: ok (exit 0)" "resumed run 2 succeeds"

# 3. Other caller run in REPO_B with Frontier L3 scene
SESS_2="22222222-2222-3333-4444-555555555555"
OUT_3="$(
  PATH="$FAKE_BIN:$PATH" \
  ANTIGRAVITY_AGENT="" \
  ANTIGRAVITY_CONVERSATION_ID="" \
  ANTIGRAVITY_TRAJECTORY_ID="" \
  ANTIGRAVITY_PROJECT_ID="" \
  MOCK_CODEX_MODEL="gpt-6.2-astra" \
  MOCK_CODEX_EFFORT="max" \
  MOCK_CODEX_SESSION="$SESS_2" \
  MOCK_CODEX_TOKENS="10,000" \
  MOCK_CODEX_OUTPUT="L3 RELEASE GATE PASSED" \
  bash "$WRAPPER" \
    --mode exec \
    --scene review.l3 \
    --sandbox read-only \
    --cwd "$REPO_B" \
    --prompt "Final release gate audit"
)"
RUN_ID_3="$(grep -m1 '^run_id:' <<<"$OUT_3" | sed 's/^run_id:[[:space:]]*//')"
assert_contains "$OUT_3" "status: ok (exit 0)" "other caller L3 run 3 succeeds"

# 4. Failed run keeps raw.log under raw_log=on-error
SESS_3="33333333-2222-3333-4444-555555555555"
set +e
OUT_4="$(
  PATH="$FAKE_BIN:$PATH" \
  ANTIGRAVITY_AGENT=1 \
  ANTIGRAVITY_CONVERSATION_ID="bbbbbbbb-1111-2222-3333-444444444444" \
  MOCK_CODEX_MODEL="gpt-6.2-sol" \
  MOCK_CODEX_EFFORT="xhigh" \
  MOCK_CODEX_SESSION="$SESS_3" \
  MOCK_CODEX_TOKENS="4,000" \
  MOCK_CODEX_FAIL=1 \
  bash "$WRAPPER" \
    --mode exec \
    --scene review.l2 \
    --sandbox read-only \
    --cwd "$REPO_A" \
    --prompt "Audit failing run" 2>&1
)"
RC_4=$?
set -e
RUN_ID_4="$(grep -m1 '^run_id:' <<<"$OUT_4" | sed 's/^run_id:[[:space:]]*//')"
LOG_FILE_4="$(grep -m1 '^log_file:' <<<"$OUT_4" | sed 's/^log_file:[[:space:]]*//')"
assert_eq "$RC_4" "17" "failed run propagates exit 17"
assert_contains "$LOG_FILE_4" "$AUDIT_DIR/runs/" "failed run saves raw.log into audit snapshot"
assert_path_exists "$LOG_FILE_4" "failed raw.log exists on disk"
assert_contains "$(cat "$LOG_FILE_4")" "simulated audit error" "failed raw.log contains stderr error"

# 5. Interrupted run records status=interrupted and preserves raw.log
INT_PID_FILE="$TMP_ROOT/int.pid"
INT_REPORT="$TMP_ROOT/int.stdout"
set -m
PATH="$FAKE_BIN:$PATH" \
  ANTIGRAVITY_AGENT=1 \
  ANTIGRAVITY_CONVERSATION_ID="cccccccc-1111-2222-3333-444444444444" \
  MOCK_CODEX_PID_FILE="$INT_PID_FILE" \
  MOCK_CODEX_SLEEP=20 \
  MOCK_CODEX_OMIT_TOKENS=1 \
  MOCK_CODEX_SESSION="44444444-2222-3333-4444-555555555555" \
  CODEX_WORKER_TERM_GRACE_MS=150 \
  bash "$WRAPPER" --scene backend --cwd "$REPO_A" --prompt "Interrupted task" >"$INT_REPORT" 2>&1 &
WRAP_PID=$!
set +m
for _ in {1..40}; do
  [[ -s "$INT_PID_FILE" ]] && break
  sleep 0.05
done
kill -TERM "$WRAP_PID"
INT_RC=0
wait "$WRAP_PID" || INT_RC=$?
INT_OUT="$(cat "$INT_REPORT")"
RUN_ID_5="$(grep -m1 '^run_id:' <<<"$INT_OUT" | sed 's/^run_id:[[:space:]]*//')"
LOG_FILE_5="$(grep -m1 '^log_file:' <<<"$INT_OUT" | sed 's/^log_file:[[:space:]]*//')"
assert_eq "$INT_RC" "143" "interrupted run exits 143"
assert_path_exists "$LOG_FILE_5" "interrupted run preserves raw.log"

# Verify every line in audit.jsonl is valid JSON when python3 is available
if command -v python3 >/dev/null 2>&1; then
  JSON_OK="$(python3 -c 'import json, sys; recs=[json.loads(l) for l in open(sys.argv[1]) if l.strip()]; print(len(recs))' "$AUDIT_DIR/audit.jsonl")"
  assert_eq "$JSON_OK" "5" "all 5 audit.jsonl lines parse cleanly as strict JSON"
fi

# 6. audit_codex.sh --recent, filters, --grep, --json
REC_OUT="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --recent 10)"
assert_contains "$REC_OUT" "$RUN_ID_1" "--recent lists run 1"
assert_contains "$REC_OUT" "$RUN_ID_5" "--recent lists run 5"
assert_contains "$REC_OUT" "repo-alpha" "--recent shows repo basename"
assert_contains "$REC_OUT" "aaaaaaaa" "--recent shows short Antigravity conv ID"
assert_contains "$REC_OUT" "Showing 5 of 5 matching run(s)" "--recent shows accurate summary counts"

# --recent 2 --json returns newest 2 runs
JSONL_2="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --recent 2 --json)"
assert_eq "$(printf '%s\n' "$JSONL_2" | wc -l | tr -d ' ')" "2" "--recent 2 --json returns 2 lines"
assert_contains "$JSONL_2" "$RUN_ID_5" "--recent 2 --json includes newest run"
assert_contains "$JSONL_2" "$RUN_ID_4" "--recent 2 --json includes second newest run"

# Filter by --repo from a subdirectory of REPO_A
REPO_SUB_OUT="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --repo "$REPO_A/subdir" --recent 20)"
assert_contains "$REPO_SUB_OUT" "$RUN_ID_1" "--repo from subdir matches repo-alpha runs"
assert_not_contains "$REPO_SUB_OUT" "$RUN_ID_3" "--repo excludes repo-beta runs"

# Filter by --conversation, --session, --caller, --status, --scene
CONV_OUT="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --conversation "$CONV_1" --recent 20)"
assert_contains "$CONV_OUT" "Showing 2 of 2 matching run(s)" "--conversation matches both runs in conv 1"

SESS_OUT="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --session "$SESS_1" --recent 20)"
assert_contains "$SESS_OUT" "Showing 2 of 2 matching run(s)" "--session matches exec + resume runs"

OTHER_OUT="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --caller other --recent 20)"
assert_contains "$OTHER_OUT" "$RUN_ID_3" "--caller other finds other run"
assert_contains "$OTHER_OUT" "Showing 1 of 1 matching run(s)" "--caller other excludes antigravity runs"

set +e
ERR_CALLER_MANUAL="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --caller manual --recent 5 2>&1)"
RC_CALLER_MANUAL=$?
set -e
assert_eq "$RC_CALLER_MANUAL" "2" "--caller manual is rejected with exit 2"
assert_contains "$ERR_CALLER_MANUAL" "expected antigravity|claude-code|other" "--caller manual error lists other"

INT_FILTER_OUT="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --status interrupted --recent 20)"
assert_contains "$INT_FILTER_OUT" "$RUN_ID_5" "--status interrupted matches interrupted run"

# --grep matches deep prompt.txt and output.md contents (beyond prompt_preview)
GREP_PROMPT="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --grep "deep_prompt_token_alpha" --recent 20)"
assert_contains "$GREP_PROMPT" "$RUN_ID_1" "--grep case-insensitively matches prompt.txt"
GREP_OUT="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --grep "DEEP_OUTPUT_MARKER_OMEGA" --recent 20)"
assert_contains "$GREP_OUT" "$RUN_ID_1" "--grep matches output.md"

# 7. --stats and --stats --json verify session-deduplicated tokens:
# Run 1 (S1): 20,000; Run 2 (S1 resume): 35,000 -> delta 15,000; Run 3 (S2): 10,000; Run 4 (S3): 4,000; Run 5 (S4): null
# Raw sum = 69,000; Deduped total = 49,000!
STATS_OUT="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --stats)"
assert_contains "$STATS_OUT" "Matching runs   : 5 (ok: 3, failed: 1, interrupted: 1; success rate: 60.0%)" "--stats counts statuses accurately"
assert_contains "$STATS_OUT" "Unique sessions : 4 (resumed runs: 1)" "--stats counts unique sessions and resumes"
assert_contains "$STATS_OUT" "Frontier L3 runs: 1" "--stats highlights Frontier L3 count"
assert_contains "$STATS_OUT" "Callers         : antigravity=4, claude-code=0, other=1" "--stats counts callers accurately"
assert_contains "$STATS_OUT" "Conversations   : 3 unique host conversation(s)" "--stats counts unique Antigravity conversations"
assert_contains "$STATS_OUT" "Tokens (deduped): 49,000 (raw sum: 69,000)" "--stats deduplicates resumed session tokens"

STATS_JSON="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --stats --json)"
assert_contains "$STATS_JSON" '"deduped_tokens":49000' "--stats --json reports deduped_tokens"
assert_contains "$STATS_JSON" '"raw_tokens":69000' "--stats --json reports raw_tokens"
assert_contains "$STATS_JSON" '"l3_runs":1' "--stats --json reports l3_runs"
if command -v python3 >/dev/null 2>&1; then
  STATS_PARSE_OK="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["matching_runs"], d["deduped_tokens"], d["by_scene"]["backend"]["deduped_tokens"])' "$STATS_JSON")"
  assert_eq "$STATS_PARSE_OK" "5 49000 15000" "--stats --json is valid JSON and attributes resume delta (15000) to backend scene"
fi

# 8. --show exact match, unique prefix match, failed log tail, missing run_id, ambiguous prefix
SHOW_1="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --show "$RUN_ID_1")"
assert_contains "$SHOW_1" "antigravity    : conversation://$CONV_1" "--show prints clickable conversation:// URI"
assert_contains "$SHOW_1" "DEEP_PROMPT_TOKEN_ALPHA" "--show prints full prompt.txt"
assert_contains "$SHOW_1" "DEEP_OUTPUT_MARKER_OMEGA" "--show prints full output.md"

SHOW_4="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --show "$RUN_ID_4")"
assert_contains "$SHOW_4" "--- RAW LOG TAIL" "--show prints raw log tail for failed run"
assert_contains "$SHOW_4" "simulated audit error" "--show raw log tail includes error message"

# Unique prefix (20 chars includes 4 hex chars of random suffix)
PREFIX_1="${RUN_ID_1:0:20}"
SHOW_PREF="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --show "$PREFIX_1")"
assert_contains "$SHOW_PREF" "run_id         : $RUN_ID_1" "--show supports unique prefix match"

set +e
ERR_AMBIG="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --show "${RUN_ID_1:0:4}" 2>&1)"
RC_AMBIG=$?
ERR_MISS="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --show "nonexistent-run" 2>&1)"
RC_MISS=$?
set -e
assert_eq "$RC_AMBIG" "2" "--show exits 2 on ambiguous prefix"
assert_contains "$ERR_AMBIG" "ambiguous run_id prefix" "--show prints actionable ambiguity error"
assert_eq "$RC_MISS" "1" "--show exits 1 on missing run_id"

# 8b. Claude Code caller detection, filters, stats, and --show (separate ledger keeps earlier counts intact)
CC_AUDIT="$TMP_ROOT/audit-cc"
CC_SESS_1="dddddddd-1111-2222-3333-444444444444"
CC_SESS_2="eeeeeeee-1111-2222-3333-444444444444"
CC_OUT_1="$(
  PATH="$FAKE_BIN:$PATH" \
  CODEX_WORKER_AUDIT_DIR="$CC_AUDIT" \
  CLAUDECODE=1 \
  CLAUDE_CODE_SESSION_ID="$CC_SESS_1" \
  CLAUDE_CODE_ENTRYPOINT="cli" \
  MOCK_CODEX_SESSION="77777777-2222-3333-4444-555555555555" \
  MOCK_CODEX_TOKENS="1,000" \
  bash "$WRAPPER" --mode exec --scene review.l1 --sandbox read-only --cwd "$REPO_A" --prompt "CC review pass"
)"
CC_RUN_1="$(grep -m1 '^run_id:' <<<"$CC_OUT_1" | sed 's/^run_id:[[:space:]]*//')"
assert_contains "$CC_OUT_1" "status: ok (exit 0)" "Claude Code run succeeds"
CC_LINE_1="$(grep -F "\"run_id\":\"$CC_RUN_1\"" "$CC_AUDIT/audit.jsonl")"
assert_contains "$CC_LINE_1" '"caller":"claude-code"' "CLAUDECODE=1 records caller=claude-code"
assert_contains "$CC_LINE_1" "\"claude_session_id\":\"$CC_SESS_1\"" "Claude Code session id is recorded"
assert_contains "$CC_LINE_1" '"claude_entrypoint":"cli"' "Claude Code entrypoint is recorded"

# Nested hosts: Claude Code launched under Antigravity is the innermost caller and wins.
CC_OUT_2="$(
  PATH="$FAKE_BIN:$PATH" \
  CODEX_WORKER_AUDIT_DIR="$CC_AUDIT" \
  CLAUDE_CODE_SESSION_ID="$CC_SESS_2" \
  ANTIGRAVITY_AGENT=1 \
  ANTIGRAVITY_CONVERSATION_ID="ffffffff-1111-2222-3333-444444444444" \
  MOCK_CODEX_SESSION="88888888-2222-3333-4444-555555555555" \
  MOCK_CODEX_TOKENS="2,000" \
  bash "$WRAPPER" --mode exec --scene review.l1 --sandbox read-only --cwd "$REPO_A" --prompt "Nested host pass"
)"
CC_RUN_2="$(grep -m1 '^run_id:' <<<"$CC_OUT_2" | sed 's/^run_id:[[:space:]]*//')"
CC_LINE_2="$(grep -F "\"run_id\":\"$CC_RUN_2\"" "$CC_AUDIT/audit.jsonl")"
assert_contains "$CC_LINE_2" '"caller":"claude-code"' "Claude Code wins over inherited Antigravity env"
assert_contains "$CC_LINE_2" '"antigravity_conversation_id":"ffffffff-1111-2222-3333-444444444444"' "inherited Antigravity id is still recorded"

CC_OUT_3="$(
  PATH="$FAKE_BIN:$PATH" \
  CODEX_WORKER_AUDIT_DIR="$CC_AUDIT" \
  MOCK_CODEX_SESSION="99999999-2222-3333-4444-555555555555" \
  bash "$WRAPPER" --mode exec --scene review.l1 --sandbox read-only --cwd "$REPO_A" --prompt "Other pass"
)"
CC_RUN_3="$(grep -m1 '^run_id:' <<<"$CC_OUT_3" | sed 's/^run_id:[[:space:]]*//')"
CC_LINE_3="$(grep -F "\"run_id\":\"$CC_RUN_3\"" "$CC_AUDIT/audit.jsonl")"
assert_contains "$CC_LINE_3" '"caller":"other"' "no host env records caller=other"
assert_contains "$CC_LINE_3" '"claude_session_id":""' "other run records empty claude_session_id"

CC_CALLER_OUT="$(bash "$AUDITOR" --dir "$CC_AUDIT" --caller claude-code --recent 20)"
assert_contains "$CC_CALLER_OUT" "Showing 2 of 2 matching run(s)" "--caller claude-code filters Claude Code runs"
assert_not_contains "$CC_CALLER_OUT" "$CC_RUN_3" "--caller claude-code excludes other runs"
assert_contains "$CC_CALLER_OUT" "eeeeeeee" "--recent CONV column prefers the Claude Code session when nested"

CC_CONV_OUT="$(bash "$AUDITOR" --dir "$CC_AUDIT" --conversation "$CC_SESS_1" --recent 20)"
assert_contains "$CC_CONV_OUT" "Showing 1 of 1 matching run(s)" "--conversation matches a Claude Code session id"
assert_contains "$CC_CONV_OUT" "$CC_RUN_1" "--conversation returns the matching Claude Code run"

CC_STATS_OUT="$(bash "$AUDITOR" --dir "$CC_AUDIT" --stats)"
assert_contains "$CC_STATS_OUT" "Callers         : antigravity=0, claude-code=2, other=1" "--stats counts Claude Code callers"
assert_contains "$CC_STATS_OUT" "Conversations   : 2 unique host conversation(s)" "--stats counts Claude Code sessions as host conversations"
CC_STATS_JSON="$(bash "$AUDITOR" --dir "$CC_AUDIT" --stats --json)"
assert_contains "$CC_STATS_JSON" '"antigravity_runs":0,"claude_code_runs":2,"other_runs":1' "--stats --json reports claude_code_runs and other_runs"

CC_SHOW_OUT="$(bash "$AUDITOR" --dir "$CC_AUDIT" --show "$CC_RUN_1")"
assert_contains "$CC_SHOW_OUT" "caller         : claude-code" "--show prints claude-code caller"
assert_contains "$CC_SHOW_OUT" "claude-code    : cd \"$REPO_A\" && claude --resume $CC_SESS_1" "--show prints the claude --resume command"
assert_contains "$CC_SHOW_OUT" "cc_entrypoint  : cli" "--show prints the Claude Code entrypoint"
assert_not_contains "$CC_SHOW_OUT" "conversation://" "--show omits conversation:// for Claude Code-only runs"

set +e
ERR_CALLER="$(bash "$AUDITOR" --dir "$CC_AUDIT" --caller bogus --recent 5 2>&1)"
RC_CALLER=$?
set -e
assert_eq "$RC_CALLER" "2" "--caller rejects unknown values"
assert_contains "$ERR_CALLER" "expected antigravity|claude-code|other" "--caller error lists antigravity|claude-code|other"

# 9. --prune --dry-run and real --prune (preserves audit.jsonl and recent snapshots)
OLD_RUN_DIR="$AUDIT_DIR/runs/2020-01/20200101T000000Z_old00001"
mkdir -p -- "$OLD_RUN_DIR"
printf 'old prompt\n' >"$OLD_RUN_DIR/prompt.txt"

set +e
ERR_PRUNE_NO_DAYS="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --prune 2>&1)"
RC_PRUNE_NO_DAYS=$?
set -e
assert_eq "$RC_PRUNE_NO_DAYS" "2" "--prune refuses without --days > 0"

DRY_OUT="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --prune --days 30 --dry-run)"
assert_contains "$DRY_OUT" "[dry-run] would remove:" "--prune --dry-run previews expired snapshot"
assert_path_exists "$OLD_RUN_DIR" "--prune --dry-run does not delete directory"

PRUNE_OUT="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --prune --days 30)"
assert_contains "$PRUNE_OUT" "Pruned 1 snapshot(s)" "--prune reports 1 pruned snapshot"
assert_path_missing "$OLD_RUN_DIR" "--prune deletes expired snapshot directory"
assert_path_missing "$AUDIT_DIR/runs/2020-01" "--prune cleans empty month directory"
assert_path_exists "$RUN_DIR_1/prompt.txt" "--prune preserves recent snapshots"
assert_path_exists "$AUDIT_DIR/audit.jsonl" "--prune preserves audit.jsonl"

# 10. Config [audit] overrides (index mode, off mode, raw_log=always, invalid values) & fail-open behavior
CFG_INDEX="$TMP_ROOT/cfg-index.toml"
AUDIT_DIR_2="$TMP_ROOT/audit-cfg"
printf '[audit]\nmode = "index"\ndir = "%s"\n' "$AUDIT_DIR_2" >"$CFG_INDEX"
OUT_IDX="$(
  PATH="$FAKE_BIN:$PATH" \
  CODEX_WORKER_CONFIG="$CFG_INDEX" \
  CODEX_WORKER_AUDIT="" \
  CODEX_WORKER_AUDIT_DIR="" \
  bash "$WRAPPER" --cwd "$REPO_A" --prompt "Index-only run"
)"
assert_contains "$OUT_IDX" "status: ok (exit 0)" "config [audit] mode=index succeeds"
assert_path_exists "$AUDIT_DIR_2/audit.jsonl" "mode=index writes audit.jsonl"
assert_path_missing "$AUDIT_DIR_2/runs" "mode=index does not create runs/ snapshots"

AUDIT_DIR_3="$TMP_ROOT/audit-always"
OUT_ALW="$(
  PATH="$FAKE_BIN:$PATH" \
  CODEX_WORKER_AUDIT="full" \
  CODEX_WORKER_AUDIT_RAW_LOG="always" \
  CODEX_WORKER_AUDIT_DIR="$AUDIT_DIR_3" \
  bash "$WRAPPER" --cwd "$REPO_A" --prompt "Keep raw log always"
)"
LOG_ALW="$(grep -m1 '^log_file:' <<<"$OUT_ALW" | sed 's/^log_file:[[:space:]]*//')"
assert_contains "$LOG_ALW" "$AUDIT_DIR_3/runs/" "raw_log=always saves raw.log even on ok run"
assert_path_exists "$LOG_ALW" "raw_log=always file exists"

# Fail-open: unwritable audit dir (file blocking directory creation) must NOT fail main run
BLOCKER_FILE="$TMP_ROOT/not-a-dir"
printf 'blocker\n' >"$BLOCKER_FILE"
OUT_FAILOPEN="$(
  PATH="$FAKE_BIN:$PATH" \
  CODEX_WORKER_AUDIT="full" \
  CODEX_WORKER_AUDIT_DIR="$BLOCKER_FILE/sub" \
  bash "$WRAPPER" --cwd "$REPO_A" --prompt "Must still succeed" 2>&1
)"
assert_contains "$OUT_FAILOPEN" "status: ok (exit 0)" "fail-open: audit write error does not fail main run"
assert_contains "$OUT_FAILOPEN" "DEFAULT AUDIT OUTPUT" "fail-open: clean report still returned"
assert_contains "$OUT_FAILOPEN" "warning: codex-worker failed to write audit record" "fail-open: emits clear stderr warning"

# Invalid audit config values rejected with exit 2
set +e
ERR_BAD_MODE="$(PATH="$FAKE_BIN:$PATH" CODEX_WORKER_AUDIT="bogus" bash "$WRAPPER" --cwd "$REPO_A" --prompt "hi" 2>&1)"
RC_BAD_MODE=$?
ERR_BAD_RAW="$(PATH="$FAKE_BIN:$PATH" CODEX_WORKER_AUDIT_RAW_LOG="sometimes" bash "$WRAPPER" --cwd "$REPO_A" --prompt "hi" 2>&1)"
RC_BAD_RAW=$?
ERR_BAD_RET="$(PATH="$FAKE_BIN:$PATH" CODEX_WORKER_AUDIT_RETENTION_DAYS="-5" bash "$WRAPPER" --cwd "$REPO_A" --prompt "hi" 2>&1)"
RC_BAD_RET=$?
set -e
assert_eq "$RC_BAD_MODE" "2" "rejects invalid CODEX_WORKER_AUDIT"
assert_eq "$RC_BAD_RAW" "2" "rejects invalid CODEX_WORKER_AUDIT_RAW_LOG"
assert_eq "$RC_BAD_RET" "2" "rejects invalid CODEX_WORKER_AUDIT_RETENTION_DAYS"

# Missing ledger is handled gracefully by audit_codex.sh
EMPTY_OUT="$(bash "$AUDITOR" --dir "$TMP_ROOT/does-not-exist" --recent 10)"
assert_contains "$EMPTY_OUT" "No audit records found" "missing audit.jsonl handled cleanly"

# 11. Regression guards from L2 review:
# 11a. ~/ expansion does not leave a literal ~ segment
TILDE_HOME="$TMP_ROOT/tilde-home"
mkdir -p -- "$TILDE_HOME"
TILDE_JSON="$(HOME="$TILDE_HOME" bash "$AUDITOR" --dir '~/custom-audit' --stats --json)"
assert_contains "$TILDE_JSON" "\"audit_dir\":\"$TILDE_HOME/custom-audit\"" "~/ expands cleanly without literal ~"

# 11b. Huge --days (900000) never marks today's snapshots as expired
HUGE_DRY="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --prune --days 900000 --dry-run)"
assert_contains "$HUGE_DRY" "0 snapshot(s) older than 900000 day(s)" "--prune --days 900000 never deletes today's runs"

# 11c. --prune refuses symlinked month dir and never deletes outside target
EXT_TARGET="$TMP_ROOT/external-victim"
mkdir -p -- "$EXT_TARGET/20200101T000000Z_victim01"
ln -s "$EXT_TARGET" "$AUDIT_DIR/runs/2020-02"
PRUNE_SYM="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --prune --days 30)"
assert_path_exists "$EXT_TARGET/20200101T000000Z_victim01" "--prune skips symlinked month directory and protects external files"
rm -f -- "$AUDIT_DIR/runs/2020-02"

# 11d. Long multi-byte UTF-8 Chinese prompt under LC_ALL=C stays valid UTF-8 in prompt_preview
LONG_ZH=""
for _ in $(seq 1 220); do LONG_ZH="${LONG_ZH}设"; done
AUDIT_ZH="$TMP_ROOT/audit-zh"
OUT_ZH="$(
  LC_ALL=C PATH="$FAKE_BIN:$PATH" \
  CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$AUDIT_ZH" \
  bash "$WRAPPER" --cwd "$REPO_A" --prompt "$LONG_ZH"
)"
assert_contains "$OUT_ZH" "status: ok (exit 0)" "long Chinese prompt succeeds under LC_ALL=C"
if command -v python3 >/dev/null 2>&1; then
  ZH_CHECK="$(python3 -c 'import json,sys; r=json.loads(open(sys.argv[1], encoding="utf-8").readline()); p=r["prompt_preview"]; print(len(p), p.endswith("..."), p[:5])' "$AUDIT_ZH/audit.jsonl")"
  assert_eq "$ZH_CHECK" "160 True 设设设设设" "long Chinese prompt preview truncates to 160 valid UTF-8 chars under LC_ALL=C"
fi

# 11e. Existing audit dir permissions are not overwritten
SHARED_AUDIT="$TMP_ROOT/shared-audit"
mkdir -p -- "$SHARED_AUDIT"
chmod 750 "$SHARED_AUDIT"
PATH="$FAKE_BIN:$PATH" CODEX_WORKER_AUDIT="index" CODEX_WORKER_AUDIT_DIR="$SHARED_AUDIT" \
  bash "$WRAPPER" --cwd "$REPO_A" --prompt "Preserve existing dir mode" >/dev/null
assert_eq "$(get_octal_mode "$SHARED_AUDIT")" "750" "existing audit dir mode is preserved"

# 11f. index mode on failed run reusing pre-existing --out does NOT record stale out_file
STALE_IDX_OUT="$TMP_ROOT/stale-index.md"
printf 'OLD REPORT\n' >"$STALE_IDX_OUT"
AUDIT_STALE="$TMP_ROOT/audit-stale"
set +e
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_FAIL=1 \
  CODEX_WORKER_AUDIT="index" CODEX_WORKER_AUDIT_DIR="$AUDIT_STALE" \
  bash "$WRAPPER" --cwd "$REPO_A" --out "$STALE_IDX_OUT" --prompt "Fail reuse out" >/dev/null 2>&1
set -e
assert_contains "$(cat "$AUDIT_STALE/audit.jsonl")" '"out_file":""' "index mode omits stale --out on failed run"

# 11g. Malformed/truncated lines in audit.jsonl are skipped cleanly
BAD_AUDIT="$TMP_ROOT/audit-bad"
mkdir -p -- "$BAD_AUDIT"
head -n 1 "$AUDIT_DIR/audit.jsonl" >"$BAD_AUDIT/audit.jsonl"
printf '{"run_id":"partial\nnull\nnot-json\n' >>"$BAD_AUDIT/audit.jsonl"
BAD_JSONL="$(bash "$AUDITOR" --dir "$BAD_AUDIT" --recent 10 --json)"
assert_eq "$(printf '%s\n' "$BAD_JSONL" | wc -l | tr -d ' ')" "1" "malformed/truncated JSONL lines are skipped cleanly"
BAD_STATS="$(bash "$AUDITOR" --dir "$BAD_AUDIT" --stats --json)"
assert_contains "$BAD_STATS" '"matching_runs":1' "--stats ignores malformed/truncated lines"

# 11h. --days 7 includes today's runs
DAYS_OUT="$(bash "$AUDITOR" --dir "$AUDIT_DIR" --days 7 --stats --json)"
assert_contains "$DAYS_OUT" '"matching_runs":5' "--days 7 matches all 5 runs from today"

# 11i. CODEX_WORKER_AUDIT=off ignores unwritable/unresolvable CODEX_WORKER_AUDIT_DIR
UNACCESSIBLE_DIR="$TMP_ROOT/no-exec-dir"
mkdir -p -- "$UNACCESSIBLE_DIR"
chmod 000 "$UNACCESSIBLE_DIR"
OUT_OFF_UNACC="$(
  PATH="$FAKE_BIN:$PATH" CODEX_WORKER_AUDIT="off" CODEX_WORKER_AUDIT_DIR="$UNACCESSIBLE_DIR/sub" \
  bash "$WRAPPER" --cwd "$REPO_A" --prompt "Audit off skips dir resolution"
)"
chmod 700 "$UNACCESSIBLE_DIR"
assert_contains "$OUT_OFF_UNACC" "status: ok (exit 0)" "audit=off skips resolving unreachable audit dir"

# 11j. Long repo/model names truncate within column width including ellipsis
LONG_AUDIT="$TMP_ROOT/audit-colwidth"
mkdir -p -- "$LONG_AUDIT"
printf '{"schema_version":1,"run_id":"20261202T140000Z_wide0001","started_at":"2026-12-02T14:00:00Z","finished_at":"2026-12-02T14:00:01Z","duration_ms":100,"caller":"other","antigravity_conversation_id":"","antigravity_trajectory_id":"","antigravity_project_id":"","mode":"exec","scene":"review.l2","requested_model":"","effective_model":"very-long-model-name-v2","requested_effort":"high","effective_effort":"high","sandbox":"read-only","worktree":false,"review_flag":"","repo_root":"/tmp/antigravity-codex-workflow","cwd":"/tmp/antigravity-codex-workflow","effective_cwd":"/tmp/antigravity-codex-workflow","git_branch":"main","git_head":"abc1234","session_id":"66666666-2222-3333-4444-555555555555","resumed_session_id":"","status":"ok","exit_code":0,"tokens_used":100,"prompt_chars":2,"output_chars":2,"prompt_preview":"hi","run_dir":"","prompt_file":"","out_file":"","log_file":""}\n' >"$LONG_AUDIT/audit.jsonl"
WIDE_OUT="$(bash "$AUDITOR" --dir "$LONG_AUDIT" --recent 5)"
assert_contains "$WIDE_OUT" "antigravity-c... review.l2 very-long-m..." "long repo/model values fit column width including ellipsis"

# 12. --serve local dashboard: runtime detection, routes, snapshot reads, and security guards
set +e
bash "$AUDITOR" --dir "$AUDIT_DIR" --serve --port 70000 >/dev/null 2>&1
RC_BAD_PORT=$?
bash "$AUDITOR" --dir "$AUDIT_DIR" --serve --stats >/dev/null 2>&1
RC_SERVE_CONFLICT=$?
set -e
assert_eq "$RC_BAD_PORT" "2" "--serve rejects --port above 65535"
assert_eq "$RC_SERVE_CONFLICT" "2" "--serve conflicts with --stats"

# Missing/stubbed runtimes exit 1 with CLI fallback guidance (no crash).
NO_RT_BIN="$TMP_ROOT/no-rt-bin"
mkdir -p -- "$NO_RT_BIN"
for rt in python3 python node; do
  printf '#!/usr/bin/env bash\nexit 127\n' >"$NO_RT_BIN/$rt"
  chmod +x "$NO_RT_BIN/$rt"
done
set +e
NO_RT_OUT="$(PATH="$NO_RT_BIN:$PATH" bash "$AUDITOR" --dir "$AUDIT_DIR" --serve --no-open 2>&1)"
RC_NO_RT=$?
set -e
assert_eq "$RC_NO_RT" "1" "--serve exits 1 when python3/python/node are unusable stubs"
assert_contains "$NO_RT_OUT" "requires python3" "--serve missing-runtime error names python3 and node"
assert_contains "$NO_RT_OUT" "or node" "--serve missing-runtime error mentions node fallback"
assert_contains "$NO_RT_OUT" "--recent" "--serve missing-runtime error suggests --recent"
assert_contains "$NO_RT_OUT" "--stats" "--serve missing-runtime error suggests --stats"

TEST_PYTHON=""
TEST_IS_DARWIN=0
[[ "$(uname -s 2>/dev/null || true)" == "Darwin" ]] && TEST_IS_DARWIN=1
for cand in python3 python; do
  cand_path="$(command -v "$cand" 2>/dev/null || true)"
  [[ -n "$cand_path" ]] || continue
  if [[ "$TEST_IS_DARWIN" -eq 1 && ( "$cand_path" == "/usr/bin/python3" || "$cand_path" == "/usr/bin/python" || "$cand_path" -ef "/usr/bin/python3" || "$cand_path" -ef "/usr/bin/python" ) ]]; then
    xcode-select -p >/dev/null 2>&1 || continue
  fi
  if "$cand_path" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' >/dev/null 2>&1; then
    TEST_PYTHON="$cand"
    break
  fi
done
TEST_NODE=""
if command -v node >/dev/null 2>&1 && node -e 'const x = 0n; new URL("http://127.0.0.1"); process.exit(x === 0n ? 0 : 1)' >/dev/null 2>&1; then
  TEST_NODE="node"
fi

if [[ -n "$TEST_PYTHON" || -n "$TEST_NODE" ]]; then
  SERVE_PIDS=""
  track_serve_pid() {
    SERVE_PIDS="${SERVE_PIDS:+$SERVE_PIDS }$1"
  }
  stop_serve_pid() {
    local target="$1"
    local next="" p
    kill "$target" 2>/dev/null || true
    wait "$target" 2>/dev/null || true
    for p in $SERVE_PIDS; do
      [[ "$p" == "$target" ]] && continue
      next="${next:+$next }$p"
    done
    SERVE_PIDS="$next"
  }
  cleanup_serve_tests() {
    local p
    for p in $SERVE_PIDS; do
      kill "$p" 2>/dev/null || true
    done
    rm -rf -- "$TMP_ROOT"
  }
  trap cleanup_serve_tests EXIT

  pick_free_port() {
    if [[ -n "$TEST_PYTHON" ]]; then
      "$TEST_PYTHON" -c 'import socket,sys; s=socket.socket(); s.bind(("127.0.0.1", 0)); sys.stdout.buffer.write(("%d\n" % s.getsockname()[1]).encode("ascii")); s.close()'
    else
      node -e 'const n=require("net"),s=n.createServer();s.listen(0,"127.0.0.1",()=>{process.stdout.write(s.address().port+"\n");s.close();});'
    fi
  }

  is_port_free() {
    local p="$1"
    if [[ -n "$TEST_PYTHON" ]]; then
      "$TEST_PYTHON" -c 'import socket,sys; s=socket.socket(); s.bind(("127.0.0.1", int(sys.argv[1]))); s.close()' "$p" >/dev/null 2>&1
    else
      node -e 'const n=require("net"),s=n.createServer();s.on("error",()=>process.exit(1));s.listen({host:"127.0.0.1",port:Number(process.argv[1]),exclusive:true},()=>s.close(()=>process.exit(0)));' "$p" >/dev/null 2>&1
    fi
  }

  http_req() {
    if [[ -n "$TEST_PYTHON" ]]; then
      "$TEST_PYTHON" - "$@" <<'PY'
import socket
import sys
port, path = int(sys.argv[1]), "/" + sys.argv[2].lstrip("/")
method = sys.argv[3] if len(sys.argv) > 3 else "GET"
host = sys.argv[4] if len(sys.argv) > 4 else "127.0.0.1:%d" % port
extra_host = sys.argv[5] if len(sys.argv) > 5 else ""
hdrs = ["%s %s HTTP/1.1" % (method, path), "Host: %s" % host]
if extra_host:
    hdrs.append("Host: %s" % extra_host)
hdrs.append("Connection: close")
raw_req = ("\r\n".join(hdrs) + "\r\n\r\n").encode("ascii")
s = socket.create_connection(("127.0.0.1", port), timeout=10)
try:
    s.sendall(raw_req)
    chunks = []
    while True:
        buf = s.recv(65536)
        if not buf:
            break
        chunks.append(buf)
finally:
    s.close()
raw = b"".join(chunks).decode("utf-8", "replace")
head, _, body = raw.partition("\r\n\r\n")
lines = head.split("\r\n")
code = lines[0].split(" ")[1] if lines and len(lines[0].split(" ")) >= 2 else "0"
ctype = ""
csp = ""
for ln in lines[1:]:
    k, _, v = ln.partition(":")
    kl = k.strip().lower()
    if kl == "content-type":
        ctype = v.strip()
    elif kl == "content-security-policy":
        csp = v.strip()
sys.stdout.buffer.write(("%s\n%s\n%s\n%s" % (code, ctype, csp, body)).encode("utf-8"))
PY
    else
      node - "$@" <<'JS'
const net = require('net');
const port = Number(process.argv[2]);
const reqPath = '/' + String(process.argv[3] || '').replace(/^\/+/, '');
const method = process.argv[4] || 'GET';
const host = process.argv[5] || `127.0.0.1:${port}`;
const extraHost = process.argv[6] || '';
const hdrs = [`${method} ${reqPath} HTTP/1.1`, `Host: ${host}`];
if (extraHost) hdrs.push(`Host: ${extraHost}`);
hdrs.push('Connection: close');
const sock = net.createConnection({ host: '127.0.0.1', port });
sock.setTimeout(10000, () => { sock.destroy(); process.exit(1); });
const chunks = [];
sock.on('connect', () => sock.write(hdrs.join('\r\n') + '\r\n\r\n'));
sock.on('data', (c) => chunks.push(c));
sock.on('error', () => process.exit(1));
sock.on('end', () => {
  const raw = Buffer.concat(chunks).toString('utf8');
  const sep = raw.indexOf('\r\n\r\n');
  const head = sep >= 0 ? raw.slice(0, sep) : raw;
  const body = sep >= 0 ? raw.slice(sep + 4) : '';
  const lines = head.split('\r\n');
  const code = (lines[0].split(' ')[1]) || '0';
  let ctype = '', csp = '';
  for (const ln of lines.slice(1)) {
    const idx = ln.indexOf(':');
    if (idx < 0) continue;
    const kl = ln.slice(0, idx).trim().toLowerCase();
    const v = ln.slice(idx + 1).trim();
    if (kl === 'content-type') ctype = v;
    else if (kl === 'content-security-policy') csp = v;
  }
  process.stdout.write(`${code}\n${ctype}\n${csp}\n${body}`);
});
JS
    fi
  }
  # Paths are passed without a leading slash so MSYS/Git Bash never rewrites them as file paths.
  http_status() { http_req "$@" 2>/dev/null | head -n 1; }
  http_body() { http_req "$@" 2>/dev/null | tail -n +4; }

  SECRET_FILE="$TMP_ROOT/outside-secret.txt"
  printf 'TOP_SECRET_MARKER\n' >"$SECRET_FILE"
  FAKE_CODEX_HOME="$TMP_ROOT/fake-codex-home"
  TODAY_PATH="$(date -u '+%Y/%m/%d')"
  mkdir -p -- "$FAKE_CODEX_HOME/sessions/$TODAY_PATH" "$AUDIT_DIR/runs/2026-12/20261202T150000Z_symlnk01"
  printf 'model = "gpt-codex-default"\nmodel_reasoning_effort = "medium"\n\n[tui]\nmodel = "ignored"\n' >"$FAKE_CODEX_HOME/config.toml"
  cat >"$FAKE_CODEX_HOME/models_cache.json" <<'MCJSON'
{"fetched_at":"2026-12-07T15:51:03Z","models":[{"slug":"gpt-6.2-sol","display_name":"GPT-6.2-Sol","description":"Fast","default_reasoning_level":"low","visibility":"list","supported_reasoning_levels":[{"effort":"low"},{"effort":"high"},{"effort":"ultra"}]},{"slug":"hidden-model","visibility":"hide","supported_reasoning_levels":[]}]}
MCJSON
  ln -s "$SECRET_FILE" "$AUDIT_DIR/runs/2026-12/20261202T150000Z_symlnk01/prompt.txt"
  printf '{"schema_version":1,"run_id":"20261202T150000Z_escape01","started_at":"2026-12-02T15:00:00Z","status":"ok","prompt_preview":"escape","prompt_file":"%s","out_file":"","log_file":""}\n' "$SECRET_FILE" >>"$AUDIT_DIR/audit.jsonl"
  printf '{"schema_version":1,"run_id":"20261202T150000Z_symlnk01","started_at":"2026-12-02T15:00:00Z","status":"ok","prompt_preview":"symlink","prompt_file":"%s","out_file":"","log_file":""}\n' "$AUDIT_DIR/runs/2026-12/20261202T150000Z_symlnk01/prompt.txt" >>"$AUDIT_DIR/audit.jsonl"
  printf '{"schema_version":1,"run_id":"20261202T150001Z_cctitl01","started_at":"2026-12-02T15:00:01Z","status":"ok","caller":"claude-code","claude_session_id":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee","claude_session_title":"Serve Ledger Claude Title","prompt_preview":"cc","prompt_file":"","out_file":"","log_file":""}\n' >>"$AUDIT_DIR/audit.jsonl"

  # Synthetic rollout fixture for RUN_ID_1 ($SESS_1) + symlinked rollout escape fixture.
  SESS_SYM_UUID="99999999-2222-3333-4444-555555555555"
  printf '{"schema_version":1,"run_id":"20261202T150002Z_symtrc01","started_at":"2026-12-02T15:00:02Z","status":"ok","session_id":"%s","prompt_preview":"symtrace","prompt_file":"","out_file":"","log_file":""}\n' "$SESS_SYM_UUID" >>"$AUDIT_DIR/audit.jsonl"
  ln -s "$SECRET_FILE" "$FAKE_CODEX_HOME/sessions/$TODAY_PATH/rollout-2026-12-02T15-00-02-$SESS_SYM_UUID.jsonl"
  ROLLOUT_1="$FAKE_CODEX_HOME/sessions/$TODAY_PATH/rollout-2026-12-02T14-00-00-$SESS_1.jsonl"
  cat >"$ROLLOUT_1" <<'RJSONL'
{"timestamp":"2026-12-02T14:00:00Z","type":"session_meta","payload":{"id":"meta","base_instructions":"BASE_INSTR_SHOULD_STRIP"}}
{"timestamp":"2026-12-02T14:00:00Z","type":"world_state","payload":{"full":"WORLD_STATE_SHOULD_STRIP"}}
{"timestamp":"2026-12-02T14:00:01Z","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-1","model_context_window":272000}}
{"timestamp":"2026-12-02T14:00:01Z","type":"turn_context","payload":{"turn_id":"turn-1","model":"gpt-6.2-sol","effort":"xhigh","cwd":"/tmp"}}
{"timestamp":"2026-12-02T14:00:02Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>BOILERPLATE_STRIP</environment_context>"}]}}
{"timestamp":"2026-12-02T14:00:02Z","type":"response_item","payload":{"type":"reasoning","summary":[{"type":"summary_text","text":"SUMMARY_REASONING_OK"}],"encrypted_content":"ENCRYPTED_BLOB_SHOULD_STRIP"}}
{"timestamp":"2026-12-02T14:00:03Z","type":"response_item","payload":{"type":"reasoning","summary":[],"encrypted_content":"ENCRYPTED_ONLY_STRIP"}}
{"timestamp":"2026-12-02T14:00:04Z","type":"response_item","payload":{"type":"custom_tool_call","call_id":"call-1","name":"exec","input":"{\"cmd\":\"echo TRACE_CMD_OK\"}"}}
{"timestamp":"2026-12-02T14:00:05Z","type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"call-1","output":[{"type":"output_text","text":"TRACE_OUT_OK"}]}}
{"timestamp":"2026-12-02T14:00:06Z","type":"response_item","payload":{"type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"TRACE_COMMENTARY_OK"}]}}
{"timestamp":"2026-12-02T14:00:07Z","type":"token_usage_record","payload":{"thread_token_usage":{"input_tokens":1200,"cached_input_tokens":800,"output_tokens":300,"reasoning_output_tokens":150,"total_tokens":1500}}}
{"timestamp":"2026-12-02T14:00:08Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-1","duration_ms":7000}}
RJSONL

  run_config_http_suite() {
    local port="$1"
    local cfg_file="$2"
    local disabled_port="$3"
    local label="$4"
    local fixtures_dir="$ROOT_DIR/tests/fixtures/config-edit"
    local runner_out=""
    local runner_rc=0
    set +e
    if [[ -n "$TEST_PYTHON" ]]; then
      runner_out="$("$TEST_PYTHON" - "$port" "$cfg_file" "$disabled_port" "$fixtures_dir" <<'PY' 2>&1
import json, os, re, socket, sys

port = int(sys.argv[1])
cfg_file = sys.argv[2]
disabled_port = int(sys.argv[3])
fixtures_dir = sys.argv[4]

def raw_req(p, method, path, headers=None, body=b""):
    hdrs = ["%s %s HTTP/1.1" % (method, path), "Host: 127.0.0.1:%d" % p]
    for k, v in (headers or []):
        hdrs.append("%s: %s" % (k, v))
    hdrs.append("Connection: close")
    payload = ("\r\n".join(hdrs) + "\r\n\r\n").encode("ascii") + body
    s = socket.create_connection(("127.0.0.1", p), timeout=10)
    try:
        s.sendall(payload)
        chunks = []
        while True:
            buf = s.recv(65536)
            if not buf:
                break
            chunks.append(buf)
    finally:
        s.close()
    raw = b"".join(chunks)
    sep = raw.find(b"\r\n\r\n")
    head = raw[:sep].decode("ascii", "replace") if sep >= 0 else raw.decode("ascii", "replace")
    bdata = raw[sep + 4:] if sep >= 0 else b""
    lines = head.split("\r\n")
    status = int(lines[0].split(" ")[1]) if lines and len(lines[0].split(" ")) >= 2 else 0
    hmap = {}
    for ln in lines[1:]:
        k, _, v = ln.partition(":")
        hmap[k.strip().lower()] = v.strip()
    return status, hmap, bdata

fails = []
checks = 0
def check(cond, msg):
    global checks
    checks += 1
    if not cond:
        fails.append(msg)

# 1. /api/meta exposes config_supported and 64-hex write_token
st, _, b = raw_req(port, "GET", "/api/meta")
meta = json.loads(b.decode("utf-8"))
check(st == 200 and meta.get("config_supported") is True, "/api/meta config_supported=true")
tok = meta.get("write_token", "")
check(isinstance(tok, str) and bool(re.fullmatch(r"[0-9a-f]{64}", tok)), "/api/meta write_token is 64-hex")

# 2. GET /api/config exposes codex_defaults and filtered models_cache
st, _, b = raw_req(port, "GET", "/api/config")
snap = json.loads(b.decode("utf-8"))
check(st == 200, "GET /api/config returns 200")
check(snap.get("codex_defaults", {}).get("model") == "gpt-codex-default", "codex_defaults.model")
check(snap.get("codex_defaults", {}).get("effort") == "medium", "codex_defaults.effort")
check(snap.get("codex_defaults", {}).get("found") is True, "codex_defaults.found")
slugs = [m.get("slug") for m in snap.get("models", [])]
check(slugs == ["gpt-6.2-sol"], "models filters visibility==list, got %r" % (slugs,))

# 3. Run all shared fixtures in tests/fixtures/config-edit/
origin = "http://127.0.0.1:%d" % port
for name in sorted(os.listdir(fixtures_dir)):
    cdir = os.path.join(fixtures_dir, name)
    if not os.path.isdir(cdir):
        continue
    in_path = os.path.join(cdir, "input.toml")
    ch_path = os.path.join(cdir, "changes.json")
    exp_path = os.path.join(cdir, "expected.toml")
    err_path = os.path.join(cdir, "expected-error.txt")
    has_input = os.path.isfile(in_path)
    if has_input:
        with open(in_path, "rb") as f:
            in_bytes = f.read()
        with open(cfg_file, "wb") as f:
            f.write(in_bytes)
    else:
        if os.path.lexists(cfg_file):
            os.remove(cfg_file)
    st, _, b = raw_req(port, "GET", "/api/config")
    g = json.loads(b.decode("utf-8"))
    check(st == 200, "fixture %s GET /api/config 200" % name)
    if not has_input:
        check(g.get("exists") is False and g.get("etag") == "missing", "fixture %s missing etag" % name)
    with open(ch_path, "r", encoding="utf-8") as f:
        changes = json.load(f)
    body = json.dumps({"base_etag": g["etag"], "changes": changes}).encode("utf-8")
    hdrs = [
        ("Origin", origin),
        ("X-CW-Write-Token", tok),
        ("Content-Type", "application/json; charset=utf-8"),
        ("Content-Length", str(len(body))),
    ]
    st, _, b = raw_req(port, "POST", "/api/config", hdrs, body)
    resp = json.loads(b.decode("utf-8"))
    if os.path.isfile(err_path):
        with open(err_path, "r", encoding="utf-8") as f:
            exp_err = f.read().strip()
        check(st == 400 and resp.get("code") == "INVALID_ARGUMENT", "fixture %s expected 400 INVALID_ARGUMENT, got %s %r" % (name, st, resp))
        check(exp_err in str(resp.get("error", "")), "fixture %s error %r missing %r" % (name, resp.get("error"), exp_err))
    else:
        check(st == 200, "fixture %s expected 200, got %s %r" % (name, st, resp))
        with open(cfg_file, "rb") as f:
            actual = f.read()
        with open(exp_path, "rb") as f:
            expected = f.read()
        if has_input:
            check(actual == expected, "fixture %s byte mismatch" % name)
        else:
            check(actual.replace(b"\r\n", b"\n") == expected.replace(b"\r\n", b"\n"), "fixture %s seeded mismatch" % name)

# 4. HTTP guard & conflict cases
with open(cfg_file, "wb") as f:
    f.write(b'[default]\nmodel = "base"\n')
st, _, b = raw_req(port, "GET", "/api/config")
good_etag = json.loads(b.decode("utf-8"))["etag"]
valid_body = json.dumps({"base_etag": good_etag, "changes": [{"section": "default", "key": "model", "value": "gpt-next"}]}).encode("utf-8")

# 4a. Etag conflict
conflict_body = json.dumps({"base_etag": "0" * 64, "changes": [{"section": "default", "key": "model", "value": "gpt-next"}]}).encode("utf-8")
st, _, b = raw_req(port, "POST", "/api/config", [("Origin", origin), ("X-CW-Write-Token", tok), ("Content-Type", "application/json"), ("Content-Length", str(len(conflict_body)))], conflict_body)
check(st == 409 and json.loads(b).get("code") == "CONFLICT", "etag conflict -> 409 CONFLICT, got %s" % st)

# 4b. Wrong token
st, _, b = raw_req(port, "POST", "/api/config", [("Origin", origin), ("X-CW-Write-Token", "0" * 64), ("Content-Type", "application/json"), ("Content-Length", str(len(valid_body)))], valid_body)
check(st == 403 and json.loads(b).get("code") == "FORBIDDEN", "wrong token -> 403 FORBIDDEN, got %s" % st)

# 4c. Wrong or missing Origin
st, _, b = raw_req(port, "POST", "/api/config", [("Origin", "http://evil.example"), ("X-CW-Write-Token", tok), ("Content-Type", "application/json"), ("Content-Length", str(len(valid_body)))], valid_body)
check(st == 403 and json.loads(b).get("code") == "FORBIDDEN", "wrong origin -> 403 FORBIDDEN, got %s" % st)
st, _, b = raw_req(port, "POST", "/api/config", [("X-CW-Write-Token", tok), ("Content-Type", "application/json"), ("Content-Length", str(len(valid_body)))], valid_body)
check(st == 403 and json.loads(b).get("code") == "FORBIDDEN", "missing origin -> 403 FORBIDDEN, got %s" % st)

# 4d. Wrong Content-Type
st, _, b = raw_req(port, "POST", "/api/config", [("Origin", origin), ("X-CW-Write-Token", tok), ("Content-Type", "text/plain"), ("Content-Length", str(len(valid_body)))], valid_body)
check(st == 415 and json.loads(b).get("code") == "INVALID_ARGUMENT", "wrong content-type -> 415, got %s" % st)

# 4e. Oversize body (> 16 KiB)
big_body = b"{" + b" " * 17000 + b"}"
st, _, b = raw_req(port, "POST", "/api/config", [("Origin", origin), ("X-CW-Write-Token", tok), ("Content-Type", "application/json"), ("Content-Length", str(len(big_body)))], b"")
check(st == 413 and json.loads(b).get("code") == "INVALID_ARGUMENT", "oversize body -> 413, got %s" % st)

# 4f. Missing Content-Length / chunked
st, _, b = raw_req(port, "POST", "/api/config", [("Origin", origin), ("X-CW-Write-Token", tok), ("Content-Type", "application/json"), ("Transfer-Encoding", "chunked")], b"0\r\n\r\n")
check(st == 411 and json.loads(b).get("code") == "INVALID_ARGUMENT", "chunked body -> 411, got %s" % st)

# 4g. OPTIONS returns 405 with per-route Allow
st, hmap, _ = raw_req(port, "OPTIONS", "/api/config", [("Origin", origin)])
check(st == 405 and "POST" in hmap.get("allow", ""), "OPTIONS /api/config -> 405 Allow POST, got %s %r" % (st, hmap.get("allow")))
st, hmap, _ = raw_req(port, "OPTIONS", "/api/meta", [("Origin", origin)])
check(st == 405 and "POST" not in hmap.get("allow", ""), "OPTIONS /api/meta -> 405 Allow GET, HEAD, got %s %r" % (st, hmap.get("allow")))

# 4h. Disabled config (CODEX_WORKER_CONFIG="")
st, _, b = raw_req(disabled_port, "GET", "/api/meta")
dtok = json.loads(b.decode("utf-8")).get("write_token", "")
st, _, b = raw_req(disabled_port, "GET", "/api/config")
dsnap = json.loads(b.decode("utf-8"))
check(st == 200 and dsnap.get("disabled") is True and dsnap.get("writable") is False, "disabled GET /api/config")
dbody = json.dumps({"base_etag": "missing", "changes": [{"section": "default", "key": "model", "value": "gpt-x"}]}).encode("utf-8")
st, _, b = raw_req(disabled_port, "POST", "/api/config", [("Origin", "http://127.0.0.1:%d" % disabled_port), ("X-CW-Write-Token", dtok), ("Content-Type", "application/json"), ("Content-Length", str(len(dbody)))], dbody)
check(st == 403 and json.loads(b).get("code") == "DISABLED", "disabled POST /api/config -> 403 DISABLED, got %s" % st)

if fails:
    sys.stderr.write("\n".join(fails) + "\n")
    sys.exit(1)
print("OK %d" % checks)
PY
)"
      runner_rc=$?
    else
      runner_out="$(node - "$port" "$cfg_file" "$disabled_port" "$fixtures_dir" <<'JS' 2>&1
const fs = require('fs');
const net = require('net');
const path = require('path');

const port = Number(process.argv[2]);
const cfgFile = process.argv[3];
const disabledPort = Number(process.argv[4]);
const fixturesDir = process.argv[5];

function rawReq(p, method, reqPath, headers = [], body = Buffer.alloc(0)) {
  return new Promise((resolve, reject) => {
    const hdrs = [`${method} ${reqPath} HTTP/1.1`, `Host: 127.0.0.1:${p}`];
    for (const [k, v] of headers) hdrs.push(`${k}: ${v}`);
    hdrs.push('Connection: close');
    const payload = Buffer.concat([Buffer.from(hdrs.join('\r\n') + '\r\n\r\n', 'ascii'), body]);
    const sock = net.createConnection({ host: '127.0.0.1', port: p });
    sock.setTimeout(10000, () => { sock.destroy(); reject(new Error('timeout')); });
    const chunks = [];
    sock.on('connect', () => sock.write(payload));
    sock.on('data', (c) => chunks.push(c));
    sock.on('error', reject);
    sock.on('end', () => {
      const raw = Buffer.concat(chunks);
      const sep = raw.indexOf('\r\n\r\n');
      const head = (sep >= 0 ? raw.subarray(0, sep) : raw).toString('ascii');
      const bdata = sep >= 0 ? raw.subarray(sep + 4) : Buffer.alloc(0);
      const lines = head.split('\r\n');
      const status = Number((lines[0] || '').split(' ')[1] || '0');
      const hmap = {};
      for (const ln of lines.slice(1)) {
        const idx = ln.indexOf(':');
        if (idx >= 0) hmap[ln.slice(0, idx).trim().toLowerCase()] = ln.slice(idx + 1).trim();
      }
      resolve({ status, headers: hmap, body: bdata });
    });
  });
}

(async () => {
  const fails = [];
  let checks = 0;
  const check = (cond, msg) => { checks += 1; if (!cond) fails.push(msg); };

  let r = await rawReq(port, 'GET', '/api/meta');
  const meta = JSON.parse(r.body.toString('utf8'));
  check(r.status === 200 && meta.config_supported === true, '/api/meta config_supported=true');
  const tok = meta.write_token || '';
  check(typeof tok === 'string' && /^[0-9a-f]{64}$/.test(tok), '/api/meta write_token 64-hex');

  r = await rawReq(port, 'GET', '/api/config');
  const snap = JSON.parse(r.body.toString('utf8'));
  check(r.status === 200, 'GET /api/config 200');
  check(snap.codex_defaults && snap.codex_defaults.model === 'gpt-codex-default', 'codex_defaults.model');
  check(snap.codex_defaults && snap.codex_defaults.effort === 'medium', 'codex_defaults.effort');
  check(Array.isArray(snap.models) && snap.models.length === 1 && snap.models[0].slug === 'gpt-6.2-sol', 'models filtered');

  const origin = `http://127.0.0.1:${port}`;
  for (const name of fs.readdirSync(fixturesDir).sort()) {
    const cdir = path.join(fixturesDir, name);
    if (!fs.statSync(cdir).isDirectory()) continue;
    const inPath = path.join(cdir, 'input.toml');
    const chPath = path.join(cdir, 'changes.json');
    const expPath = path.join(cdir, 'expected.toml');
    const errPath = path.join(cdir, 'expected-error.txt');
    const hasInput = fs.existsSync(inPath);
    if (hasInput) fs.writeFileSync(cfgFile, fs.readFileSync(inPath));
    else if (fs.existsSync(cfgFile)) fs.unlinkSync(cfgFile);
    r = await rawReq(port, 'GET', '/api/config');
    const g = JSON.parse(r.body.toString('utf8'));
    check(r.status === 200, `fixture ${name} GET 200`);
    if (!hasInput) check(g.exists === false && g.etag === 'missing', `fixture ${name} missing etag`);
    const changes = JSON.parse(fs.readFileSync(chPath, 'utf8'));
    const body = Buffer.from(JSON.stringify({ base_etag: g.etag, changes }), 'utf8');
    r = await rawReq(port, 'POST', '/api/config', [
      ['Origin', origin], ['X-CW-Write-Token', tok],
      ['Content-Type', 'application/json; charset=utf-8'], ['Content-Length', String(body.length)],
    ], body);
    const resp = JSON.parse(r.body.toString('utf8'));
    if (fs.existsSync(errPath)) {
      const expErr = fs.readFileSync(errPath, 'utf8').trim();
      check(r.status === 400 && resp.code === 'INVALID_ARGUMENT', `fixture ${name} expected 400`);
      check(String(resp.error || '').includes(expErr), `fixture ${name} err mismatch`);
    } else {
      check(r.status === 200, `fixture ${name} expected 200, got ${r.status}`);
      const actual = fs.readFileSync(cfgFile);
      const expected = fs.readFileSync(expPath);
      if (hasInput) check(actual.equals(expected), `fixture ${name} byte mismatch`);
      else check(actual.toString('utf8').replace(/\r\n/g, '\n') === expected.toString('utf8').replace(/\r\n/g, '\n'), `fixture ${name} seeded mismatch`);
    }
  }

  fs.writeFileSync(cfgFile, '[default]\nmodel = "base"\n', 'utf8');
  r = await rawReq(port, 'GET', '/api/config');
  const goodEtag = JSON.parse(r.body.toString('utf8')).etag;
  const validBody = Buffer.from(JSON.stringify({ base_etag: goodEtag, changes: [{ section: 'default', key: 'model', value: 'gpt-next' }] }), 'utf8');
  const conflictBody = Buffer.from(JSON.stringify({ base_etag: '0'.repeat(64), changes: [{ section: 'default', key: 'model', value: 'gpt-next' }] }), 'utf8');

  r = await rawReq(port, 'POST', '/api/config', [['Origin', origin], ['X-CW-Write-Token', tok], ['Content-Type', 'application/json'], ['Content-Length', String(conflictBody.length)]], conflictBody);
  check(r.status === 409 && JSON.parse(r.body.toString('utf8')).code === 'CONFLICT', 'etag conflict');
  r = await rawReq(port, 'POST', '/api/config', [['Origin', origin], ['X-CW-Write-Token', '0'.repeat(64)], ['Content-Type', 'application/json'], ['Content-Length', String(validBody.length)]], validBody);
  check(r.status === 403 && JSON.parse(r.body.toString('utf8')).code === 'FORBIDDEN', 'wrong token');
  r = await rawReq(port, 'POST', '/api/config', [['Origin', 'http://evil.example'], ['X-CW-Write-Token', tok], ['Content-Type', 'application/json'], ['Content-Length', String(validBody.length)]], validBody);
  check(r.status === 403 && JSON.parse(r.body.toString('utf8')).code === 'FORBIDDEN', 'wrong origin');
  r = await rawReq(port, 'POST', '/api/config', [['X-CW-Write-Token', tok], ['Content-Type', 'application/json'], ['Content-Length', String(validBody.length)]], validBody);
  check(r.status === 403 && JSON.parse(r.body.toString('utf8')).code === 'FORBIDDEN', 'missing origin');
  r = await rawReq(port, 'POST', '/api/config', [['Origin', origin], ['X-CW-Write-Token', tok], ['Content-Type', 'text/plain'], ['Content-Length', String(validBody.length)]], validBody);
  check(r.status === 415 && JSON.parse(r.body.toString('utf8')).code === 'INVALID_ARGUMENT', 'wrong content-type');
  r = await rawReq(port, 'POST', '/api/config', [['Origin', origin], ['X-CW-Write-Token', tok], ['Content-Type', 'application/json'], ['Content-Length', '17002']], Buffer.alloc(0));
  check(r.status === 413 && JSON.parse(r.body.toString('utf8')).code === 'INVALID_ARGUMENT', 'oversize body');
  r = await rawReq(port, 'POST', '/api/config', [['Origin', origin], ['X-CW-Write-Token', tok], ['Content-Type', 'application/json'], ['Transfer-Encoding', 'chunked']], Buffer.from('0\r\n\r\n'));
  check(r.status === 411 && JSON.parse(r.body.toString('utf8')).code === 'INVALID_ARGUMENT', 'chunked body');
  r = await rawReq(port, 'OPTIONS', '/api/config', [['Origin', origin]]);
  check(r.status === 405 && String(r.headers.allow || '').includes('POST'), 'OPTIONS /api/config');
  r = await rawReq(port, 'OPTIONS', '/api/meta', [['Origin', origin]]);
  check(r.status === 405 && !String(r.headers.allow || '').includes('POST'), 'OPTIONS /api/meta');

  r = await rawReq(disabledPort, 'GET', '/api/meta');
  const dtok = JSON.parse(r.body.toString('utf8')).write_token || '';
  r = await rawReq(disabledPort, 'GET', '/api/config');
  const dsnap = JSON.parse(r.body.toString('utf8'));
  check(r.status === 200 && dsnap.disabled === true && dsnap.writable === false, 'disabled GET /api/config');
  const dbody = Buffer.from(JSON.stringify({ base_etag: 'missing', changes: [{ section: 'default', key: 'model', value: 'gpt-x' }] }), 'utf8');
  r = await rawReq(disabledPort, 'POST', '/api/config', [['Origin', `http://127.0.0.1:${disabledPort}`], ['X-CW-Write-Token', dtok], ['Content-Type', 'application/json'], ['Content-Length', String(dbody.length)]], dbody);
  check(r.status === 403 && JSON.parse(r.body.toString('utf8')).code === 'DISABLED', 'disabled POST /api/config');

  if (fails.length) { process.stderr.write(fails.join('\n') + '\n'); process.exit(1); }
  console.log(`OK ${checks}`);
})().catch((e) => { console.error(e); process.exit(1); });
JS
)"
      runner_rc=$?
    fi
    set -e
    assert_eq "$runner_rc" "0" "--serve ($label) /api/config fixtures and write guards pass (${runner_out})"
  }

  run_serve_suite() {
    local label="$1"
    local runtime_name="$2"
    local path_prefix="$3"
    local entry_script="$4"
    local port log_file pid ready=0 cfg_file

    port="$(pick_free_port)"
    log_file="$TMP_ROOT/serve-${label}.log"
    cfg_file="$TMP_ROOT/serve-config-${label}.toml"
    rm -f -- "$cfg_file"
    if [[ -n "$path_prefix" ]]; then
      CODEX_WORKER_CONFIG="$cfg_file" CODEX_HOME="$FAKE_CODEX_HOME" PATH="$path_prefix:$PATH" bash "$entry_script" --dir "$AUDIT_DIR" --serve --no-open --port "$port" >"$log_file" 2>&1 &
    else
      CODEX_WORKER_CONFIG="$cfg_file" CODEX_HOME="$FAKE_CODEX_HOME" bash "$entry_script" --dir "$AUDIT_DIR" --serve --no-open --port "$port" >"$log_file" 2>&1 &
    fi
    pid=$!
    track_serve_pid "$pid"

    for _ in $(seq 1 75); do
      if [[ "$(http_status "$port" api/meta || true)" == "200" ]]; then
        ready=1
        break
      fi
      sleep 0.2
    done
    assert_eq "$ready" "1" "--serve ($label) starts and answers on 127.0.0.1"

    if [[ "$ready" -eq 1 ]]; then
      local root_res meta_res ledger_res run1_res run4_res esc_res sym_res head_bad busy_out rc_busy
      root_res="$(http_req "$port" "")"
      assert_eq "$(head -n 1 <<<"$root_res")" "200" "--serve ($label) GET / returns 200"
      assert_contains "$root_res" "Codex Worker Audit" "--serve ($label) GET / returns the dashboard page"
      assert_contains "$root_res" "default-src 'none'" "--serve ($label) dashboard sends a restrictive CSP"
      assert_contains "$root_res" '<div id="root"></div>' "--serve ($label) dashboard serves the unified React UI bundle"

      meta_res="$(http_req "$port" api/meta | tr -d ' ')"
      assert_contains "$meta_res" '"exists":true' "--serve ($label) /api/meta reports ledger exists"
      assert_contains "$meta_res" '"sessions_enabled":true' "--serve ($label) /api/meta reports sessions_enabled by default"
      assert_contains "$meta_res" '"active_supported":true' "--serve ($label) /api/meta reports active_supported"
      assert_contains "$meta_res" '"config_supported":true' "--serve ($label) /api/meta reports config_supported"
      assert_contains "$meta_res" '"write_token":"' "--serve ($label) /api/meta exposes write_token"
      assert_contains "$meta_res" '"server":"audit_codex.sh"' "--serve ($label) /api/meta identifies the server"
      assert_contains "$meta_res" '/skills/codex-worker/scripts/audit_codex.sh"' "--serve ($label) /api/meta reports its own script_path"
      assert_contains "$meta_res" "\"runtime\":\"$runtime_name\"" "--serve ($label) /api/meta reports expected runtime"

      ledger_res="$(http_req "$port" api/ledger)"
      assert_contains "$ledger_res" "application/x-ndjson" "--serve ($label) /api/ledger is NDJSON"
      assert_contains "$ledger_res" "$RUN_ID_1" "--serve ($label) /api/ledger includes run 1"
      assert_contains "$ledger_res" "$RUN_ID_4" "--serve ($label) /api/ledger includes run 4"
      assert_contains "$ledger_res" '"claude_session_title":"Serve Ledger Claude Title"' "--serve ($label) /api/ledger passes claude_session_title through"

      run1_res="$(http_req "$port" "api/run?id=$RUN_ID_1")"
      assert_eq "$(head -n 1 <<<"$run1_res")" "200" "--serve ($label) /api/run returns 200 for a known run"
      assert_contains "$run1_res" "DEEP_PROMPT_TOKEN_ALPHA" "--serve ($label) /api/run returns full prompt.txt"
      assert_contains "$run1_res" "DEEP_OUTPUT_MARKER_OMEGA" "--serve ($label) /api/run returns full output.md"

      run4_res="$(http_req "$port" "api/run?id=$RUN_ID_4")"
      assert_contains "$run4_res" "simulated audit error" "--serve ($label) /api/run returns raw.log tail for failed run"

      esc_res="$(http_req "$port" "api/run?id=20261202T150000Z_escape01")"
      assert_eq "$(head -n 1 <<<"$esc_res")" "200" "--serve ($label) /api/run answers for a record pointing outside the audit dir"
      assert_not_contains "$esc_res" "TOP_SECRET_MARKER" "--serve ($label) never reads snapshot files outside the audit dir"
      # Only meaningful where ln -s creates a real symlink (Git Bash without developer mode copies instead).
      if [[ -L "$AUDIT_DIR/runs/2026-12/20261202T150000Z_symlnk01/prompt.txt" ]]; then
        sym_res="$(http_req "$port" "api/run?id=20261202T150000Z_symlnk01")"
        assert_not_contains "$sym_res" "TOP_SECRET_MARKER" "--serve ($label) never follows symlinks out of the audit dir"
      fi

      assert_eq "$(http_status "$port" 'api/run?id=..%2F..%2Fsecret')" "400" "--serve ($label) rejects malformed run ids"
      assert_eq "$(http_status "$port" 'api/run?id=nonexistent-run')" "404" "--serve ($label) returns 404 for unknown run ids"
      assert_eq "$(http_status "$port" 'api/trace?id=..%2Fsecret')" "400" "--serve ($label) /api/trace rejects malformed run ids"
      assert_eq "$(http_status "$port" "api/trace?id=$RUN_ID_1&offset=-1")" "400" "--serve ($label) /api/trace rejects negative offset"
      assert_eq "$(http_status "$port" "api/trace?id=$RUN_ID_1&offset=abc")" "400" "--serve ($label) /api/trace rejects non-numeric offset"
      assert_eq "$(http_status "$port" 'api/trace?id=nonexistent-run')" "404" "--serve ($label) /api/trace returns 404 for unknown run ids"

      # Completed rollout trace slimming + symlink containment.
      local trc1_res trc1_compact trc1_off trc1_same sym_trc_res
      trc1_res="$(http_req "$port" "api/trace?id=$RUN_ID_1")"
      assert_eq "$(head -n 1 <<<"$trc1_res")" "200" "--serve ($label) /api/trace returns 200 for completed run"
      trc1_compact="$(tail -n +4 <<<"$trc1_res" | tr -d ' ')"
      assert_contains "$trc1_compact" '"found":true' "--serve ($label) /api/trace locates rollout by session_id"
      assert_contains "$trc1_compact" '"active":false' "--serve ($label) /api/trace marks completed run inactive"
      assert_contains "$trc1_res" "SUMMARY_REASONING_OK" "--serve ($label) /api/trace includes reasoning summary"
      assert_contains "$trc1_res" "TRACE_CMD_OK" "--serve ($label) /api/trace includes tool_call input"
      assert_contains "$trc1_res" "TRACE_OUT_OK" "--serve ($label) /api/trace includes tool_out output"
      assert_contains "$trc1_res" "TRACE_COMMENTARY_OK" "--serve ($label) /api/trace includes assistant commentary"
      assert_contains "$trc1_compact" '"cached_input":800' "--serve ($label) /api/trace returns granular token usage"
      assert_contains "$trc1_compact" '"enc":true' "--serve ($label) /api/trace emits compact encrypted-only reasoning marker"
      assert_not_contains "$trc1_res" "ENCRYPTED_BLOB_SHOULD_STRIP" "--serve ($label) /api/trace strips encrypted_content"
      assert_not_contains "$trc1_res" "WORLD_STATE_SHOULD_STRIP" "--serve ($label) /api/trace strips world_state"
      assert_not_contains "$trc1_res" "BASE_INSTR_SHOULD_STRIP" "--serve ($label) /api/trace strips session_meta base_instructions"
      assert_not_contains "$trc1_res" "BOILERPLATE_STRIP" "--serve ($label) /api/trace strips injected user boilerplate"
      trc1_off="$(sed -n 's/.*"offset":\([0-9][0-9]*\).*/\1/p' <<<"$trc1_compact" | head -n 1)"
      trc1_same="$(http_body "$port" "api/trace?id=$RUN_ID_1&offset=${trc1_off:-0}" | tr -d ' ')"
      assert_contains "$trc1_same" '"unchanged":true' "--serve ($label) /api/trace short-circuits when offset equals file size"
      assert_contains "$trc1_same" '"events":[]' "--serve ($label) /api/trace returns empty events when unchanged"
      if [[ -L "$FAKE_CODEX_HOME/sessions/$TODAY_PATH/rollout-2026-12-02T15-00-02-$SESS_SYM_UUID.jsonl" ]]; then
        sym_trc_res="$(http_req "$port" "api/trace?id=20261202T150002Z_symtrc01")"
        assert_not_contains "$sym_trc_res" "TOP_SECRET_MARKER" "--serve ($label) /api/trace never follows symlinked rollouts outside sessions dir"
      fi

      # End-to-end live active run lifecycle + dead-PID filtering + dedup + incremental trace.
      local dead_pid live_gate live_sess live_rollout live_pid live_id active_res active_compact
      local live_run_res live_trc_1 live_trc_1_c live_off_1 live_trc_2 live_trc_2_c
      (exit 0) &
      dead_pid=$!
      wait "$dead_pid" || true
      mkdir -p -- "$AUDIT_DIR/active"
      printf '{"schema_version":1,"run_id":"20261202T150000Z_deadpid1","status":"running","started_at":"2026-12-02T15:00:00Z","wrapper_pid":%s,"child_pid":%s,"prompt_preview":"stale"}\n' "$dead_pid" "$dead_pid" >"$AUDIT_DIR/active/20261202T150000Z_deadpid1.json"
      printf '{"schema_version":1,"run_id":"%s","status":"running","started_at":"2026-12-02T14:00:00Z","wrapper_pid":%s,"child_pid":%s,"prompt_preview":"dup"}\n' "$RUN_ID_1" "$$" "$$" >"$AUDIT_DIR/active/${RUN_ID_1}.json"

      live_gate="$TMP_ROOT/live-gate-${label}"
      rm -f -- "$live_gate"
      live_sess="77777777-2222-3333-4444-555555555555"
      live_rollout="$FAKE_CODEX_HOME/sessions/$TODAY_PATH/rollout-2026-12-05T14-00-00-$live_sess.jsonl"
      printf '{"timestamp":"2026-12-05T14:00:01Z","type":"response_item","payload":{"type":"custom_tool_call","call_id":"lc-1","name":"exec","input":"LIVE_STEP_ONE"}}\n{"timestamp":"2026-12-05T14:00:02Z","type":"response_item","pay' >"$live_rollout"

      PATH="$FAKE_BIN:$PATH" TMPDIR="$RUN_TMP" CODEX_WORKER_CONFIG="" CODEX_WORKER_AUDIT_DIR="$AUDIT_DIR" \
        MOCK_CODEX_GATE_FILE="$live_gate" MOCK_CODEX_SESSION="$live_sess" MOCK_CODEX_MODEL="gpt-live-model" \
        MOCK_CODEX_EFFORT="high" MOCK_CODEX_OUTPUT="LIVE_FINAL_OUTPUT_OK" \
        bash "$WRAPPER" --cwd "$REPO_A" --scene backend --prompt "LIVE_PROMPT_BODY_${label}" >"$TMP_ROOT/live-out-${label}.txt" 2>&1 &
      live_pid=$!
      live_id=""
      for _ in $(seq 1 80); do
        active_res="$(http_body "$port" api/active || true)"
        if grep -Fq "LIVE_PROMPT_BODY_${label}" <<<"$active_res"; then
          live_id="$(sed -n 's/.*"run_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' <<<"$active_res" | head -n 1)"
          break
        fi
        sleep 0.05
      done
      active_compact="$(tr -d ' ' <<<"$active_res")"
      assert_contains "$active_res" "LIVE_PROMPT_BODY_${label}" "--serve ($label) /api/active lists live run_codex invocation"
      assert_not_contains "$active_res" "20261202T150000Z_deadpid1" "--serve ($label) /api/active filters stale dead-PID records"
      assert_contains "$active_compact" '"stale_count":1' "--serve ($label) /api/active reports stale_count without modifying disk"
      assert_not_contains "$active_res" "$RUN_ID_1" "--serve ($label) /api/active deduplicates runs already written to audit.jsonl"

      if [[ -n "$live_id" ]]; then
        live_run_res=""
        for _ in $(seq 1 40); do
          live_run_res="$(http_body "$port" "api/run?id=$live_id" || true)"
          if grep -Fq "$live_sess" <<<"$live_run_res"; then break; fi
          sleep 0.05
        done
        assert_contains "$(tr -d ' ' <<<"$live_run_res")" '"active":true' "--serve ($label) /api/run serves active run"
        assert_contains "$live_run_res" "LIVE_PROMPT_BODY_${label}" "--serve ($label) /api/run returns live prompt snapshot"
        assert_contains "$live_run_res" "LIVE_PROGRESS_MARKER_START" "--serve ($label) /api/run returns live raw.log tail"
        assert_contains "$live_run_res" "$live_sess" "--serve ($label) /api/run extracts live session_id from log header"
        assert_contains "$live_run_res" "gpt-live-model" "--serve ($label) /api/run extracts live model from log header"

        live_trc_1="$(http_body "$port" "api/trace?id=$live_id&offset=0")"
        live_trc_1_c="$(tr -d ' ' <<<"$live_trc_1")"
        assert_contains "$live_trc_1_c" '"active":true' "--serve ($label) /api/trace marks active run live"
        assert_contains "$live_trc_1" "LIVE_STEP_ONE" "--serve ($label) /api/trace streams completed JSONL line"
        live_off_1="$(sed -n 's/.*"offset":\([0-9][0-9]*\).*/\1/p' <<<"$live_trc_1_c" | head -n 1)"
        # Complete the partial trailing line and verify incremental read picks it up cleanly.
        printf 'load":{"type":"custom_tool_call_output","call_id":"lc-1","output":"LIVE_STEP_TWO"}}\n' >>"$live_rollout"
        live_trc_2="$(http_body "$port" "api/trace?id=$live_id&offset=${live_off_1:-0}")"
        live_trc_2_c="$(tr -d ' ' <<<"$live_trc_2")"
        assert_not_contains "$live_trc_2" "LIVE_STEP_ONE" "--serve ($label) /api/trace incremental offset skips already-read events"
        assert_contains "$live_trc_2" "LIVE_STEP_TWO" "--serve ($label) /api/trace resumes cleanly across partial trailing JSON line"
        assert_contains "$live_trc_2_c" '"unchanged":false' "--serve ($label) /api/trace reports changed when new line arrives"
      fi

      : >"$live_gate"
      wait "$live_pid" || true
      rm -f -- "$AUDIT_DIR/active/20261202T150000Z_deadpid1.json" "$AUDIT_DIR/active/${RUN_ID_1}.json" "$live_rollout"
      if [[ -n "$live_id" ]]; then
        assert_path_missing "$AUDIT_DIR/active/${live_id}.json" "run_codex.sh ($label) removes active manifest on exit"
        assert_path_missing "$AUDIT_DIR/active/${live_id}.prompt.txt" "run_codex.sh ($label) removes active prompt snapshot on exit"
        assert_path_missing "$AUDIT_DIR/active/${live_id}.log" "run_codex.sh ($label) removes active temp log on exit"
        assert_contains "$(http_body "$port" "api/run?id=$live_id")" "LIVE_FINAL_OUTPUT_OK" "--serve ($label) /api/run transitions to completed output.md"
        assert_not_contains "$(http_body "$port" api/active)" "$live_id" "--serve ($label) /api/active drops finished run"
      fi
      assert_eq "$(http_status "$port" api/meta GET "evil.example:$port")" "403" "--serve ($label) rejects foreign Host headers"
      assert_eq "$(http_status "$port" api/meta GET "127.0.0.1:$port" "evil.example:$port")" "403" "--serve ($label) rejects duplicate Host headers"
      assert_eq "$(http_status "$port" api/meta GET "127.0.0.1:$port" "127.0.0.1:$port")" "403" "--serve ($label) rejects two identical Host headers"
      head_bad="$(http_req "$port" api/meta HEAD "evil.example:$port")"
      assert_eq "$(head -n 1 <<<"$head_bad")" "403" "--serve ($label) HEAD rejects foreign Host headers"
      assert_eq "$(tail -n +4 <<<"$head_bad")" "" "--serve ($label) HEAD 403 sends an empty body"
      assert_eq "$(http_status "$port" api/meta POST)" "405" "--serve ($label) rejects non-GET methods"
      assert_eq "$(http_status "$port" nope)" "404" "--serve ($label) returns 404 for unknown paths"

      set +e
      if [[ -n "$path_prefix" ]]; then
        busy_out="$(PATH="$path_prefix:$PATH" bash "$entry_script" --dir "$AUDIT_DIR" --serve --no-open --port "$port" 2>&1)"
      else
        busy_out="$(bash "$entry_script" --dir "$AUDIT_DIR" --serve --no-open --port "$port" 2>&1)"
      fi
      rc_busy=$?
      set -e
      assert_eq "$rc_busy" "1" "--serve ($label) exits 1 when an explicit --port is busy"
      assert_contains "$busy_out" "unable to listen" "--serve ($label) busy-port error is clear"

      # --no-sessions disables rollout trace reads.
      local ns_port ns_pid ns_ready=0 ns_meta ns_trc
      ns_port="$(pick_free_port)"
      if [[ -n "$path_prefix" ]]; then
        CODEX_WORKER_CONFIG="" CODEX_HOME="$FAKE_CODEX_HOME" PATH="$path_prefix:$PATH" bash "$entry_script" --dir "$AUDIT_DIR" --serve --no-open --no-sessions --port "$ns_port" >"$TMP_ROOT/serve-nosess-${label}.log" 2>&1 &
      else
        CODEX_WORKER_CONFIG="" CODEX_HOME="$FAKE_CODEX_HOME" bash "$entry_script" --dir "$AUDIT_DIR" --serve --no-open --no-sessions --port "$ns_port" >"$TMP_ROOT/serve-nosess-${label}.log" 2>&1 &
      fi
      ns_pid=$!
      track_serve_pid "$ns_pid"
      for _ in $(seq 1 50); do
        if [[ "$(http_status "$ns_port" api/meta || true)" == "200" ]]; then ns_ready=1; break; fi
        sleep 0.1
      done
      assert_eq "$ns_ready" "1" "--serve --no-sessions ($label) starts cleanly"
      if [[ "$ns_ready" -eq 1 ]]; then
        ns_meta="$(http_body "$ns_port" api/meta | tr -d ' ')"
        assert_contains "$ns_meta" '"sessions_enabled":false' "--serve --no-sessions ($label) reports sessions_enabled=false"
        ns_trc="$(http_body "$ns_port" "api/trace?id=$RUN_ID_1" | tr -d ' ')"
        assert_contains "$ns_trc" '"enabled":false' "--serve --no-sessions ($label) /api/trace reports enabled=false"
        assert_contains "$ns_trc" '"reason":"disabled"' "--serve --no-sessions ($label) /api/trace reports reason=disabled"
        assert_not_contains "$ns_trc" "TRACE_CMD_OK" "--serve --no-sessions ($label) never reads rollout files"
        run_config_http_suite "$port" "$cfg_file" "$ns_port" "$label"
      fi
      stop_serve_pid "$ns_pid"
    fi

    stop_serve_pid "$pid"
    assert_contains "$(cat "$log_file")" "Codex audit dashboard: http://127.0.0.1:$port/" "--serve ($label) prints the dashboard URL"
    LAST_SERVE_PORT="$port"
  }

  LAST_SERVE_PORT=""
  if [[ -n "$TEST_PYTHON" ]]; then
    run_serve_suite "python3" "python3" "" "$AUDITOR"
    # Verify immediate restart on the same port succeeds despite TIME_WAIT on Unix.
    if [[ "$(uname -s 2>/dev/null || true)" == "Darwin" || "$(uname -s 2>/dev/null || true)" == "Linux" ]]; then
      REBIND_READY=0
      bash "$AUDITOR" --dir "$AUDIT_DIR" --serve --no-open --port "$LAST_SERVE_PORT" >"$TMP_ROOT/serve-rebind.log" 2>&1 &
      REBIND_PID=$!
      track_serve_pid "$REBIND_PID"
      for _ in $(seq 1 50); do
        if [[ "$(http_status "$LAST_SERVE_PORT" api/meta || true)" == "200" ]]; then
          REBIND_READY=1
          break
        fi
        sleep 0.1
      done
      stop_serve_pid "$REBIND_PID"
      assert_eq "$REBIND_READY" "1" "--serve (python3) immediately rebinds same port on Unix (SO_REUSEADDR)"
    fi
  fi

  if [[ -n "$TEST_NODE" ]]; then
    # Hide python3/python behind failing stubs to verify automatic fallback to node.
    STUB_PY_BIN="$TMP_ROOT/stub-py-bin"
    mkdir -p -- "$STUB_PY_BIN"
    for rt in python3 python; do
      printf '#!/usr/bin/env bash\nexit 127\n' >"$STUB_PY_BIN/$rt"
      chmod +x "$STUB_PY_BIN/$rt"
    done
    run_serve_suite "node-fallback" "node" "$STUB_PY_BIN" "$AUDITOR"

    # Node backend reads UTF-8 BOM-prefixed audit.jsonl cleanly.
    BOM_AUDIT="$TMP_ROOT/audit-bom"
    mkdir -p -- "$BOM_AUDIT/runs/2026-12/20261202T160000Z_bomrun01"
    printf 'BOM_PROMPT_OK\n' >"$BOM_AUDIT/runs/2026-12/20261202T160000Z_bomrun01/prompt.txt"
    printf '\357\273\277{"schema_version":1,"run_id":"20261202T160000Z_bomrun01","started_at":"2026-12-02T16:00:00Z","status":"ok","prompt_preview":"bom","prompt_file":"%s","out_file":"","log_file":""}\n' "$BOM_AUDIT/runs/2026-12/20261202T160000Z_bomrun01/prompt.txt" >"$BOM_AUDIT/audit.jsonl"
    BOM_PORT="$(pick_free_port)"
    PATH="$STUB_PY_BIN:$PATH" bash "$AUDITOR" --dir "$BOM_AUDIT" --serve --no-open --port "$BOM_PORT" >"$TMP_ROOT/serve-bom.log" 2>&1 &
    BOM_PID=$!
    track_serve_pid "$BOM_PID"
    BOM_READY=0
    for _ in $(seq 1 50); do
      if [[ "$(http_status "$BOM_PORT" api/meta || true)" == "200" ]]; then
        BOM_READY=1
        break
      fi
      sleep 0.2
    done
    assert_eq "$BOM_READY" "1" "--serve (node-fallback) starts on UTF-8 BOM ledger"
    if [[ "$BOM_READY" -eq 1 ]]; then
      BOM_RES="$(http_req "$BOM_PORT" "api/run?id=20261202T160000Z_bomrun01")"
      assert_eq "$(head -n 1 <<<"$BOM_RES")" "200" "--serve (node-fallback) /api/run finds first record in BOM ledger"
      assert_contains "$BOM_RES" "BOM_PROMPT_OK" "--serve (node-fallback) serves prompt from BOM ledger"
    fi
    stop_serve_pid "$BOM_PID"

    # POSIX directory ending in literal backslash must not expose sibling directory without backslash.
    if [[ "$(uname -s 2>/dev/null || true)" == "Darwin" || "$(uname -s 2>/dev/null || true)" == "Linux" ]]; then
      BS_SIB="$TMP_ROOT/bslogs"
      BS_DIR="$TMP_ROOT/bslogs\\"
      mkdir -p -- "$BS_SIB" "$BS_DIR"
      printf 'SIBLING_BACKSLASH_SECRET\n' >"$BS_SIB/secret.txt"
      printf '{"schema_version":1,"run_id":"20261202T160001Z_bslash01","started_at":"2026-12-02T16:00:01Z","status":"ok","prompt_preview":"bs","prompt_file":"%s","out_file":"","log_file":""}\n' "$BS_SIB/secret.txt" >"$BS_DIR/audit.jsonl"
      BS_PORT="$(pick_free_port)"
      PATH="$STUB_PY_BIN:$PATH" bash "$AUDITOR" --dir "$BS_DIR" --serve --no-open --port "$BS_PORT" >"$TMP_ROOT/serve-bs.log" 2>&1 &
      BS_PID=$!
      track_serve_pid "$BS_PID"
      BS_READY=0
      for _ in $(seq 1 50); do
        if [[ "$(http_status "$BS_PORT" api/meta || true)" == "200" ]]; then
          BS_READY=1
          break
        fi
        sleep 0.2
      done
      assert_eq "$BS_READY" "1" "--serve (node-fallback) starts on POSIX dir ending in backslash"
      if [[ "$BS_READY" -eq 1 ]]; then
        BS_RES="$(http_req "$BS_PORT" "api/run?id=20261202T160001Z_bslash01")"
        assert_not_contains "$BS_RES" "SIBLING_BACKSLASH_SECRET" "--serve (node-fallback) never strips POSIX trailing backslash"
      fi
      stop_serve_pid "$BS_PID"
    fi
  fi

  # File symlink resolution: /tmp/.../audit_codex -> .../scripts/audit_codex.sh finds audit_viewer.html.
  mkdir -p -- "$TMP_ROOT/link-bin"
  ln -s "$AUDITOR" "$TMP_ROOT/link-bin/audit_codex"
  if [[ -L "$TMP_ROOT/link-bin/audit_codex" ]]; then
    SYM_PORT="$(pick_free_port)"
    bash "$TMP_ROOT/link-bin/audit_codex" --dir "$AUDIT_DIR" --serve --no-open --port "$SYM_PORT" >"$TMP_ROOT/serve-sym.log" 2>&1 &
    SYM_PID=$!
    track_serve_pid "$SYM_PID"
    SYM_READY=0
    for _ in $(seq 1 50); do
      if [[ "$(http_status "$SYM_PORT" "" || true)" == "200" ]]; then
        SYM_READY=1
        break
      fi
      sleep 0.2
    done
    stop_serve_pid "$SYM_PID"
    assert_eq "$SYM_READY" "1" "--serve resolves audit_viewer.html through a symlinked script"
  fi

  # Single-instance reuse on default port 47815 (only when 47815 is currently unused).
  if is_port_free 47815; then
    bash "$AUDITOR" --dir "$AUDIT_DIR" --serve --no-open >"$TMP_ROOT/serve-reuse.log" 2>&1 &
    REUSE_PID=$!
    track_serve_pid "$REUSE_PID"
    REUSE_READY=0
    for _ in $(seq 1 50); do
      if [[ "$(http_status 47815 api/meta || true)" == "200" ]]; then
        REUSE_READY=1
        break
      fi
      sleep 0.2
    done
    assert_eq "$REUSE_READY" "1" "--serve starts on default port 47815 when free"
    if [[ "$REUSE_READY" -eq 1 ]]; then
      REUSE2_LOG="$TMP_ROOT/serve-reuse-second.log"
      bash "$AUDITOR" --dir "$AUDIT_DIR" --serve --no-open >"$REUSE2_LOG" 2>&1 &
      REUSE2_PID=$!
      track_serve_pid "$REUSE2_PID"
      REUSE2_EXITED=0
      for _ in $(seq 1 50); do
        if ! kill -0 "$REUSE2_PID" 2>/dev/null; then
          REUSE2_EXITED=1
          break
        fi
        sleep 0.1
      done
      if [[ "$REUSE2_EXITED" -eq 1 ]]; then
        set +e
        wait "$REUSE2_PID"
        RC_REUSE=$?
        set -e
        stop_serve_pid "$REUSE2_PID"
        REUSE_OUT="$(cat "$REUSE2_LOG")"
        assert_eq "$RC_REUSE" "0" "--serve reuses an existing instance for the same audit dir"
        assert_contains "$REUSE_OUT" "already running: http://127.0.0.1:47815/" "--serve reports existing dashboard URL"
      else
        stop_serve_pid "$REUSE2_PID"
        assert_eq "0" "1" "--serve second invocation timed out instead of reusing port 47815"
      fi
    fi
    stop_serve_pid "$REUSE_PID"
  fi

  # 15. Antigravity conversation title lookup (loopback ConversationService) and --label persistence.
  TITLE_AUDIT="$TMP_ROOT/audit-title-label"
  LS_PORT="$(pick_free_port)"
  LS_LOG="$TMP_ROOT/mock-ls-calls.log"
  : >"$LS_LOG"
  if [[ -n "$TEST_NODE" ]]; then
    "$TEST_NODE" -e '
      const fs = require("fs");
      const http = require("http");
      const port = Number(process.argv[1]);
      const logFile = process.argv[2];
      const counts = new Map();
      const server = http.createServer((req, res) => {
        if (req.method !== "POST" || req.url !== "/product.v1.ConversationService/GetConversation") {
          res.writeHead(404); res.end("{}"); return;
        }
        const token = req.headers["x-antigravity-csrf-token"] || "";
        const proto = req.headers["connect-protocol-version"] || "";
        let body = "";
        req.on("data", (c) => { body += c; });
        req.on("end", () => {
          let cid = "";
          try { cid = JSON.parse(body).conversationId || ""; } catch {}
          const n = (counts.get(cid) || 0) + 1;
          counts.set(cid, n);
          fs.appendFileSync(logFile, `${cid}|${token}|${proto}|${n}\n`);
          if (token !== "test-csrf-secret") {
            res.writeHead(403, { "Content-Type": "application/json" });
            res.end(JSON.stringify({ code: "permission_denied" }));
            return;
          }
          res.writeHead(200, { "Content-Type": "application/json" });
          if (cid === "conv-immediate-1111") {
            res.end(JSON.stringify({
              id: cid,
              annotations: { title: "Billing API Refactor" },
              state: { summary: "Fallback prompt summary" }
            }));
          } else if (cid === "conv-upgrade-2222") {
            if (n === 1) {
              res.end(JSON.stringify({
                id: cid,
                annotations: { title: "" },
                state: { summary: "First turn raw prompt summary" }
              }));
            } else {
              res.end(JSON.stringify({
                id: cid,
                annotations: { title: "Final Upgraded Title" },
                state: { summary: "First turn raw prompt summary" }
              }));
            }
          } else {
            res.writeHead(404, { "Content-Type": "application/json" });
            res.end(JSON.stringify({ code: "not_found" }));
          }
        });
      });
      server.listen(port, "127.0.0.1", () => console.log("READY"));
    ' "$LS_PORT" "$LS_LOG" >"$TMP_ROOT/mock-ls.out" 2>&1 &
  else
    "$TEST_PYTHON" -I -u -c '
import http.server, json, sys
port = int(sys.argv[1])
log_file = sys.argv[2]
counts = {}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_POST(self):
        if self.path != "/product.v1.ConversationService/GetConversation":
            self.send_response(404); self.end_headers(); return
        nbytes = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(nbytes).decode("utf-8", "replace")
        token = self.headers.get("x-antigravity-csrf-token", "")
        proto = self.headers.get("Connect-Protocol-Version", "")
        try: cid = json.loads(body).get("conversationId", "")
        except Exception: cid = ""
        n = counts.get(cid, 0) + 1
        counts[cid] = n
        with open(log_file, "a", encoding="utf-8") as f:
            f.write(f"{cid}|{token}|{proto}|{n}\n")
        if token != "test-csrf-secret":
            self.send_response(403); self.end_headers(); return
        if cid == "conv-immediate-1111":
            payload = {"id": cid, "annotations": {"title": "Billing API Refactor"}, "state": {"summary": "Fallback prompt summary"}}
        elif cid == "conv-upgrade-2222":
            title = "" if n == 1 else "Final Upgraded Title"
            payload = {"id": cid, "annotations": {"title": title}, "state": {"summary": "First turn raw prompt summary"}}
        else:
            self.send_response(404); self.end_headers(); return
        raw = json.dumps(payload).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)
srv = http.server.HTTPServer(("127.0.0.1", port), H)
print("READY", flush=True)
srv.serve_forever()
' "$LS_PORT" "$LS_LOG" >"$TMP_ROOT/mock-ls.out" 2>&1 &
  fi
  LS_PID=$!
  track_serve_pid "$LS_PID"
  LS_READY=0
  for _ in $(seq 1 50); do
    if grep -q "READY" "$TMP_ROOT/mock-ls.out" 2>/dev/null; then
      LS_READY=1
      break
    fi
    sleep 0.1
  done
  assert_eq "$LS_READY" "1" "mock ConversationService starts on loopback"

  if [[ "$LS_READY" -eq 1 ]]; then
    # 15a. Official annotations.title fetched at start (no redundant second call on finish) + CJK --label
    TITLE_OUT_1="$(
      PATH="$FAKE_BIN:$PATH" TMPDIR="$RUN_TMP" \
      CODEX_WORKER_CONFIG="" CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$TITLE_AUDIT" \
      ANTIGRAVITY_AGENT="1" ANTIGRAVITY_CONVERSATION_ID="conv-immediate-1111" \
      ANTIGRAVITY_LS_ADDRESS="127.0.0.1:$LS_PORT" ANTIGRAVITY_CSRF_TOKEN="test-csrf-secret" \
      bash "$WRAPPER" --scene backend --label $'Backend:\n  账单服务重构' --cwd "$REPO_A" --prompt "Refactor billing"
    )"
    TITLE_RUN_1="$(grep -m1 '^run_id:' <<<"$TITLE_OUT_1" | sed 's/^run_id:[[:space:]]*//')"
    assert_contains "$TITLE_OUT_1" "label: Backend: 账单服务重构" "wrapper report prints sanitized UTF-8 label"
    TITLE_LINE_1="$(grep -F "\"run_id\":\"$TITLE_RUN_1\"" "$TITLE_AUDIT/audit.jsonl")"
    assert_contains "$TITLE_LINE_1" '"antigravity_conversation_title":"Billing API Refactor"' "audit.jsonl stores official annotations.title"
    assert_contains "$TITLE_LINE_1" '"label":"Backend: 账单服务重构"' "audit.jsonl stores sanitized --label"
    IMM_CALLS="$(grep -c '^conv-immediate-1111|test-csrf-secret|1|' "$LS_LOG" || true)"
    assert_eq "$IMM_CALLS" "1" "ConversationService is only queried once when start already got official title"

    # 15b. First-turn upgrade: start sees fallback state.summary in active/*.json, finish upgrades to annotations.title
    UPGRADE_GATE="$TMP_ROOT/upgrade.gate"
    UPGRADE_OUT_FILE="$TMP_ROOT/upgrade.out"
    (
      PATH="$FAKE_BIN:$PATH" TMPDIR="$RUN_TMP" \
      CODEX_WORKER_CONFIG="" CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$TITLE_AUDIT" \
      ANTIGRAVITY_AGENT="1" ANTIGRAVITY_CONVERSATION_ID="conv-upgrade-2222" \
      ANTIGRAVITY_LS_ADDRESS="127.0.0.1:$LS_PORT" ANTIGRAVITY_CSRF_TOKEN="test-csrf-secret" \
      MOCK_CODEX_GATE_FILE="$UPGRADE_GATE" \
      bash "$WRAPPER" --scene plan --label "Plan: title upgrade check" --cwd "$REPO_A" --prompt "First turn prompt" \
        >"$UPGRADE_OUT_FILE" 2>&1
    ) &
    UPGRADE_WRAP_PID=$!
    ACTIVE_SEEN=""
    for _ in $(seq 1 80); do
      for f in "$TITLE_AUDIT/active"/*.json; do
        [[ -f "$f" ]] || continue
        ACTIVE_SEEN="$(cat "$f" 2>/dev/null || true)"
        [[ -n "$ACTIVE_SEEN" ]] && break
      done
      [[ -n "$ACTIVE_SEEN" ]] && break
      sleep 0.05
    done
    : >"$UPGRADE_GATE"
    wait "$UPGRADE_WRAP_PID"
    UPGRADE_OUT="$(cat "$UPGRADE_OUT_FILE")"
    UPGRADE_RUN_ID="$(grep -m1 '^run_id:' <<<"$UPGRADE_OUT" | sed 's/^run_id:[[:space:]]*//')"
    assert_contains "$ACTIVE_SEEN" '"antigravity_conversation_title":"First turn raw prompt summary"' "active record captures fallback state.summary at start"
    assert_contains "$ACTIVE_SEEN" '"label":"Plan: title upgrade check"' "active record captures --label at start"
    UPGRADE_LINE="$(grep -F "\"run_id\":\"$UPGRADE_RUN_ID\"" "$TITLE_AUDIT/audit.jsonl")"
    assert_contains "$UPGRADE_LINE" '"antigravity_conversation_title":"Final Upgraded Title"' "final audit.jsonl upgrades fallback summary to official annotations.title"
    UPG_CALLS="$(grep -c '^conv-upgrade-2222|test-csrf-secret|1|' "$LS_LOG" || true)"
    assert_eq "$UPG_CALLS" "2" "ConversationService retries once on exit when start only saw fallback summary"

    # 15c. audit_codex --show and --grep surface agy_title and label
    SHOW_UPG="$(bash "$AUDITOR" --dir "$TITLE_AUDIT" --show "$UPGRADE_RUN_ID")"
    assert_contains "$SHOW_UPG" "agy_title      : Final Upgraded Title" "--show prints Antigravity conversation title"
    assert_contains "$SHOW_UPG" "label          : Plan: title upgrade check" "--show prints task label"
    GREP_BY_TITLE="$(bash "$AUDITOR" --dir "$TITLE_AUDIT" --recent 10 --grep "Final Upgraded Title" --json)"
    assert_contains "$GREP_BY_TITLE" "\"run_id\":\"$UPGRADE_RUN_ID\"" "--grep matches antigravity_conversation_title"
    GREP_BY_LABEL="$(bash "$AUDITOR" --dir "$TITLE_AUDIT" --recent 10 --grep "账单服务重构" --json)"
    assert_contains "$GREP_BY_LABEL" "\"run_id\":\"$TITLE_RUN_1\"" "--grep matches --label"

    # 15d. Security loopback guard rejects non-loopback ANTIGRAVITY_LS_ADDRESS fail-open; Claude Code skips AGY lookup
    NONLOOP_OUT="$(
      PATH="$FAKE_BIN:$PATH" TMPDIR="$RUN_TMP" \
      CODEX_WORKER_CONFIG="" CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$TITLE_AUDIT" \
      ANTIGRAVITY_AGENT="1" ANTIGRAVITY_CONVERSATION_ID="conv-remote-3333" \
      ANTIGRAVITY_LS_ADDRESS="example.com:80" ANTIGRAVITY_CSRF_TOKEN="never-leak-token" \
      bash "$WRAPPER" --scene backend --cwd "$REPO_A" --prompt "Loopback guard"
    )"
    NONLOOP_RUN_ID="$(grep -m1 '^run_id:' <<<"$NONLOOP_OUT" | sed 's/^run_id:[[:space:]]*//')"
    NONLOOP_LINE="$(grep -F "\"run_id\":\"$NONLOOP_RUN_ID\"" "$TITLE_AUDIT/audit.jsonl")"
    assert_contains "$NONLOOP_LINE" '"antigravity_conversation_title":""' "non-loopback ANTIGRAVITY_LS_ADDRESS is rejected fail-open"

    CC_LABEL_OUT="$(
      PATH="$FAKE_BIN:$PATH" TMPDIR="$RUN_TMP" \
      CODEX_WORKER_CONFIG="" CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$TITLE_AUDIT" \
      CLAUDECODE="1" CLAUDE_CODE_SESSION_ID="cc-label-sess-1" \
      bash "$WRAPPER" --scene review.l1 --label "Review: auth guard" --cwd "$REPO_A" --prompt "Claude Code label"
    )"
    CC_LABEL_RUN_ID="$(grep -m1 '^run_id:' <<<"$CC_LABEL_OUT" | sed 's/^run_id:[[:space:]]*//')"
    CC_LABEL_LINE="$(grep -F "\"run_id\":\"$CC_LABEL_RUN_ID\"" "$TITLE_AUDIT/audit.jsonl")"
    assert_contains "$CC_LABEL_LINE" '"caller":"claude-code"' "Claude Code run keeps claude-code caller"
    assert_contains "$CC_LABEL_LINE" '"label":"Review: auth guard"' "Claude Code run records --label"
    assert_contains "$CC_LABEL_LINE" '"antigravity_conversation_title":""' "Claude Code run leaves antigravity_conversation_title empty"
  fi
  stop_serve_pid "$LS_PID"

  # 16. Claude Code session title capture (ai-title, custom-title precedence, mid-run append, sanitization, symlink guard, --show, --grep, --recent --json)
  CC_TITLE_AUDIT="$TMP_ROOT/audit-cc-title"
  CC_CFG="$TMP_ROOT/claude-cfg"
  CC_PROJ_A="$CC_CFG/projects/project-alpha"
  CC_PROJ_B="$CC_CFG/projects/project-beta"
  mkdir -p -- "$CC_PROJ_A" "$CC_PROJ_B"

  # 16a. Transcript with only ai-title: captured in both active record and final ledger
  CC_SID_AI="11111111-1111-4111-8111-111111111111"
  printf '{"type":"user","message":"hello"}\n{"type":"ai-title","aiTitle":"Auto Generated Claude Title","sessionId":"%s"}\n' "$CC_SID_AI" \
    >"$CC_PROJ_A/${CC_SID_AI}.jsonl"
  CC_AI_GATE="$TMP_ROOT/cc-ai.gate"
  CC_AI_OUT_FILE="$TMP_ROOT/cc-ai.out"
  (
    PATH="$FAKE_BIN:$PATH" TMPDIR="$RUN_TMP" \
    CODEX_WORKER_CONFIG="" CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$CC_TITLE_AUDIT" \
    CLAUDECODE="1" CLAUDE_CODE_SESSION_ID="$CC_SID_AI" CLAUDE_CONFIG_DIR="$CC_CFG" \
    MOCK_CODEX_GATE_FILE="$CC_AI_GATE" \
    bash "$WRAPPER" --scene plan --cwd "$REPO_A" --prompt "Claude AI title" \
      >"$CC_AI_OUT_FILE" 2>&1
  ) &
  CC_AI_PID=$!
  CC_ACTIVE_AI=""
  for _ in $(seq 1 80); do
    for f in "$CC_TITLE_AUDIT/active"/*.json; do
      [[ -f "$f" ]] || continue
      CC_ACTIVE_AI="$(cat "$f" 2>/dev/null || true)"
      [[ -n "$CC_ACTIVE_AI" ]] && break
    done
    [[ -n "$CC_ACTIVE_AI" ]] && break
    sleep 0.05
  done
  : >"$CC_AI_GATE"
  wait "$CC_AI_PID"
  CC_AI_OUT="$(cat "$CC_AI_OUT_FILE")"
  CC_AI_RUN="$(grep -m1 '^run_id:' <<<"$CC_AI_OUT" | sed 's/^run_id:[[:space:]]*//')"
  assert_contains "$CC_ACTIVE_AI" '"claude_session_title":"Auto Generated Claude Title"' "active record captures Claude ai-title at start"
  CC_AI_LINE="$(grep -F "\"run_id\":\"$CC_AI_RUN\"" "$CC_TITLE_AUDIT/audit.jsonl")"
  assert_contains "$CC_AI_LINE" '"claude_session_title":"Auto Generated Claude Title"' "ledger record captures Claude ai-title"

  # 16b. custom-title wins over ai-title; mismatched sessionId is ignored; malformed lines are skipped
  CC_SID_CUST="22222222-2222-4222-8222-222222222222"
  cat >"$CC_PROJ_A/${CC_SID_CUST}.jsonl" <<EOF
{not valid json at all
{"type":"ai-title","aiTitle":"Initial AI Title","sessionId":"$CC_SID_CUST"}
{"type":"custom-title","customTitle":"Renamed User Title","sessionId":"$CC_SID_CUST"}
{"type":"custom-title","customTitle":"Other Session Title","sessionId":"99999999-9999-4999-8999-999999999999"}
{"type":"ai-title","aiTitle":"Later AI Title","sessionId":"$CC_SID_CUST"}
EOF
  CC_CUST_OUT="$(
    PATH="$FAKE_BIN:$PATH" TMPDIR="$RUN_TMP" \
    CODEX_WORKER_CONFIG="" CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$CC_TITLE_AUDIT" \
    CLAUDECODE="1" CLAUDE_CODE_SESSION_ID="$CC_SID_CUST" CLAUDE_CONFIG_DIR="$CC_CFG" \
    bash "$WRAPPER" --scene backend --cwd "$REPO_A" --prompt "Claude custom title"
  )"
  CC_CUST_RUN="$(grep -m1 '^run_id:' <<<"$CC_CUST_OUT" | sed 's/^run_id:[[:space:]]*//')"
  CC_CUST_LINE="$(grep -F "\"run_id\":\"$CC_CUST_RUN\"" "$CC_TITLE_AUDIT/audit.jsonl")"
  assert_contains "$CC_CUST_LINE" '"claude_session_title":"Renamed User Title"' "custom-title wins over ai-title and ignores mismatched sessionId"

  # 16c. Title appended between start and finish is captured on ledger write
  CC_SID_LATE="33333333-3333-4333-8333-333333333333"
  printf '{"type":"user","message":"first turn"}\n' >"$CC_PROJ_A/${CC_SID_LATE}.jsonl"
  CC_LATE_GATE="$TMP_ROOT/cc-late.gate"
  CC_LATE_OUT_FILE="$TMP_ROOT/cc-late.out"
  (
    PATH="$FAKE_BIN:$PATH" TMPDIR="$RUN_TMP" \
    CODEX_WORKER_CONFIG="" CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$CC_TITLE_AUDIT" \
    CLAUDECODE="1" CLAUDE_CODE_SESSION_ID="$CC_SID_LATE" CLAUDE_CONFIG_DIR="$CC_CFG" \
    MOCK_CODEX_GATE_FILE="$CC_LATE_GATE" \
    bash "$WRAPPER" --scene review.l1 --cwd "$REPO_A" --prompt "Claude late title" \
      >"$CC_LATE_OUT_FILE" 2>&1
  ) &
  CC_LATE_PID=$!
  CC_ACTIVE_LATE=""
  for _ in $(seq 1 80); do
    for f in "$CC_TITLE_AUDIT/active"/*.json; do
      [[ -f "$f" ]] || continue
      CC_ACTIVE_LATE="$(cat "$f" 2>/dev/null || true)"
      [[ -n "$CC_ACTIVE_LATE" ]] && break
    done
    [[ -n "$CC_ACTIVE_LATE" ]] && break
    sleep 0.05
  done
  printf '{"type":"ai-title","aiTitle":"Late Generated Title","sessionId":"%s"}\n' "$CC_SID_LATE" \
    >>"$CC_PROJ_A/${CC_SID_LATE}.jsonl"
  : >"$CC_LATE_GATE"
  wait "$CC_LATE_PID"
  CC_LATE_OUT="$(cat "$CC_LATE_OUT_FILE")"
  CC_LATE_RUN="$(grep -m1 '^run_id:' <<<"$CC_LATE_OUT" | sed 's/^run_id:[[:space:]]*//')"
  assert_contains "$CC_ACTIVE_LATE" '"claude_session_title":""' "active record has empty title before transcript title is written"
  CC_LATE_LINE="$(grep -F "\"run_id\":\"$CC_LATE_RUN\"" "$CC_TITLE_AUDIT/audit.jsonl")"
  assert_contains "$CC_LATE_LINE" '"claude_session_title":"Late Generated Title"' "final ledger picks up title appended during run"

  # 16d. Non-UUID id, missing file, control chars / >120 chars sanitization, and symlink escape guard
  CC_SID_BAD="not-a-uuid"
  printf '{"type":"ai-title","aiTitle":"Should Not Read","sessionId":"not-a-uuid"}\n' >"$CC_PROJ_A/${CC_SID_BAD}.jsonl"
  CC_BAD_OUT="$(
    PATH="$FAKE_BIN:$PATH" TMPDIR="$RUN_TMP" \
    CODEX_WORKER_CONFIG="" CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$CC_TITLE_AUDIT" \
    CLAUDECODE="1" CLAUDE_CODE_SESSION_ID="$CC_SID_BAD" CLAUDE_CONFIG_DIR="$CC_CFG" \
    bash "$WRAPPER" --scene review.l1 --cwd "$REPO_A" --prompt "Non-UUID session"
  )"
  CC_BAD_RUN="$(grep -m1 '^run_id:' <<<"$CC_BAD_OUT" | sed 's/^run_id:[[:space:]]*//')"
  CC_BAD_LINE="$(grep -F "\"run_id\":\"$CC_BAD_RUN\"" "$CC_TITLE_AUDIT/audit.jsonl")"
  assert_contains "$CC_BAD_LINE" '"claude_session_title":""' "non-UUID CLAUDE_CODE_SESSION_ID skips lookup"

  CC_SID_MISS="44444444-4444-4444-8444-444444444444"
  CC_MISS_OUT="$(
    PATH="$FAKE_BIN:$PATH" TMPDIR="$RUN_TMP" \
    CODEX_WORKER_CONFIG="" CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$CC_TITLE_AUDIT" \
    CLAUDECODE="1" CLAUDE_CODE_SESSION_ID="$CC_SID_MISS" CLAUDE_CONFIG_DIR="$CC_CFG" \
    bash "$WRAPPER" --scene review.l1 --cwd "$REPO_A" --prompt "Missing transcript"
  )"
  CC_MISS_RUN="$(grep -m1 '^run_id:' <<<"$CC_MISS_OUT" | sed 's/^run_id:[[:space:]]*//')"
  CC_MISS_LINE="$(grep -F "\"run_id\":\"$CC_MISS_RUN\"" "$CC_TITLE_AUDIT/audit.jsonl")"
  assert_contains "$CC_MISS_LINE" '"claude_session_title":""' "missing transcript fails open with empty title"

  CC_SID_LONG="55555555-5555-4555-8555-555555555555"
  LONG_RAW="Line1\n\tLine2 $(printf 'x%.0s' $(seq 1 140))"
  printf '{"type":"custom-title","customTitle":"%s","sessionId":"%s"}\n' "$LONG_RAW" "$CC_SID_LONG" \
    >"$CC_PROJ_A/${CC_SID_LONG}.jsonl"
  CC_LONG_OUT="$(
    PATH="$FAKE_BIN:$PATH" TMPDIR="$RUN_TMP" \
    CODEX_WORKER_CONFIG="" CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$CC_TITLE_AUDIT" \
    CLAUDECODE="1" CLAUDE_CODE_SESSION_ID="$CC_SID_LONG" CLAUDE_CONFIG_DIR="$CC_CFG" \
    bash "$WRAPPER" --scene review.l1 --cwd "$REPO_A" --prompt "Long control title"
  )"
  CC_LONG_RUN="$(grep -m1 '^run_id:' <<<"$CC_LONG_OUT" | sed 's/^run_id:[[:space:]]*//')"
  CC_LONG_LINE="$(grep -F "\"run_id\":\"$CC_LONG_RUN\"" "$CC_TITLE_AUDIT/audit.jsonl")"
  assert_contains "$CC_LONG_LINE" '"claude_session_title":"Line1 Line2 ' "control chars in claude_session_title are collapsed to single line"
  assert_contains "$CC_LONG_LINE" '..."' "overlong claude_session_title is truncated to 120 chars with ellipsis"

  CC_SID_SYM="66666666-6666-4666-8666-666666666666"
  CC_OUTSIDE="$TMP_ROOT/outside-transcript.jsonl"
  printf '{"type":"ai-title","aiTitle":"Escaped Symlink Title","sessionId":"%s"}\n' "$CC_SID_SYM" >"$CC_OUTSIDE"
  ln -s "$CC_OUTSIDE" "$CC_PROJ_B/${CC_SID_SYM}.jsonl"
  if [[ -L "$CC_PROJ_B/${CC_SID_SYM}.jsonl" ]]; then
    CC_SYM_OUT="$(
      PATH="$FAKE_BIN:$PATH" TMPDIR="$RUN_TMP" \
      CODEX_WORKER_CONFIG="" CODEX_WORKER_AUDIT="full" CODEX_WORKER_AUDIT_DIR="$CC_TITLE_AUDIT" \
      CLAUDECODE="1" CLAUDE_CODE_SESSION_ID="$CC_SID_SYM" CLAUDE_CONFIG_DIR="$CC_CFG" \
      bash "$WRAPPER" --scene review.l1 --cwd "$REPO_A" --prompt "Symlink outside projects"
    )"
    CC_SYM_RUN="$(grep -m1 '^run_id:' <<<"$CC_SYM_OUT" | sed 's/^run_id:[[:space:]]*//')"
    CC_SYM_LINE="$(grep -F "\"run_id\":\"$CC_SYM_RUN\"" "$CC_TITLE_AUDIT/audit.jsonl")"
    assert_contains "$CC_SYM_LINE" '"claude_session_title":""' "symlink pointing outside projects/ is skipped"
  fi

  # 16e. --show prints cc_title, --grep matches it, --recent --json passes it through
  SHOW_CC_CUST="$(bash "$AUDITOR" --dir "$CC_TITLE_AUDIT" --show "$CC_CUST_RUN")"
  assert_contains "$SHOW_CC_CUST" "cc_title       : Renamed User Title" "--show prints cc_title"
  GREP_CC_TITLE="$(bash "$AUDITOR" --dir "$CC_TITLE_AUDIT" --recent 10 --grep "renamed user title" --json)"
  assert_contains "$GREP_CC_TITLE" "\"run_id\":\"$CC_CUST_RUN\"" "--grep matches claude_session_title case-insensitively"
  assert_contains "$GREP_CC_TITLE" '"claude_session_title":"Renamed User Title"' "--recent --json preserves claude_session_title"
else
  echo "SKIP: --serve tests (neither python3 nor node available)"
fi

echo "Passed: $PASS, Failed: $FAIL"
if [[ "$FAIL" -ne 0 ]]; then
  exit 1
fi
