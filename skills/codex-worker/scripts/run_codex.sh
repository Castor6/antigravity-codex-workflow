#!/usr/bin/env bash
set -euo pipefail

MODE="exec"
CWD=""
CWD_SET=0
MODEL="${CODEX_WORKER_MODEL:-}"
EFFORT="${CODEX_WORKER_EFFORT:-}"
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

terminate_child() {
  local sig="$1"
  [[ "$TERMINATING" -eq 1 ]] && return
  TERMINATING=1
  trap - TERM INT
  local exit_code=143
  [[ "$sig" == "INT" ]] && exit_code=130
  if [[ -n "$CHILD_PID" ]]; then
    kill -TERM "$CHILD_PID" 2>/dev/null || true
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
  --cwd <dir>                   Working directory (default: current directory;
                                in resume mode, omit to keep the session's original cwd)
  --model <name>                Optional model override (defaults to $CODEX_WORKER_MODEL
                                or ~/.codex/config.toml; in review mode also overrides
                                review_model)
  --effort <level>              Reasoning effort: low | medium | high | xhigh | max | ultra
                                (defaults to $CODEX_WORKER_EFFORT if set)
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

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode) MODE="${2:?missing value for --mode}"; shift 2 ;;
    --cwd) CWD="${2:?missing value for --cwd}"; CWD_SET=1; shift 2 ;;
    --model) MODEL="${2:?missing value for --model}"; shift 2 ;;
    --effort) EFFORT="${2:?missing value for --effort}"; shift 2 ;;
    --sandbox) SANDBOX="${2:?missing value for --sandbox}"; SANDBOX_SET=1; shift 2 ;;
    --worktree) WORKTREE=1; shift ;;
    --add-dir) ADD_DIRS+=("${2:?missing value for --add-dir}"); shift 2 ;;
    --session) SESSION_ID="${2:?missing value for --session}"; shift 2 ;;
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
  if [[ "$SESSION_ID" == -* ]]; then
    echo "error: invalid --session value '$SESSION_ID'" >&2
    exit 2
  fi
elif [[ -n "$SESSION_ID" ]]; then
  echo "error: --session is only supported in --mode resume" >&2
  exit 2
fi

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

LOG_READY=1
set +e
if [[ "$HAS_PROMPT" -eq 1 ]]; then
  (
    CDPATH= cd -P -- "$CWD" && exec "${CMD[@]}"
  ) <"$PROMPT_FILE" >"$LOG_FILE" 2>&1 &
else
  (
    CDPATH= cd -P -- "$CWD" && exec "${CMD[@]}"
  ) </dev/null >"$LOG_FILE" 2>&1 &
fi
CHILD_PID=$!
wait "$CHILD_PID"
EXIT_CODE=$?
CHILD_PID=""
set -e

if [[ "$OUT_USER_SET" -eq 1 && $EXIT_CODE -eq 0 && -s "$RUN_OUT_FILE" ]]; then
  cp -- "$RUN_OUT_FILE" "$OUT_FILE"
fi

emit_report "$([[ $EXIT_CODE -eq 0 ]] && echo "ok" || echo "failed")" "$EXIT_CODE"

if [[ $EXIT_CODE -ne 0 ]]; then
  exit "$EXIT_CODE"
fi
