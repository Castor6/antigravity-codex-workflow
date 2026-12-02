#!/usr/bin/env bash
set -euo pipefail

if [[ "${CODEX_WORKER_ACTIVE:-0}" == "1" ]]; then
  echo "error: nested run_codex.sh invocation is not allowed (CODEX_WORKER_ACTIVE=1)" >&2
  exit 2
fi

MODE="exec"
SCENE=""
CWD=""
CWD_SET=0
MODEL=""
MODEL_CLI_SET=0
EFFORT=""
EFFORT_CLI_SET=0
SANDBOX="workspace-write"
SANDBOX_SET=0
WORKTREE=0
SKIP_GIT_CHECK=1
SESSION_ID=""
REVIEW_SELECTOR=()
OUT_FILE=""
OUT_USER_SET=0
LOG_FILE=""
PROMPT=""
PROMPT_SET=0
ADD_DIRS=()
CLEANUP_FILES=()
CHILD_PID=""
CHILD_ISOLATED=0
LAUNCHING=0
PENDING_SIGNAL=""
LOG_READY=0
TERMINATING=0

cleanup() {
  if [[ ${#CLEANUP_FILES[@]} -gt 0 ]]; then
    rm -f -- "${CLEANUP_FILES[@]}"
  fi
}

emit_report() {
  local status_label="$1"
  local exit_code="$2"
  local extracted_session=""
  local extracted_workdir=""
  local tokens_used=""
  local report_cwd="${CWD:-$(pwd -P)}"
  local git_dirty=""

  if [[ "$LOG_READY" -eq 1 && -f "$LOG_FILE" ]]; then
    extracted_session="$(grep -m1 '^session id:' "$LOG_FILE" | sed 's/^session id:[[:space:]]*//' || true)"
    extracted_workdir="$(grep -m1 '^workdir:' "$LOG_FILE" | sed 's/^workdir:[[:space:]]*//' || true)"
    tokens_used="$(awk '
      prev == "tokens used" && $0 ~ /^[[:space:]]*[0-9][0-9,]*[[:space:]]*$/ {
        gsub(/[[:space:]]/, "", $0)
        last = $0
      }
      { prev = $0 }
      END { if (last != "") print last }
    ' "$LOG_FILE" || true)"
  fi

  if [[ -n "$extracted_workdir" ]]; then
    report_cwd="$extracted_workdir"
  elif [[ "$MODE" == "resume" && "$CWD_SET" -eq 0 ]]; then
    report_cwd="(session default)"
  fi

  echo "status: $status_label (exit $exit_code)"
  echo "mode: $MODE"
  [[ -n "$SCENE" ]] && echo "scene: $SCENE"
  echo "cwd: $report_cwd"
  [[ -n "$extracted_session" ]] && echo "session_id: $extracted_session"
  [[ -n "$tokens_used" ]] && echo "tokens_used: $tokens_used"
  [[ -n "$LOG_FILE" ]] && echo "log_file: $LOG_FILE"
  [[ -n "$OUT_FILE" ]] && echo "out_file: $OUT_FILE"

  if [[ "$exit_code" -ne 0 && -d "$report_cwd" ]] && command -v git >/dev/null 2>&1; then
    git_dirty="$(git -C "$report_cwd" status --short 2>/dev/null | head -n 20 || true)"
    if [[ -n "$git_dirty" ]]; then
      echo "--- WORKTREE CHANGES ---"
      printf '%s\n' "$git_dirty"
    fi
  fi

  echo "--- FINAL REPORT ---"
  if [[ -n "${RUN_OUT_FILE:-}" && -s "$RUN_OUT_FILE" ]]; then
    cat -- "$RUN_OUT_FILE"
  elif [[ "$LOG_READY" -eq 1 && -f "$LOG_FILE" ]]; then
    echo "(no -o final message written; tail of raw log:)"
    tail -n 40 -- "$LOG_FILE"
  else
    echo "(interrupted before Codex started)"
  fi

  if [[ "$exit_code" -ne 0 && "$LOG_READY" -eq 1 && -f "$LOG_FILE" ]]; then
    echo "--- ERROR LOG TAIL ---"
    tail -n 40 -- "$LOG_FILE"
  fi
}

live_child_pids() {
  local tracked="$1"
  local processes pid
  if [[ "$CHILD_ISOLATED" -eq 1 && -z "$tracked" ]] && ! kill -0 "$CHILD_PID" 2>/dev/null &&
     ! kill -0 -- "-$CHILD_PID" 2>/dev/null; then
    return
  fi
  if ! processes="$(ps -A -o pid= -o ppid= -o pgid= -o stat= 2>/dev/null)"; then
    # Some sandboxes block ps. Keep polling the group or the known positive PIDs.
    if [[ "$CHILD_ISOLATED" -eq 1 ]]; then
      printf '%s\n' "$CHILD_PID"
    else
      for pid in ${tracked:-$CHILD_PID}; do
        if kill -0 "$pid" 2>/dev/null; then printf '%s\n' "$pid"; fi
      done
    fi
    return
  fi
  # Zombies can remain in the process table until their parent reaps them. They cannot write.
  awk \
    -v leader="$CHILD_PID" -v isolated="$CHILD_ISOLATED" -v tracked="${tracked//$'\n'/ }" '
    BEGIN {
      tree[leader] = 1
      count = split(tracked, previous)
      for (i = 1; i <= count; i++) tree[previous[i]] = 1
    }
    {
      parent[$1] = $2
      pgid[$1] = $3
      if ($4 !~ /^Z/) live[$1] = 1
      if (isolated && $3 == leader) tree[$1] = 1
    }
    END {
      # Follow PPIDs (catches descendants that called setsid() into a new session)
      # and keep previously seen descendants even if they were reparented.
      do {
        added = 0
        for (pid in parent) {
          if (!(pid in tree) && parent[pid] in tree) {
            tree[pid] = 1
            added = 1
          }
        }
      } while (added)
      for (pid in tree) if (pid in live) print pid
    }' <<< "$processes"
}

signal_child_tree() {
  local signal="$1"
  local pids="$2"
  local pid
  if [[ "$CHILD_ISOLATED" -eq 1 ]]; then
    # A signal can arrive before setsid() creates the group. Signal the direct child then.
    if ! kill -"$signal" -- "-$CHILD_PID" 2>/dev/null || [[ "$signal" == KILL ]]; then
      kill -"$signal" "$CHILD_PID" 2>/dev/null || true
    fi
  fi
  for pid in $pids; do
    kill -"$signal" "$pid" 2>/dev/null || true
  done
}

terminate_child() {
  local sig="$1"
  [[ "$TERMINATING" -eq 1 ]] && return
  if [[ "$LAUNCHING" -eq 1 ]]; then
    [[ -n "$PENDING_SIGNAL" ]] || PENDING_SIGNAL="$sig"
    return
  fi
  TERMINATING=1
  local exit_code=143
  local live_pids="" grace_pid kill_tries=0
  [[ "$sig" == "INT" ]] && exit_code=130
  if [[ -n "$CHILD_PID" ]]; then
    live_pids="$(live_child_pids "")"
    signal_child_tree TERM "$live_pids"
    sleep "$TERM_GRACE_SECONDS" &
    grace_pid=$!
    live_pids="$(live_child_pids "$live_pids")"
    while [[ -n "$live_pids" ]] && kill -0 "$grace_pid" 2>/dev/null; do
      sleep 0.05
      live_pids="$(live_child_pids "$live_pids")"
    done
    kill -TERM "$grace_pid" 2>/dev/null || true
    wait "$grace_pid" 2>/dev/null || true
    while [[ -n "$live_pids" && "$kill_tries" -lt 40 ]]; do
      signal_child_tree KILL "$live_pids"
      sleep 0.05
      live_pids="$(live_child_pids "$live_pids")"
      kill_tries=$((kill_tries + 1))
    done
    wait "$CHILD_PID" 2>/dev/null || true
    CHILD_PID=""
  fi
  emit_report "interrupted (SIG$sig)" "$exit_code"
  cleanup
  exit "$exit_code"
}

trap cleanup EXIT
trap 'terminate_child TERM' TERM
trap 'terminate_child INT' INT

usage() {
  cat <<'EOF'
Usage: run_codex.sh [OPTIONS]

Zero-noise wrapper around `codex exec` that isolates MCP/hook logs to a file,
extracts session_id and token usage, and prints only the clean final report (-o).

Options:
  --mode <exec|resume|review>   Execution mode (default: exec)
  --scene <name>                Optional workflow scene for config.toml lookup and default effort:
                                plan | backend | review.l1 | review.l2 | review.l3 | imagegen
  --cwd <dir>                   Working directory (default: current directory;
                                in resume mode, omit to keep the session's original cwd)
  --model <name>                Optional model override (overrides ~/.codex-worker/config.toml,
                                $CODEX_WORKER_MODEL, and ~/.codex/config.toml; in review mode
                                also overrides review_model)
  --effort <level>              Reasoning effort: low | medium | high | xhigh | max | ultra
                                (overrides ~/.codex-worker/config.toml, $CODEX_WORKER_EFFORT,
                                and built-in scene defaults)
  --sandbox <mode>              exec / resume: read-only | workspace-write | danger-full-access
                                (review mode always enforces read-only)
  --worktree                    exec only: run in a new managed Git worktree
  --add-dir <dir>               exec only: extra writable directory (repeatable)
  --session <id>                resume only (required): session UUID to resume
  --review-flag <flag>          review only (mutually exclusive with --prompt/stdin):
                                --uncommitted | --base <branch> | --commit <sha>
  --out <file>                  Save final message to this file (default: temp file)
  --log <file>                  Save full raw output to this file (default: temp file)
  --prompt <text>               Prompt string (if omitted, reads stdin when available;
                                optional for scoped review mode)
  --require-git-repo            Do not pass --skip-git-repo-check
  -h, --help                    Show this help
EOF
}

to_abs_raw() {
  local target="$1"
  if [[ "$target" == /* ]]; then
    printf '%s\n' "$target"
  else
    printf '%s/%s\n' "$(pwd -P)" "$target"
  fi
}

resolve_existing_dir() {
  local dir="$1"
  local abs_dir
  abs_dir="$(to_abs_raw "$dir")"
  CDPATH= cd -P -- "$abs_dir" >/dev/null 2>&1 && pwd -P
}

resolve_abs_path() {
  local target="$1"
  local abs_target parent base canonical_parent
  abs_target="$(to_abs_raw "$target")"
  parent="$(dirname -- "$abs_target")"
  base="$(basename -- "$abs_target")"
  if [[ -d "$parent" ]]; then
    canonical_parent="$(resolve_existing_dir "$parent")"
    if [[ "$canonical_parent" == "/" ]]; then
      printf '/%s\n' "$base"
    else
      printf '%s/%s\n' "${canonical_parent%/}" "$base"
    fi
  else
    printf '%s\n' "$abs_target"
  fi
}

resolve_final_path() {
  local path="$1"
  local current link_target parent hops=0
  current="$(resolve_abs_path "$path")"
  while [[ -L "$current" && $hops -lt 16 ]]; do
    link_target="$(readlink -- "$current")"
    if [[ "$link_target" == /* ]]; then
      current="$(resolve_abs_path "$link_target")"
    else
      parent="$(dirname -- "$current")"
      current="$(resolve_abs_path "${parent%/}/$link_target")"
    fi
    hops=$((hops + 1))
  done
  printf '%s\n' "$current"
}

toml_escape_string() {
  local raw="$1"
  raw="${raw//\\/\\\\}"
  raw="${raw//\"/\\\"}"
  printf '%s' "$raw"
}

read_config_value() {
  local file="$1"
  local target_section="$2"
  local target_key="$3"
  awk -v target_sec="$target_section" -v target_key="$target_key" '
    function trim(s) {
      sub(/^[[:space:]]+/, "", s)
      sub(/[[:space:]]+$/, "", s)
      return s
    }
    function parse_val(raw,    q, i, c, esc, out, len) {
      raw = trim(raw)
      if (raw == "") return ""
      q = substr(raw, 1, 1)
      if (q == "\"" || q == "\047") {
        out = ""
        esc = 0
        len = length(raw)
        for (i = 2; i <= len; i++) {
          c = substr(raw, i, 1)
          if (q == "\"" && esc) {
            if (c == "n") out = out "\n"
            else if (c == "t") out = out "\t"
            else out = out c
            esc = 0
          } else if (q == "\"" && c == "\\") {
            esc = 1
          } else if (c == q) {
            return out
          } else {
            out = out c
          }
        }
        return out
      }
      sub(/[[:space:]]*#.*$/, "", raw)
      return trim(raw)
    }
    BEGIN {
      sec = "default"
      val = ""
    }
    {
      sub(/\r$/, "")
      line = trim($0)
      if (line == "" || substr(line, 1, 1) == "#") next
      if (substr(line, 1, 1) == "[") {
        end_idx = index(line, "]")
        if (end_idx > 1) {
          sec = trim(substr(line, 2, end_idx - 2))
        }
        next
      }
      eq = index(line, "=")
      if (eq > 1 && sec == target_sec) {
        k = trim(substr(line, 1, eq - 1))
        if (k == target_key) {
          val = parse_val(substr(line, eq + 1))
        }
      }
    }
    END {
      if (val != "") printf "%s", val
    }
  ' "$file"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode) MODE="${2:?missing value for --mode}"; shift 2 ;;
    --scene) SCENE="${2:?missing value for --scene}"; shift 2 ;;
    --cwd) CWD="${2:?missing value for --cwd}"; CWD_SET=1; shift 2 ;;
    --model) MODEL="${2:?missing value for --model}"; MODEL_CLI_SET=1; shift 2 ;;
    --effort) EFFORT="${2:?missing value for --effort}"; EFFORT_CLI_SET=1; shift 2 ;;
    --sandbox) SANDBOX="${2:?missing value for --sandbox}"; SANDBOX_SET=1; shift 2 ;;
    --worktree) WORKTREE=1; shift ;;
    --add-dir) ADD_DIRS+=("${2:?missing value for --add-dir}"); shift 2 ;;
    --session)
      SESSION_ID="${2-}"
      uuid_pattern='^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
      if [[ ! "$SESSION_ID" =~ $uuid_pattern ]]; then
        echo "error: invalid --session value '$SESSION_ID' (expected an 8-4-4-4-12 hex UUID)" >&2
        exit 2
      fi
      shift 2
      ;;
    --review-flag)
      if [[ ${#REVIEW_SELECTOR[@]} -gt 0 ]]; then
        echo "error: --review-flag may only be specified once" >&2
        exit 2
      fi
      flag="${2:?missing value for --review-flag}"
      shift 2
      case "$flag" in
        --uncommitted)
          REVIEW_SELECTOR=("--uncommitted")
          ;;
        --base|--commit)
          if [[ $# -lt 1 || -z "$1" || "$1" == -* ]]; then
            echo "error: missing or invalid argument for $flag" >&2
            exit 2
          fi
          REVIEW_SELECTOR=("$flag" "$1")
          shift
          ;;
        *)
          echo "error: unsupported --review-flag '$flag' (expected --uncommitted, --base <branch>, or --commit <sha>)" >&2
          exit 2
          ;;
      esac
      ;;
    --out) OUT_FILE="${2:?missing value for --out}"; OUT_USER_SET=1; shift 2 ;;
    --log) LOG_FILE="${2:?missing value for --log}"; shift 2 ;;
    --prompt) PROMPT="${2:?missing value for --prompt}"; PROMPT_SET=1; shift 2 ;;
    --require-git-repo) SKIP_GIT_CHECK=0; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if ! command -v codex >/dev/null 2>&1; then
  echo "error: codex CLI not found in PATH" >&2
  exit 127
fi

case "$MODE" in
  exec|resume|review) ;;
  *)
    echo "error: unsupported --mode '$MODE' (expected exec, resume, or review)" >&2
    exit 2
    ;;
esac

if [[ "$WORKTREE" -eq 1 && "$MODE" != "exec" ]]; then
  echo "error: --worktree is only supported in --mode exec" >&2
  exit 2
fi

if [[ ${#ADD_DIRS[@]} -gt 0 && "$MODE" != "exec" ]]; then
  echo "error: --add-dir is only supported in --mode exec" >&2
  exit 2
fi

if [[ ${#REVIEW_SELECTOR[@]} -gt 0 && "$MODE" != "review" ]]; then
  echo "error: --review-flag is only supported in --mode review" >&2
  exit 2
fi

if [[ "$MODE" == "resume" ]]; then
  if [[ -z "$SESSION_ID" ]]; then
    echo "error: --session <id> is required for --mode resume (prevents Codex --last from silently starting a new thread when no matching session exists)" >&2
    exit 2
  fi
elif [[ -n "$SESSION_ID" ]]; then
  echo "error: --session is only supported in --mode resume" >&2
  exit 2
fi

TERM_GRACE_MS="${CODEX_WORKER_TERM_GRACE_MS:-3000}"
# Strip leading zeroes before length and base-10 arithmetic checks.
TERM_GRACE_MS="${TERM_GRACE_MS#"${TERM_GRACE_MS%%[!0]*}"}"
TERM_GRACE_MS="${TERM_GRACE_MS:-0}"
if [[ "$TERM_GRACE_MS" == *[!0123456789]* || "${#TERM_GRACE_MS}" -gt 10 ]] ||
   (( TERM_GRACE_MS > 2147483647 )); then
  echo "error: CODEX_WORKER_TERM_GRACE_MS must be an integer from 0 to 2147483647" >&2
  exit 2
fi
printf -v TERM_GRACE_SECONDS '%d.%03d' "$((TERM_GRACE_MS / 1000))" "$((TERM_GRACE_MS % 1000))"

if [[ "$CWD_SET" -eq 1 ]]; then
  CWD_ABS="$(to_abs_raw "$CWD")"
  if [[ ! -d "$CWD_ABS" ]]; then
    echo "error: --cwd directory does not exist: $CWD" >&2
    exit 2
  fi
  CWD="$(resolve_existing_dir "$CWD_ABS")"
else
  CWD="$(pwd -P)"
fi

case "$SANDBOX" in
  read-only|workspace-write|danger-full-access) ;;
  *)
    echo "error: unsupported --sandbox '$SANDBOX' (expected read-only|workspace-write|danger-full-access)" >&2
    exit 2
    ;;
esac

SCENE_DEFAULT_EFFORT=""
if [[ -n "$SCENE" ]]; then
  case "$SCENE" in
    plan) SCENE_DEFAULT_EFFORT="xhigh" ;;
    backend) SCENE_DEFAULT_EFFORT="high" ;;
    review.l1) SCENE_DEFAULT_EFFORT="high" ;;
    review.l2) SCENE_DEFAULT_EFFORT="xhigh" ;;
    review.l3) SCENE_DEFAULT_EFFORT="max" ;;
    imagegen) SCENE_DEFAULT_EFFORT="medium" ;;
    *)
      echo "error: unsupported --scene '$SCENE' (expected plan|backend|review.l1|review.l2|review.l3|imagegen)" >&2
      exit 2
      ;;
  esac
fi

if [[ "${CODEX_WORKER_CONFIG+x}" == "x" ]]; then
  CONFIG_FILE="$CODEX_WORKER_CONFIG"
elif [[ -n "${HOME:-}" ]]; then
  CONFIG_FILE="${HOME%/}/.codex-worker/config.toml"
else
  CONFIG_FILE=""
fi

CFG_SCENE_MODEL=""
CFG_SCENE_EFFORT=""
CFG_DEFAULT_MODEL=""
CFG_DEFAULT_EFFORT=""
if [[ -n "$CONFIG_FILE" && -f "$CONFIG_FILE" ]]; then
  CFG_DEFAULT_MODEL="$(read_config_value "$CONFIG_FILE" "default" "model")"
  CFG_DEFAULT_EFFORT="$(read_config_value "$CONFIG_FILE" "default" "effort")"
  if [[ -n "$SCENE" ]]; then
    CFG_SCENE_MODEL="$(read_config_value "$CONFIG_FILE" "$SCENE" "model")"
    CFG_SCENE_EFFORT="$(read_config_value "$CONFIG_FILE" "$SCENE" "effort")"
  fi
fi

if [[ "$MODEL_CLI_SET" -eq 0 ]]; then
  if [[ -n "$CFG_SCENE_MODEL" ]]; then
    MODEL="$CFG_SCENE_MODEL"
  elif [[ -n "${CODEX_WORKER_MODEL:-}" ]]; then
    MODEL="$CODEX_WORKER_MODEL"
  elif [[ -n "$CFG_DEFAULT_MODEL" ]]; then
    MODEL="$CFG_DEFAULT_MODEL"
  fi
fi

if [[ "$EFFORT_CLI_SET" -eq 0 ]]; then
  if [[ -n "$CFG_SCENE_EFFORT" ]]; then
    EFFORT="$CFG_SCENE_EFFORT"
  elif [[ -n "${CODEX_WORKER_EFFORT:-}" ]]; then
    EFFORT="$CODEX_WORKER_EFFORT"
  elif [[ -n "$CFG_DEFAULT_EFFORT" ]]; then
    EFFORT="$CFG_DEFAULT_EFFORT"
  elif [[ -n "$SCENE_DEFAULT_EFFORT" ]]; then
    EFFORT="$SCENE_DEFAULT_EFFORT"
  fi
fi

if [[ -n "$EFFORT" ]]; then
  case "$EFFORT" in
    low|medium|high|xhigh|max|ultra) ;;
    *)
      echo "error: unsupported --effort '$EFFORT' (expected low|medium|high|xhigh|max|ultra)" >&2
      exit 2
      ;;
  esac
fi

if [[ -n "$MODEL" && "$MODEL" == *$'\n'* ]]; then
  echo "error: --model cannot contain newlines" >&2
  exit 2
fi

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
[[ -z "$TMP_BASE" ]] && TMP_BASE="/"
TMP_BASE_ABS="$(to_abs_raw "$TMP_BASE")"
if [[ ! -d "$TMP_BASE_ABS" ]]; then
  echo "error: temporary directory does not exist: $TMP_BASE" >&2
  exit 2
fi
TMP_BASE="$(resolve_existing_dir "$TMP_BASE_ABS")"

# Capture prompt into a temp file to avoid CLI flag injection (e.g. prompts starting with '-')
# and OS argv length limits on large stdin inputs.
PROMPT_FILE="$(mktemp "${TMP_BASE}/codex-prompt.XXXXXX")"
CLEANUP_FILES+=("$PROMPT_FILE")
HAS_PROMPT=0

if [[ "$PROMPT_SET" -eq 1 ]]; then
  printf '%s' "$PROMPT" >"$PROMPT_FILE"
  if [[ -s "$PROMPT_FILE" ]]; then
    HAS_PROMPT=1
  fi
elif [[ ! -t 0 ]]; then
  cat >"$PROMPT_FILE"
  if [[ -s "$PROMPT_FILE" ]]; then
    HAS_PROMPT=1
  fi
fi

if [[ "$MODE" == "review" ]]; then
  if [[ ${#REVIEW_SELECTOR[@]} -gt 0 && "$HAS_PROMPT" -eq 1 ]]; then
    echo "error: codex exec review does not allow combining --review-flag (${REVIEW_SELECTOR[*]}) with a custom prompt; omit --prompt for built-in scoped review, omit --review-flag for custom review instructions, or use --mode exec --sandbox read-only for scoped custom audits" >&2
    exit 2
  fi
  if [[ ${#REVIEW_SELECTOR[@]} -eq 0 && "$HAS_PROMPT" -eq 0 ]]; then
    REVIEW_SELECTOR=("--uncommitted")
  fi
else
  if [[ "$HAS_PROMPT" -eq 0 ]]; then
    echo "error: non-empty --prompt or stdin prompt is required for --mode $MODE" >&2
    exit 2
  fi
fi

if [[ "$OUT_USER_SET" -eq 1 ]]; then
  OUT_ABS="$(to_abs_raw "$OUT_FILE")"
  if [[ -d "$OUT_ABS" ]]; then
    echo "error: --out must be a file path, not a directory: $OUT_FILE" >&2
    exit 2
  fi
  mkdir -p -- "$(dirname -- "$OUT_ABS")"
  OUT_FILE="$(resolve_abs_path "$OUT_ABS")"
  if [[ -d "$OUT_FILE" ]]; then
    echo "error: --out must be a file path, not a directory: $OUT_FILE" >&2
    exit 2
  fi
  RUN_OUT_FILE="$(mktemp "${TMP_BASE}/codex-run-out.XXXXXX")"
  CLEANUP_FILES+=("$RUN_OUT_FILE")
else
  OUT_FILE="$(mktemp "${TMP_BASE}/codex-out.XXXXXX")"
  RUN_OUT_FILE="$OUT_FILE"
fi

LOG_USER_SET=0
if [[ -z "$LOG_FILE" ]]; then
  LOG_FILE="$(mktemp "${TMP_BASE}/codex-log.XXXXXX")"
else
  LOG_USER_SET=1
  LOG_ABS="$(to_abs_raw "$LOG_FILE")"
  if [[ -d "$LOG_ABS" ]]; then
    echo "error: --log must be a file path, not a directory: $LOG_FILE" >&2
    exit 2
  fi
  mkdir -p -- "$(dirname -- "$LOG_ABS")"
  LOG_FILE="$(resolve_abs_path "$LOG_ABS")"
  if [[ -d "$LOG_FILE" ]]; then
    echo "error: --log must be a file path, not a directory: $LOG_FILE" >&2
    exit 2
  fi
fi

# Guard against --out and --log colliding via identical path, symlink (existing or dangling),
# hardlink, or case-insensitive filesystem alias before truncating LOG_FILE.
FINAL_OUT="$(resolve_final_path "$OUT_FILE")"
FINAL_LOG="$(resolve_final_path "$LOG_FILE")"
if [[ "$OUT_FILE" == "$LOG_FILE" || "$FINAL_OUT" == "$FINAL_LOG" ]]; then
  echo "error: --out and --log must point to different files ($FINAL_OUT)" >&2
  exit 2
fi
if [[ -e "$OUT_FILE" && -e "$LOG_FILE" && "$OUT_FILE" -ef "$LOG_FILE" ]]; then
  echo "error: --out and --log resolve to the same file ($OUT_FILE)" >&2
  exit 2
fi
if [[ "$LOG_USER_SET" -eq 1 && ! -e "$LOG_FILE" && ! -L "$LOG_FILE" ]]; then
  : >"$LOG_FILE"
  if [[ -e "$OUT_FILE" && "$OUT_FILE" -ef "$LOG_FILE" ]]; then
    rm -f -- "$LOG_FILE"
    echo "error: --out and --log resolve to the same file on this filesystem ($OUT_FILE)" >&2
    exit 2
  fi
fi

COMMON_OPTS=()
[[ "$SKIP_GIT_CHECK" -eq 1 ]] && COMMON_OPTS+=(--skip-git-repo-check)
COMMON_OPTS+=(-o "$RUN_OUT_FILE")
[[ -n "$MODEL" ]] && COMMON_OPTS+=(-m "$MODEL")
[[ -n "$EFFORT" ]] && COMMON_OPTS+=(-c "model_reasoning_effort=\"$EFFORT\"")

CMD=(codex exec --color never)

case "$MODE" in
  exec)
    CMD+=("${COMMON_OPTS[@]}" -s "$SANDBOX" -C "$CWD")
    [[ "$WORKTREE" -eq 1 ]] && CMD+=(--worktree)
    if [[ ${#ADD_DIRS[@]} -gt 0 ]]; then
      for d in "${ADD_DIRS[@]}"; do
        CMD+=(--add-dir "$(resolve_abs_path "$d")")
      done
    fi
    CMD+=(-)
    ;;
  resume)
    [[ "$CWD_SET" -eq 1 ]] && CMD+=(-C "$CWD")
    [[ "$SANDBOX_SET" -eq 1 ]] && CMD+=(-s "$SANDBOX")
    CMD+=(resume "${COMMON_OPTS[@]}" "$SESSION_ID" -)
    ;;
  review)
    # Enforce strict read-only sandbox before subcommand so user config cannot grant write access.
    CMD+=(-s read-only review "${COMMON_OPTS[@]}")
    # Override review_model too when --model is specified so local config cannot silently escalate tiers.
    if [[ -n "$MODEL" ]]; then
      ESCAPED_MODEL="$(toml_escape_string "$MODEL")"
      CMD+=(-c "review_model=\"$ESCAPED_MODEL\"")
    fi
    if [[ ${#REVIEW_SELECTOR[@]} -gt 0 ]]; then
      CMD+=("${REVIEW_SELECTOR[@]}")
    fi
    if [[ "$HAS_PROMPT" -eq 1 ]]; then
      CMD+=(-)
    fi
    ;;
esac

if command -v setsid >/dev/null 2>&1; then
  CMD=(setsid "${CMD[@]}")
  CHILD_ISOLATED=1
elif command -v perl >/dev/null 2>&1; then
  CMD=(perl -e 'use POSIX qw(setsid); setsid() or die $!; exec @ARGV' "${CMD[@]}")
  CHILD_ISOLATED=1
elif command -v python3 >/dev/null 2>&1; then
  CMD=(python3 -c 'import os,sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' "${CMD[@]}")
  CHILD_ISOLATED=1
fi

CHILD_STDIN=/dev/null
[[ "$HAS_PROMPT" -eq 1 ]] && CHILD_STDIN="$PROMPT_FILE"
# With job control off, the launch subshell inherits our PGID. It can become a session
# leader in place, so setsid does not fork and $! identifies both the child and its PGID.
set +m
LOG_READY=1
LAUNCHING=1
(
  CDPATH= cd -P -- "$CWD" && export CODEX_WORKER_ACTIVE=1 && exec "${CMD[@]}"
) <"$CHILD_STDIN" >"$LOG_FILE" 2>&1 &
CHILD_PID=$!
LAUNCHING=0
[[ -z "$PENDING_SIGNAL" ]] || terminate_child "$PENDING_SIGNAL"
if wait "$CHILD_PID"; then
  EXIT_CODE=0
else
  EXIT_CODE=$?
fi
CHILD_PID=""

if [[ "$OUT_USER_SET" -eq 1 && $EXIT_CODE -eq 0 && -s "$RUN_OUT_FILE" ]]; then
  cp -- "$RUN_OUT_FILE" "$OUT_FILE"
fi

emit_report "$([[ $EXIT_CODE -eq 0 ]] && echo "ok" || echo "failed")" "$EXIT_CODE"

if [[ $EXIT_CODE -ne 0 ]]; then
  exit "$EXIT_CODE"
fi
