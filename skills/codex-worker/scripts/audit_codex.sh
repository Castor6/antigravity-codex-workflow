#!/usr/bin/env bash
set -euo pipefail

# Zero-dependency audit viewer, aggregator, and pruner for codex-worker.
# Compatible with macOS system /bin/bash 3.2 and Linux GNU Bash 5+.

ACTION="recent"
ACTION_EXPLICIT=0
LIMIT=20
SHOW_ID=""
REPO_FILTER=""
REPO_FILTER_ROOT=""
SCENE_FILTER=""
MODE_FILTER=""
STATUS_FILTER=""
CALLER_FILTER=""
CONV_FILTER=""
SESSION_FILTER=""
DAYS_FILTER=""
GREP_FILTER=""
JSON_OUT=0
DRY_RUN=0
AUDIT_DIR_CLI=""
SERVE_PORT=47815
SERVE_PORT_EXPLICIT=0
NO_OPEN=0
NO_SESSIONS=0

usage() {
  cat <<'EOF'
Usage: audit_codex.sh [OPTIONS]

Inspect, filter, summarize, and prune codex-worker audit records (~/.codex-worker/audit.jsonl).

Actions (default: --recent 20):
  --recent [N]              List the most recent N matching runs (default: 20)
  --stats                   Show aggregated counts, session-deduplicated tokens,
                            success rate, L3 count, and scene/model/repo breakdowns
  --show <run_id>           Show full metadata, prompt.txt, and output.md for a run
                            (supports unique run_id prefix match)
  --prune                   Delete run snapshot directories under runs/ older than --days
                            (preserves audit.jsonl; requires --days N > 0 or config retention_days > 0)
  --serve                   Start the local read-only web dashboard on http://127.0.0.1
                            (requires python3 or node; press Ctrl+C to stop)

Serve options:
  --port <N>                Port for --serve (default: 47815; reuses an existing instance for
                            the same audit dir or auto-advances when --port is not given)
  --no-open                 Do not open the dashboard in the default browser
  --no-sessions             Do not read Codex session rollouts under $CODEX_HOME/sessions
                            (disables the Trace timeline tab; reads only the audit directory)

Filters (combine with --recent or --stats):
  --repo [path]             Filter by repository or directory (default: current directory)
  --scene <name>            Filter by scene (plan|backend|review.l1|review.l2|review.l3|imagegen)
  --mode <name>             Filter by mode (exec|resume|review)
  --status <name>           Filter by status (ok|failed|interrupted)
  --caller <name>           Filter by caller (antigravity|claude-code|other)
  --conversation <id>       Filter by host conversation/session ID
                            (Antigravity conversation or Claude Code session)
  --session <uuid>          Filter by Codex session_id or resumed_session_id
  --days <N>                Filter to the last N days (with --recent/--stats),
                            or snapshot retention window in days (with --prune)
  --limit <N>               Override max rows displayed in --recent
  --grep <text>             Case-insensitive substring match in label, conversation title,
                            prompt_preview, prompt.txt, and output.md
  --json                    Output raw JSONL (with --recent) or JSON summary (with --stats/--show)

General:
  --dir <path>              Override audit directory (default: $CODEX_WORKER_AUDIT_DIR,
                            [audit].dir in config.toml, or ~/.codex-worker)
  --dry-run                 With --prune: preview directories that would be deleted
  -h, --help                Show this help
EOF
}

expand_tilde_path() {
  local p="$1"
  case "$p" in
    "~") printf '%s\n' "${HOME:-}" ;;
    "~/"*) printf '%s/%s\n' "${HOME%/}" "${p:2}" ;;
    *) printf '%s\n' "$p" ;;
  esac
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
  local abs_target parent base canonical_parent resolved
  abs_target="$(to_abs_raw "$target")"
  if [[ -d "$abs_target" ]]; then
    if ! resolved="$(resolve_existing_dir "$abs_target")" || [[ -z "$resolved" ]]; then
      return 1
    fi
    printf '%s\n' "$resolved"
    return 0
  fi
  parent="$(dirname -- "$abs_target")"
  base="$(basename -- "$abs_target")"
  if [[ -d "$parent" ]]; then
    if ! canonical_parent="$(resolve_existing_dir "$parent")" || [[ -z "$canonical_parent" ]]; then
      return 1
    fi
    if [[ "$canonical_parent" == "/" ]]; then
      printf '/%s\n' "$base"
    else
      printf '%s/%s\n' "${canonical_parent%/}" "$base"
    fi
  else
    printf '%s\n' "$abs_target"
  fi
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
    BEGIN { sec = "default"; val = "" }
    {
      sub(/\r$/, "")
      line = trim($0)
      if (line == "" || substr(line, 1, 1) == "#") next
      if (substr(line, 1, 1) == "[") {
        end_idx = index(line, "]")
        if (end_idx > 1) sec = trim(substr(line, 2, end_idx - 2))
        next
      }
      eq = index(line, "=")
      if (eq > 1 && sec == target_sec) {
        k = trim(substr(line, 1, eq - 1))
        if (k == target_key) val = parse_val(substr(line, eq + 1))
      }
    }
    END { if (val != "") printf "%s", val }
  ' "$file"
}

format_cutoff_iso() {
  local days="$1"
  local now_sec cutoff_sec out=""
  if [[ "$days" -gt 36500 ]]; then
    printf '0000-01-01T00:00:00Z\n'
    return 0
  fi
  now_sec="$(date +%s)"
  cutoff_sec=$((now_sec - days * 86400))
  if [[ "$cutoff_sec" -le 0 ]]; then
    printf '1970-01-01T00:00:00Z\n'
    return 0
  fi
  out="$(date -u -r "$cutoff_sec" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || true)"
  if [[ -z "$out" ]]; then
    out="$(date -u -d "@$cutoff_sec" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || true)"
  fi
  if [[ -z "$out" ]] && command -v perl >/dev/null 2>&1; then
    out="$(perl -MPOSIX=strftime -e 'print strftime("%Y-%m-%dT%H:%M:%SZ", gmtime($ARGV[0]))' "$cutoff_sec" 2>/dev/null || true)"
  fi
  if [[ -z "$out" ]] && command -v python3 >/dev/null 2>&1; then
    out="$(python3 -c 'import datetime,sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$cutoff_sec" 2>/dev/null || true)"
  fi
  if [[ "$out" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
    printf '%s\n' "$out"
  fi
}

format_cutoff_stamp() {
  local days="$1"
  local iso
  iso="$(format_cutoff_iso "$days")"
  [[ "$iso" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 0
  iso="${iso//-/}"
  iso="${iso//:/}"
  printf '%s\n' "$iso"
}

validate_positive_int() {
  local val="$1"
  local flag="$2"
  local stripped="${val#"${val%%[!0]*}"}"
  stripped="${stripped:-0}"
  if [[ "$stripped" == *[!0123456789]* || "${#stripped}" -gt 7 || "$stripped" -le 0 ]]; then
    echo "error: $flag requires a positive integer (got '$val')" >&2
    exit 2
  fi
  printf '%s\n' "$stripped"
}

validate_nonneg_int() {
  local val="$1"
  local flag="$2"
  local stripped="${val#"${val%%[!0]*}"}"
  stripped="${stripped:-0}"
  if [[ "$stripped" == *[!0123456789]* || "${#stripped}" -gt 7 ]]; then
    echo "error: $flag requires a non-negative integer (got '$val')" >&2
    exit 2
  fi
  printf '%s\n' "$stripped"
}

set_action() {
  local next="$1"
  if [[ "$ACTION_EXPLICIT" -eq 1 && "$ACTION" != "$next" ]]; then
    echo "error: conflicting actions --$ACTION and --$next" >&2
    exit 2
  fi
  ACTION="$next"
  ACTION_EXPLICIT=1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --recent)
      set_action "recent"
      shift
      if [[ $# -gt 0 && "$1" =~ ^[0-9]+$ ]]; then
        LIMIT="$(validate_positive_int "$1" "--recent")"
        shift
      fi
      ;;
    --limit)
      LIMIT="$(validate_positive_int "${2:?missing value for --limit}" "--limit")"
      shift 2
      ;;
    --stats)
      set_action "stats"
      shift
      ;;
    --show)
      set_action "show"
      SHOW_ID="${2:?missing value for --show}"
      shift 2
      ;;
    --prune)
      set_action "prune"
      shift
      ;;
    --serve)
      set_action "serve"
      shift
      ;;
    --port)
      SERVE_PORT="$(validate_positive_int "${2:?missing value for --port}" "--port")"
      if [[ "$SERVE_PORT" -gt 65535 ]]; then
        echo "error: --port must be between 1 and 65535 (got '$2')" >&2
        exit 2
      fi
      SERVE_PORT_EXPLICIT=1
      shift 2
      ;;
    --no-open) NO_OPEN=1; shift ;;
    --no-sessions) NO_SESSIONS=1; shift ;;
    --repo)
      shift
      if [[ $# -gt 0 && "$1" != -* ]]; then
        REPO_FILTER="$1"
        shift
      else
        REPO_FILTER="."
      fi
      ;;
    --scene) SCENE_FILTER="${2:?missing value for --scene}"; shift 2 ;;
    --mode) MODE_FILTER="${2:?missing value for --mode}"; shift 2 ;;
    --status) STATUS_FILTER="${2:?missing value for --status}"; shift 2 ;;
    --caller) CALLER_FILTER="${2:?missing value for --caller}"; shift 2 ;;
    --conversation) CONV_FILTER="${2:?missing value for --conversation}"; shift 2 ;;
    --session) SESSION_FILTER="${2:?missing value for --session}"; shift 2 ;;
    --days)
      DAYS_FILTER="$(validate_nonneg_int "${2:?missing value for --days}" "--days")"
      shift 2
      ;;
    --grep) GREP_FILTER="${2:?missing value for --grep}"; shift 2 ;;
    --dir) AUDIT_DIR_CLI="${2:?missing value for --dir}"; shift 2 ;;
    --json) JSON_OUT=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option: $1 (use --help for usage)" >&2; exit 2 ;;
  esac
done

if [[ -n "$MODE_FILTER" ]]; then
  case "$MODE_FILTER" in
    exec|resume|review) ;;
    *) echo "error: unsupported --mode '$MODE_FILTER' (expected exec|resume|review)" >&2; exit 2 ;;
  esac
fi

if [[ -n "$STATUS_FILTER" ]]; then
  case "$STATUS_FILTER" in
    ok|failed|interrupted) ;;
    *) echo "error: unsupported --status '$STATUS_FILTER' (expected ok|failed|interrupted)" >&2; exit 2 ;;
  esac
fi

if [[ -n "$CALLER_FILTER" ]]; then
  case "$CALLER_FILTER" in
    antigravity|claude-code|other) ;;
    *) echo "error: unsupported --caller '$CALLER_FILTER' (expected antigravity|claude-code|other)" >&2; exit 2 ;;
  esac
fi

if [[ "${CODEX_WORKER_CONFIG+x}" == "x" ]]; then
  CONFIG_FILE="$CODEX_WORKER_CONFIG"
elif [[ -n "${HOME:-}" ]]; then
  CONFIG_FILE="${HOME%/}/.codex-worker/config.toml"
else
  CONFIG_FILE=""
fi

CFG_AUDIT_DIR=""
CFG_RETENTION_DAYS=""
if [[ -n "$CONFIG_FILE" && -f "$CONFIG_FILE" ]]; then
  CFG_AUDIT_DIR="$(read_config_value "$CONFIG_FILE" "audit" "dir")"
  CFG_RETENTION_DAYS="$(read_config_value "$CONFIG_FILE" "audit" "retention_days")"
fi

AUDIT_DIR=""
if [[ -n "$AUDIT_DIR_CLI" ]]; then
  AUDIT_DIR="$AUDIT_DIR_CLI"
elif [[ -n "${CODEX_WORKER_AUDIT_DIR:-}" ]]; then
  AUDIT_DIR="$CODEX_WORKER_AUDIT_DIR"
elif [[ -n "$CFG_AUDIT_DIR" ]]; then
  AUDIT_DIR="$CFG_AUDIT_DIR"
elif [[ -n "${HOME:-}" ]]; then
  AUDIT_DIR="${HOME%/}/.codex-worker"
fi

if [[ -z "$AUDIT_DIR" ]]; then
  echo "error: unable to resolve audit directory (pass --dir <path>)" >&2
  exit 2
fi
AUDIT_DIR_EXPANDED="$(expand_tilde_path "$AUDIT_DIR")"
if ! AUDIT_DIR="$(resolve_abs_path "$AUDIT_DIR_EXPANDED")" || [[ -z "$AUDIT_DIR" ]]; then
  echo "error: unable to access or resolve audit directory: $AUDIT_DIR_EXPANDED" >&2
  exit 1
fi
AUDIT_FILE="${AUDIT_DIR%/}/audit.jsonl"
RUNS_DIR="${AUDIT_DIR%/}/runs"

if [[ -n "$REPO_FILTER" ]]; then
  REPO_EXPANDED="$(expand_tilde_path "$REPO_FILTER")"
  if [[ -d "$REPO_EXPANDED" ]]; then
    if ! REPO_FILTER="$(resolve_existing_dir "$REPO_EXPANDED")" || [[ -z "$REPO_FILTER" ]]; then
      echo "error: unable to access --repo directory: $REPO_EXPANDED" >&2
      exit 1
    fi
    if command -v git >/dev/null 2>&1; then
      git_top="$(git -C "$REPO_FILTER" rev-parse --show-toplevel 2>/dev/null || true)"
      if [[ -n "$git_top" && -d "$git_top" ]]; then
        REPO_FILTER_ROOT="$(resolve_existing_dir "$git_top" 2>/dev/null || true)"
      fi
    fi
  else
    if ! REPO_FILTER="$(resolve_abs_path "$REPO_EXPANDED")" || [[ -z "$REPO_FILTER" ]]; then
      echo "error: unable to resolve --repo path: $REPO_EXPANDED" >&2
      exit 1
    fi
  fi
fi

# Handle --serve: local read-only dashboard (python3 or node stdlib HTTP server on 127.0.0.1).
if [[ "$ACTION" == "serve" ]]; then
  # Resolve file symlinks (e.g. /usr/local/bin/audit_codex -> .../scripts/audit_codex.sh).
  SCRIPT_SOURCE="${BASH_SOURCE[0]}"
  while [[ -L "$SCRIPT_SOURCE" ]]; do
    SCRIPT_LINK_DIR="$(CDPATH= cd -P -- "$(dirname -- "$SCRIPT_SOURCE")" && pwd -P)"
    SCRIPT_SOURCE="$(readlink "$SCRIPT_SOURCE")"
    [[ "$SCRIPT_SOURCE" == /* ]] || SCRIPT_SOURCE="$SCRIPT_LINK_DIR/$SCRIPT_SOURCE"
  done
  SCRIPT_DIR="$(CDPATH= cd -P -- "$(dirname -- "$SCRIPT_SOURCE")" && pwd -P)"
  VIEWER_HTML="$SCRIPT_DIR/audit_viewer.html"
  # Lets the dashboard print copyable CLI commands for wherever this skill is installed.
  export ACW_SERVE_SCRIPT="$SCRIPT_DIR/$(basename -- "$SCRIPT_SOURCE")"
  if [[ ! -f "$VIEWER_HTML" ]]; then
    echo "error: dashboard page not found next to this script: $VIEWER_HTML" >&2
    exit 1
  fi

  IS_DARWIN=0
  if [[ "$(uname -s 2>/dev/null || true)" == "Darwin" ]]; then
    IS_DARWIN=1
  fi

  is_usable_python() {
    local name="$1"
    local resolved
    resolved="$(command -v "$name" 2>/dev/null || true)"
    [[ -n "$resolved" ]] || return 1
    # On macOS without Xcode CLT, /usr/bin/python3 (and symlinks to it) triggers a GUI install prompt.
    if [[ "$IS_DARWIN" -eq 1 && ( "$resolved" == "/usr/bin/python3" || "$resolved" == "/usr/bin/python" || "$resolved" -ef "/usr/bin/python3" || "$resolved" -ef "/usr/bin/python" ) ]]; then
      xcode-select -p >/dev/null 2>&1 || return 1
    fi
    # Require Python 3.8+ (Windows os.path.realpath added symlink/junction resolution in 3.8).
    "$resolved" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' >/dev/null 2>&1
  }

  is_usable_node() {
    local resolved
    resolved="$(command -v node 2>/dev/null || true)"
    [[ -n "$resolved" ]] || return 1
    "$resolved" -e 'const x = 0n; new URL("http://127.0.0.1"); process.exit(x === 0n ? 0 : 1)' >/dev/null 2>&1
  }

  CYGPATH_BIN=""
  if command -v cygpath >/dev/null 2>&1; then
    CYGPATH_RAW="$(command -v cygpath 2>/dev/null || true)"
    CYGPATH_BIN="$(cygpath -w "$CYGPATH_RAW" 2>/dev/null || printf '%s' "$CYGPATH_RAW")"
  fi

  PYTHON_BIN=""
  NODE_BIN=""
  if is_usable_python python3; then
    PYTHON_BIN="python3"
  elif is_usable_python python; then
    PYTHON_BIN="python"
  elif is_usable_node; then
    NODE_BIN="node"
  fi
  if [[ -z "$PYTHON_BIN" && -z "$NODE_BIN" ]]; then
    echo "error: --serve requires python3 (3.8+) or node on PATH (all other audit_codex actions stay zero-dependency)." >&2
    echo "offline fallback: open $VIEWER_HTML in a browser and drop in $AUDIT_FILE" >&2
    exit 1
  fi

  SESSIONS_DIR=""
  if [[ "$NO_SESSIONS" -eq 0 ]]; then
    if [[ -n "${CODEX_HOME:-}" ]]; then
      SESSIONS_DIR="$(expand_tilde_path "$CODEX_HOME")"
      SESSIONS_DIR="${SESSIONS_DIR%/}/sessions"
    elif [[ -n "${HOME:-}" ]]; then
      SESSIONS_DIR="${HOME%/}/.codex/sessions"
    fi
    if [[ -n "$SESSIONS_DIR" ]]; then
      SESSIONS_DIR="$(resolve_abs_path "$SESSIONS_DIR" 2>/dev/null || printf '%s' "$SESSIONS_DIR")"
    fi
  fi

  if [[ -n "$PYTHON_BIN" ]]; then
    # Feed the server source over stdin (avoids argv quoting limits in python launchers/shims).
    exec "$PYTHON_BIN" - "$AUDIT_DIR" "$AUDIT_FILE" "$VIEWER_HTML" "$SERVE_PORT" "$SERVE_PORT_EXPLICIT" "$NO_OPEN" "$CYGPATH_BIN" "$SESSIONS_DIR" "$NO_SESSIONS" <<'PY'
import ctypes
import datetime
import errno
import http.client
import http.server
import json
import os
import re
import shutil
import socketserver
import subprocess
import sys
import threading
import time
import urllib.parse
import webbrowser

raw_audit_dir, raw_audit_file, raw_viewer_html, base_port, port_explicit, no_open, cygpath_bin, raw_sessions_dir, no_sessions_flag = sys.argv[1:10]
base_port = int(base_port)
sessions_enabled = (no_sessions_flag != "1" and bool(raw_sessions_dir))
SNAPSHOT_MAX = 2097152
LOG_TAIL_MAX = 262144
ACTIVE_JSON_MAX = 262144
LOG_HEAD_MAX = 8192
TRACE_CHUNK_MAX = 8388608
TRACE_LINE_SKIP_MAX = 33554432
TRACE_TEXT_MAX = 16384
TRACE_MAX_EVENTS = 1500
UUID_RE = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
SKIP_LINE_RE = re.compile(rb'^\s*\{.{0,180}"type"\s*:\s*"(world_state|session_meta)"')
USER_BOILERPLATE_PREFIXES = (
    "<environment_context>",
    "<permissions",
    "<collaboration_mode>",
    "<user_instructions>",
    "<skill>",
    "<agents",
    "# agents.md instructions",
)
CSP = ("default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; "
       "img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
NATIVE_CACHE = {}
SESSION_FILE_CACHE = {}


def unc_share_root(p):
    if os.name != "nt" or not p:
        return ""
    norm = str(p).replace("/", "\\")
    low = norm.lower()
    if low.startswith("\\\\?\\unc\\") or low.startswith("\\\\.\\unc\\"):
        rest = norm[8:]
    elif norm.startswith("\\\\") and not (low.startswith("\\\\?\\") or low.startswith("\\\\.\\")):
        rest = norm[2:]
    else:
        return ""
    parts = [part for part in rest.split("\\") if part]
    if len(parts) < 2:
        return "\\\\" + rest.lower()
    return "\\\\" + parts[0].lower() + "\\" + parts[1].lower()


def to_native(path):
    # Git Bash / Cygwin record POSIX paths (/tmp/..., /c/...) that native Windows Python cannot open.
    if os.name != "nt" or not path.startswith("/") or path.startswith("//"):
        return path
    if path not in NATIVE_CACHE:
        if cygpath_bin and os.path.isabs(cygpath_bin):
            try:
                NATIVE_CACHE[path] = subprocess.check_output([cygpath_bin, "-w", path]).decode("utf-8").strip() or path
            except Exception:
                NATIVE_CACHE[path] = path
        else:
            NATIVE_CACHE[path] = path
    return NATIVE_CACHE[path]


audit_dir = to_native(raw_audit_dir)
audit_file = to_native(raw_audit_file)
active_dir = os.path.join(audit_dir, "active")
viewer_html = to_native(raw_viewer_html)
sessions_dir = to_native(raw_sessions_dir) if sessions_enabled else ""
sessions_unc_root = unc_share_root(sessions_dir) if sessions_dir else ""
audit_unc_root = unc_share_root(audit_dir)
audit_real = os.path.realpath(audit_dir)
audit_prefix_exact = audit_real if audit_real.endswith(os.sep) else audit_real + os.sep
bound = {"port": base_port}


def is_foreign_unc(path):
    if os.name != "nt" or not path:
        return False
    share = unc_share_root(path)
    return bool(share) and share != audit_unc_root


def read_bytes(path, max_bytes=0, from_tail=False):
    with open(path, "rb") as fh:
        fh.seek(0, os.SEEK_END)
        size = fh.tell()
        take = max_bytes if (max_bytes > 0 and size > max_bytes) else size
        fh.seek(size - take if from_tail else 0)
        return fh.read(take), take < size


def same_audit_dir(other):
    if not other:
        return False
    raw = str(other)
    if is_foreign_unc(raw):
        return False
    native = to_native(raw)
    if is_foreign_unc(native):
        return False
    other_real = os.path.realpath(native)
    if other_real == audit_real:
        return True
    try:
        return os.path.isdir(audit_real) and os.path.isdir(other_real) and os.path.samefile(other_real, audit_real)
    except OSError:
        return False


def is_within_audit_dir(real_path):
    if real_path.startswith(audit_prefix_exact):
        return True
    if not os.path.isdir(audit_real):
        return False
    cur = os.path.dirname(real_path)
    while True:
        try:
            if os.path.samefile(cur, audit_real):
                return True
        except OSError:
            return False
        parent = os.path.dirname(cur)
        if parent == cur:
            return False
        cur = parent


def read_snapshot(path, max_bytes, from_tail=False):
    res = {"text": "", "truncated": False, "exists": False}
    if not path or is_foreign_unc(path):
        return res
    native = to_native(path)
    if is_foreign_unc(native):
        return res
    real = os.path.realpath(native)
    # Only serve files that resolve inside the audit directory (symlinks are resolved first).
    if not is_within_audit_dir(real) or not os.path.isfile(real):
        return res
    data, truncated = read_bytes(real, max_bytes, from_tail)
    text = data.decode("utf-8", "replace")
    if text.startswith("\ufeff"):
        text = text[1:]
    if from_tail and truncated and "\n" in text:
        text = text.split("\n", 1)[1]
    res.update(text=text, truncated=truncated, exists=True)
    return res


def find_record(run_id):
    if not os.path.isfile(audit_file):
        return None
    found = None
    data, _ = read_bytes(audit_file)
    text = data.decode("utf-8", "replace")
    if text.startswith("\ufeff"):
        text = text[1:]
    for line in text.split("\n"):
        if run_id not in line:
            continue
        try:
            rec = json.loads(line)
        except ValueError:
            continue
        if isinstance(rec, dict) and rec.get("run_id") == run_id:
            found = rec
    return found


def valid_run_id(value):
    return bool(value) and re.fullmatch(r"[A-Za-z0-9._-]{1,128}", value) is not None


def valid_uuid(value):
    return bool(value) and UUID_RE.fullmatch(str(value).strip()) is not None


def parse_pos_int(value):
    if isinstance(value, bool):
        return 0
    try:
        n = int(value)
        return n if n > 0 else 0
    except Exception:
        return 0


def pid_alive(pid):
    p = parse_pos_int(pid)
    if p <= 0:
        return False
    if os.name == "nt":
        try:
            k32 = ctypes.windll.kernel32
            h = k32.OpenProcess(0x1000, False, p)
            if not h:
                return ctypes.GetLastError() == 5
            try:
                code = ctypes.c_ulong(0)
                if k32.GetExitCodeProcess(h, ctypes.byref(code)):
                    return code.value == 259
                return False
            finally:
                k32.CloseHandle(h)
        except Exception:
            pass
    try:
        os.kill(p, 0)
        return True
    except PermissionError:
        return True
    except OSError as exc:
        return exc.errno == errno.EPERM


def record_alive(rec):
    if not isinstance(rec, dict):
        return False
    return pid_alive(rec.get("wrapper_pid")) or pid_alive(rec.get("child_pid"))


def ledger_run_ids():
    ids = set()
    if not os.path.isfile(audit_file):
        return ids
    try:
        data, _ = read_bytes(audit_file)
        text = data.decode("utf-8", "replace")
        if text.startswith("\ufeff"):
            text = text[1:]
        for line in text.split("\n"):
            if '"run_id"' not in line:
                continue
            try:
                rec = json.loads(line)
            except ValueError:
                continue
            if isinstance(rec, dict) and isinstance(rec.get("run_id"), str):
                ids.add(rec["run_id"])
    except OSError:
        pass
    return ids


def load_active_file(path, expected_id=None):
    if not path or os.path.islink(path):
        return None
    real = os.path.realpath(path)
    if not is_within_audit_dir(real) or not os.path.isfile(real):
        return None
    try:
        if os.path.getsize(real) > ACTIVE_JSON_MAX:
            return None
        data, _ = read_bytes(real, ACTIVE_JSON_MAX)
        text = data.decode("utf-8", "replace")
        if text.startswith("\ufeff"):
            text = text[1:]
        rec = json.loads(text)
    except (OSError, ValueError):
        return None
    if not isinstance(rec, dict):
        return None
    rid = rec.get("run_id")
    if not isinstance(rid, str) or not valid_run_id(rid):
        return None
    if expected_id is not None and rid != expected_id:
        return None
    rec["status"] = "running"
    return rec


def list_active_runs():
    # Intentionally reads only tiny active/*.json manifests (never raw.log or session rollouts).
    runs = []
    stale = 0
    if not os.path.isdir(active_dir) or os.path.islink(active_dir):
        return runs, stale
    active_real = os.path.realpath(active_dir)
    if not is_within_audit_dir(active_real):
        return runs, stale
    done_ids = ledger_run_ids()
    try:
        entries = os.listdir(active_real)
    except OSError:
        return runs, stale
    for name in entries:
        if name.startswith(".") or not name.endswith(".json"):
            continue
        stem = name[:-5]
        if not valid_run_id(stem):
            continue
        if stem in done_ids:
            continue
        rec = load_active_file(os.path.join(active_real, name), stem)
        if rec is None:
            continue
        if not record_alive(rec):
            stale += 1
            continue
        runs.append(rec)
    runs.sort(key=lambda r: (str(r.get("started_at") or ""), str(r.get("run_id") or "")), reverse=True)
    return runs, stale


def find_active_record(run_id):
    if not valid_run_id(run_id) or not os.path.isdir(active_dir) or os.path.islink(active_dir):
        return None
    active_real = os.path.realpath(active_dir)
    if not is_within_audit_dir(active_real):
        return None
    return load_active_file(os.path.join(active_real, run_id + ".json"), run_id)


def peek_log_header(rec):
    meta = {
        "session_id": str(rec.get("session_id") or rec.get("resumed_session_id") or ""),
        "effective_model": str(rec.get("effective_model") or rec.get("requested_model") or ""),
        "effective_effort": str(rec.get("effective_effort") or rec.get("requested_effort") or ""),
        "effective_cwd": str(rec.get("effective_cwd") or rec.get("cwd") or ""),
        "sandbox": str(rec.get("sandbox") or ""),
    }
    found = {}
    for field in ("err_file", "log_file"):
        p = str(rec.get(field) or "")
        if not p:
            continue
        snap = read_snapshot(p, LOG_HEAD_MAX, False)
        if not snap["exists"] or not snap["text"]:
            continue
        for raw_line in snap["text"].splitlines():
            line = raw_line.rstrip("\r")
            low = line.lower()
            if "session_id" not in found and low.startswith("session id:"):
                v = line.split(":", 1)[1].strip()
                if valid_uuid(v):
                    found["session_id"] = v
            elif "effective_cwd" not in found and low.startswith("workdir:"):
                v = line.split(":", 1)[1].strip()
                if v:
                    found["effective_cwd"] = v
            elif "effective_model" not in found and low.startswith("model:"):
                v = line.split(":", 1)[1].strip()
                if v:
                    found["effective_model"] = v
            elif "effective_effort" not in found and low.startswith("reasoning effort:"):
                v = line.split(":", 1)[1].strip()
                if v:
                    found["effective_effort"] = v
            elif "sandbox" not in found and low.startswith("sandbox:"):
                v = line.split(":", 1)[1].strip()
                if v:
                    found["sandbox"] = v
    meta.update(found)
    return meta


def read_active_log(rec):
    log_snap = read_snapshot(str(rec.get("log_file") or ""), LOG_TAIL_MAX, True)
    err_path = str(rec.get("err_file") or "")
    if not err_path:
        return log_snap
    err_snap = read_snapshot(err_path, LOG_TAIL_MAX, True)
    if not err_snap["exists"] or not err_snap["text"]:
        return log_snap
    if not log_snap["exists"] or not log_snap["text"]:
        return err_snap
    combined = err_snap["text"]
    if not combined.endswith("\n"):
        combined += "\n"
    combined += log_snap["text"]
    trunc = err_snap["truncated"] or log_snap["truncated"]
    encoded = combined.encode("utf-8", "replace")
    if len(encoded) > LOG_TAIL_MAX:
        combined = encoded[-LOG_TAIL_MAX:].decode("utf-8", "replace")
        if "\n" in combined:
            combined = combined.split("\n", 1)[1]
        trunc = True
    return {"text": combined, "truncated": trunc, "exists": True}


def is_within_dir(real_path, root_real):
    prefix = root_real if root_real.endswith(os.sep) else root_real + os.sep
    if real_path.startswith(prefix):
        return True
    if not os.path.isdir(root_real):
        return False
    cur = os.path.dirname(real_path)
    while True:
        try:
            if os.path.samefile(cur, root_real):
                return True
        except OSError:
            return False
        parent = os.path.dirname(cur)
        if parent == cur:
            return False
        cur = parent


def safe_session_file(candidate, sess_real):
    if not candidate or os.path.islink(candidate):
        return ""
    if os.name == "nt":
        share = unc_share_root(candidate)
        if share and share != sessions_unc_root:
            return ""
    try:
        real = os.path.realpath(candidate)
    except OSError:
        return ""
    if not is_within_dir(real, sess_real) or not os.path.isfile(real):
        return ""
    # Reject any symlinked ancestor between sess_real and candidate.
    cur = os.path.dirname(candidate)
    while cur and cur != sess_real:
        if os.path.islink(cur):
            return ""
        try:
            if os.path.samefile(cur, sess_real):
                break
        except OSError:
            return ""
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent
    return real


def match_rollout_in_dir(dir_path, suffix_low, sess_real):
    if not os.path.isdir(dir_path) or os.path.islink(dir_path):
        return ""
    try:
        names = sorted(os.listdir(dir_path), reverse=True)
    except OSError:
        return ""
    for name in names:
        low = name.lower()
        if low.startswith("rollout-") and low.endswith(suffix_low):
            found = safe_session_file(os.path.join(dir_path, name), sess_real)
            if found:
                return found
    return ""


def find_session_rollout(session_id, started_at=""):
    if not sessions_enabled or not sessions_dir or not valid_uuid(session_id):
        return ""
    if os.path.islink(sessions_dir) or not os.path.isdir(sessions_dir):
        return ""
    sess_real = os.path.realpath(sessions_dir)
    key = session_id.strip().lower()
    cached = SESSION_FILE_CACHE.get(key)
    if cached:
        ok = safe_session_file(cached, sess_real)
        if ok:
            return ok
        SESSION_FILE_CACHE.pop(key, None)
    suffix_low = "-" + key + ".jsonl"
    # Probe date directory hinted by started_at (+/- 1 day for UTC vs local day boundaries) first.
    if started_at and len(started_at) >= 10:
        try:
            base_day = datetime.date.fromisoformat(started_at[:10])
            for delta in (0, -1, 1):
                d = base_day + datetime.timedelta(days=delta)
                cand_dir = os.path.join(sess_real, "%04d" % d.year, "%02d" % d.month, "%02d" % d.day)
                hit = match_rollout_in_dir(cand_dir, suffix_low, sess_real)
                if hit:
                    if len(SESSION_FILE_CACHE) >= 512:
                        SESSION_FILE_CACHE.clear()
                    SESSION_FILE_CACHE[key] = hit
                    return hit
        except ValueError:
            pass
    # Check flat files directly under sessions_dir, then walk YYYY/MM/DD newest-first.
    hit = match_rollout_in_dir(sess_real, suffix_low, sess_real)
    if hit:
        SESSION_FILE_CACHE[key] = hit
        return hit
    try:
        years = sorted(os.listdir(sess_real), reverse=True)
    except OSError:
        return ""
    for yr in years:
        yp = os.path.join(sess_real, yr)
        if not os.path.isdir(yp) or os.path.islink(yp):
            continue
        try:
            months = sorted(os.listdir(yp), reverse=True)
        except OSError:
            continue
        for mo in months:
            mp = os.path.join(yp, mo)
            if not os.path.isdir(mp) or os.path.islink(mp):
                continue
            try:
                days = sorted(os.listdir(mp), reverse=True)
            except OSError:
                continue
            for dy in days:
                dp = os.path.join(mp, dy)
                hit = match_rollout_in_dir(dp, suffix_low, sess_real)
                if hit:
                    if len(SESSION_FILE_CACHE) >= 512:
                        SESSION_FILE_CACHE.clear()
                    SESSION_FILE_CACHE[key] = hit
                    return hit
    return ""


def trunc_text(text, limit=TRACE_TEXT_MAX):
    s = str(text or "")
    if len(s) > limit:
        return s[:limit], True
    return s, False


def flatten_text(val):
    if val is None:
        return ""
    if isinstance(val, str):
        return val
    if isinstance(val, list):
        parts = []
        for item in val:
            if isinstance(item, str):
                if item:
                    parts.append(item)
            elif isinstance(item, dict):
                txt = item.get("text")
                if not isinstance(txt, str):
                    txt = item.get("summary_text")
                if isinstance(txt, str) and txt:
                    parts.append(txt)
        return "\n".join(parts)
    if isinstance(val, dict):
        txt = val.get("text")
        if isinstance(txt, str):
            return txt
        try:
            return json.dumps(val, ensure_ascii=False)
        except Exception:
            return str(val)
    return str(val)


def opt_int(val):
    if isinstance(val, bool) or val is None:
        return None
    try:
        return int(val)
    except Exception:
        return None


def extract_usage(obj, ctx_win=None):
    if not isinstance(obj, dict):
        return None
    u = {
        "input": opt_int(obj.get("input_tokens")),
        "cached_input": opt_int(obj.get("cached_input_tokens")),
        "output": opt_int(obj.get("output_tokens")),
        "reasoning_output": opt_int(obj.get("reasoning_output_tokens")),
        "total": opt_int(obj.get("total_tokens")),
        "ctx_window": opt_int(ctx_win),
    }
    if all(v is None for v in u.values()):
        return None
    return u


def get_turn_id(payload):
    tid = payload.get("turn_id")
    if isinstance(tid, str) and tid:
        return tid
    meta = payload.get("internal_chat_message_metadata_passthrough")
    if isinstance(meta, dict) and isinstance(meta.get("turn_id"), str):
        return meta["turn_id"]
    return ""


def is_user_boilerplate(text):
    low = text.lstrip().lower()
    return any(low.startswith(pref) for pref in USER_BOILERPLATE_PREFIXES)


def slim_trace_line(raw_line, is_first):
    if not raw_line or SKIP_LINE_RE.match(raw_line):
        return None, None
    text = raw_line.decode("utf-8", "replace")
    if is_first and text.startswith("\ufeff"):
        text = text[1:]
    text = text.strip()
    if not text:
        return None, None
    try:
        obj = json.loads(text)
    except ValueError:
        return None, None
    if not isinstance(obj, dict):
        return None, None
    otype = obj.get("type")
    ts = str(obj.get("timestamp") or "")
    p = obj.get("payload")
    if not isinstance(p, dict):
        return None, None

    if otype == "turn_context":
        effort = str(p.get("effort") or "")
        if not effort and isinstance(p.get("collaboration_mode"), dict):
            settings = p["collaboration_mode"].get("settings")
            if isinstance(settings, dict):
                effort = str(settings.get("reasoning_effort") or "")
        return {"k": "turn_ctx", "ts": ts, "tid": get_turn_id(p), "model": str(p.get("model") or ""), "effort": effort, "cwd": str(p.get("cwd") or "")}, None

    if otype == "token_usage_record":
        u_src = p.get("thread_token_usage") if isinstance(p.get("thread_token_usage"), dict) else p.get("usage")
        u = extract_usage(u_src)
        if u and isinstance(p.get("turn_token_usage"), dict):
            u["turn_total"] = opt_int(p["turn_token_usage"].get("total_tokens"))
        return None, u

    if otype == "event_msg":
        pt = p.get("type")
        tid = get_turn_id(p)
        if pt == "task_started":
            return {"k": "turn_start", "ts": ts, "tid": tid, "ctx_window": opt_int(p.get("model_context_window"))}, None
        if pt == "task_complete":
            return {"k": "turn_end", "ts": ts, "tid": tid, "dur_ms": opt_int(p.get("duration_ms"))}, None
        if pt == "turn_aborted":
            return {"k": "turn_abort", "ts": ts, "tid": tid, "reason": str(p.get("reason") or "")}, None
        if pt == "agent_reasoning":
            rt, tr = trunc_text(str(p.get("text") or "").strip())
            if rt:
                return {"k": "reasoning", "ts": ts, "tid": tid, "text": rt, "enc": False, "trunc": tr}, None
        if pt == "token_count" and isinstance(p.get("info"), dict):
            info = p["info"]
            u_src = info.get("total_token_usage") if isinstance(info.get("total_token_usage"), dict) else info.get("last_token_usage")
            return None, extract_usage(u_src, info.get("model_context_window"))
        return None, None

    if otype == "response_item":
        pt = p.get("type")
        tid = get_turn_id(p)
        if pt == "reasoning":
            rtxt = flatten_text(p.get("summary")).strip()
            if not rtxt:
                rtxt = flatten_text(p.get("content")).strip()
            has_enc = bool(p.get("encrypted_content"))
            if rtxt or has_enc:
                rt, tr = trunc_text(rtxt)
                return {"k": "reasoning", "ts": ts, "tid": tid, "text": rt, "enc": (not rt and has_enc), "trunc": tr}, None
            return None, None
        if pt == "message":
            role = str(p.get("role") or "")
            if role not in ("assistant", "user"):
                return None, None
            mtxt = flatten_text(p.get("content")).strip()
            if not mtxt:
                return None, None
            if role == "user" and is_user_boilerplate(mtxt):
                return None, None
            mt, tr = trunc_text(mtxt)
            return {"k": "msg", "ts": ts, "tid": tid, "role": role, "phase": str(p.get("phase") or ""), "text": mt, "trunc": tr}, None
        if pt in ("function_call", "custom_tool_call"):
            raw_in = p.get("arguments") if pt == "function_call" else p.get("input")
            in_str = raw_in if isinstance(raw_in, str) else ("" if raw_in is None else json.dumps(raw_in, ensure_ascii=False))
            it, tr = trunc_text(in_str)
            cid = str(p.get("call_id") or p.get("id") or "")
            return {"k": "tool_call", "ts": ts, "tid": tid, "cid": cid, "id": str(p.get("id") or ""), "name": str(p.get("name") or "tool"), "input": it, "trunc": tr}, None
        if pt == "local_shell_call":
            act = p.get("action") if isinstance(p.get("action"), dict) else {}
            cmd = act.get("command")
            cmd_str = " ".join(str(x) for x in cmd) if isinstance(cmd, list) else str(cmd or "")
            it, tr = trunc_text(cmd_str)
            cid = str(p.get("call_id") or p.get("id") or "")
            return {"k": "tool_call", "ts": ts, "tid": tid, "cid": cid, "id": str(p.get("id") or ""), "name": "shell", "input": it, "trunc": tr}, None
        if pt == "web_search_call":
            act = p.get("action") if isinstance(p.get("action"), dict) else {}
            q = act.get("query") or p.get("query") or ""
            if not q and isinstance(act.get("queries"), list):
                q = ", ".join(str(x) for x in act["queries"])
            it, tr = trunc_text(str(q))
            cid = str(p.get("call_id") or p.get("id") or "")
            return {"k": "tool_call", "ts": ts, "tid": tid, "cid": cid, "id": str(p.get("id") or ""), "name": "web_search", "input": it, "trunc": tr}, None
        if pt in ("function_call_output", "custom_tool_call_output"):
            out_str = flatten_text(p.get("output"))
            ot, tr = trunc_text(out_str)
            cid = str(p.get("call_id") or p.get("id") or "")
            return {"k": "tool_out", "ts": ts, "tid": tid, "cid": cid, "id": str(p.get("id") or ""), "name": str(p.get("name") or ""), "output": ot, "trunc": tr}, None
    return None, None


def read_trace_chunk(file_path, offset, is_active):
    size = os.path.getsize(file_path)
    reset = False
    if offset < 0:
        offset = 0
    if offset > size:
        offset = 0
        reset = True
    if offset == size:
        return {"offset": size, "size": size, "reset": reset, "unchanged": True, "has_more": False, "events": [], "usage": None}
    events = []
    latest_usage = None
    cur_off = offset
    with open(file_path, "rb") as fh:
        fh.seek(offset)
        buf = fh.read(TRACE_CHUNK_MAX)
        nl_last = buf.rfind(b"\n")
        if nl_last < 0:
            if offset + len(buf) < size:
                # Single oversized line exceeds TRACE_CHUNK_MAX: skip forward to the next newline.
                skipped = len(buf)
                while skipped < TRACE_LINE_SKIP_MAX:
                    more = fh.read(262144)
                    if not more:
                        break
                    pos = more.find(b"\n")
                    if pos >= 0:
                        cur_off = offset + skipped + pos + 1
                        return {"offset": cur_off, "size": size, "reset": reset, "unchanged": False, "has_more": cur_off < size, "events": [], "usage": None}
                    skipped += len(more)
                cur_off = min(size, offset + skipped)
                return {"offset": cur_off, "size": size, "reset": reset, "unchanged": False, "has_more": cur_off < size, "events": [], "usage": None}
            if is_active:
                # Active run may still be writing the trailing line without a newline yet.
                return {"offset": offset, "size": size, "reset": reset, "unchanged": True, "has_more": False, "events": [], "usage": None}
            chunk = buf
        else:
            chunk = buf[:nl_last + 1]
        pos = 0
        total = len(chunk)
        while pos < total:
            nl = chunk.find(b"\n", pos)
            if nl < 0:
                raw_line = chunk[pos:]
                line_end = total
            else:
                raw_line = chunk[pos:nl]
                line_end = nl + 1
            ev, usage = slim_trace_line(raw_line, cur_off == 0)
            cur_off = offset + line_end
            pos = line_end
            if usage is not None:
                if latest_usage is None:
                    latest_usage = usage
                else:
                    for uk, uv in usage.items():
                        if uv is not None:
                            latest_usage[uk] = uv
            if ev is not None:
                events.append(ev)
                if len(events) >= TRACE_MAX_EVENTS:
                    break
    return {
        "offset": cur_off,
        "size": size,
        "reset": reset,
        "unchanged": False,
        "has_more": cur_off < size,
        "events": events,
        "usage": latest_usage,
    }


def probe_existing(port):
    conn = None
    deadline = time.monotonic() + 0.5
    try:
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=0.4)
        conn.request("GET", "/api/meta", headers={"Host": "127.0.0.1:%d" % port, "Connection": "close"})
        resp = conn.getresponse()
        if resp.status != 200:
            return False
        chunks = []
        total = 0
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return False
            if conn.sock is not None:
                conn.sock.settimeout(remaining)
            chunk = resp.read(8192)
            if not chunk:
                break
            total += len(chunk)
            if total > 65536:
                return False
            chunks.append(chunk)
        data = json.loads(b"".join(chunks).decode("utf-8", "replace"))
        return (
            isinstance(data, dict)
            and data.get("api_version") == 1
            and same_audit_dir(data.get("audit_dir"))
            and bool(data.get("sessions_enabled", False)) == sessions_enabled
        )
    except Exception:
        return False
    finally:
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass


def open_browser(target_url, detached_only=False):
    # Avoid console browsers (lynx/w3m) or X11 browser popups over SSH.
    if no_open == "1" or os.environ.get("SSH_CONNECTION") or os.environ.get("SSH_TTY"):
        return
    has_gui = sys.platform in ("darwin", "win32") or bool(os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY"))
    if not has_gui:
        return
    try:
        if sys.platform == "win32":
            os.startfile(target_url)
            return
        if sys.platform == "darwin" and os.path.isfile("/usr/bin/open"):
            subprocess.Popen(["/usr/bin/open", target_url], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            return
        xdg = shutil.which("xdg-open") if not os.environ.get("BROWSER") else None
        if xdg:
            subprocess.Popen([xdg, target_url], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            return
        if not detached_only:
            webbrowser.open(target_url)
        else:
            subprocess.Popen([sys.executable, "-c", "import sys,webbrowser; webbrowser.open(sys.argv[1])", target_url], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    except Exception:
        sys.stderr.write("warning: unable to open a browser automatically; visit %s\n" % target_url)


class Handler(http.server.BaseHTTPRequestHandler):
    server_version = "codex-worker-audit"
    sys_version = ""
    protocol_version = "HTTP/1.0"

    def log_message(self, fmt, *args):
        pass

    def _send(self, code, ctype, body, csp=None):
        self.send_response(code)
        if ctype:
            self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        if code == 405:
            self.send_header("Allow", "GET, HEAD")
        if csp:
            self.send_header("Content-Security-Policy", csp)
        self.send_header("Connection", "close")
        self.end_headers()
        if self.command != "HEAD" and body:
            self.wfile.write(body)

    def _json(self, code, obj):
        self._send(code, "application/json; charset=utf-8", json.dumps(obj, ensure_ascii=False).encode("utf-8"))

    def _host_ok(self):
        # DNS-rebinding guard: require a single loopback Host header for this exact port.
        hosts = self.headers.get_all("Host") or []
        if len(hosts) != 1:
            self._json(403, {"error": "forbidden host"})
            return False
        host = hosts[0].strip().lower()
        port = bound["port"]
        allowed = {"127.0.0.1:%d" % port, "localhost:%d" % port}
        if port == 80:
            allowed.update(("127.0.0.1", "localhost"))
        if host in allowed:
            return True
        self._json(403, {"error": "forbidden host"})
        return False

    def _not_allowed(self):
        if self._host_ok():
            self._json(405, {"error": "method not allowed"})

    do_POST = do_PUT = do_DELETE = do_PATCH = do_OPTIONS = _not_allowed

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        if not self._host_ok():
            return
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path
        if path in ("/", "/index.html"):
            body, _ = read_bytes(viewer_html)
            self._send(200, "text/html; charset=utf-8", body, CSP)
        elif path == "/api/meta":
            exists = os.path.isfile(audit_file)
            self._json(200, {
                "audit_dir": audit_dir,
                "ledger_file": audit_file,
                "exists": exists,
                "ledger_bytes": os.path.getsize(audit_file) if exists else 0,
                "sessions_enabled": sessions_enabled,
                "active_supported": True,
                "server": "audit_codex.sh",
                "script_path": os.environ.get("ACW_SERVE_SCRIPT", ""),
                "runtime": "python3",
                "api_version": 1,
            })
        elif path == "/api/ledger":
            body = read_bytes(audit_file)[0] if os.path.isfile(audit_file) else b""
            self._send(200, "application/x-ndjson; charset=utf-8", body)
        elif path == "/api/active":
            runs, stale = list_active_runs()
            self._json(200, {
                "runs": runs,
                "stale_count": stale,
                "server_time": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            })
        elif path == "/api/run":
            run_id = (urllib.parse.parse_qs(parsed.query).get("id") or [""])[0]
            if not valid_run_id(run_id):
                self._json(400, {"error": "invalid run id"})
                return
            rec = find_record(run_id)
            if rec is not None:
                self._json(200, {
                    "run_id": run_id,
                    "active": False,
                    "alive": False,
                    "max_bytes": SNAPSHOT_MAX,
                    "record": rec,
                    "prompt": read_snapshot(str(rec.get("prompt_file") or ""), SNAPSHOT_MAX),
                    "output": read_snapshot(str(rec.get("out_file") or ""), SNAPSHOT_MAX),
                    "log": read_snapshot(str(rec.get("log_file") or ""), LOG_TAIL_MAX, True),
                })
                return
            arec = find_active_record(run_id)
            if arec is None:
                self._json(404, {"error": "no audit record matched run_id '%s'" % run_id})
                return
            self._json(200, {
                "run_id": run_id,
                "active": True,
                "alive": record_alive(arec),
                "max_bytes": SNAPSHOT_MAX,
                "meta": peek_log_header(arec),
                "prompt": read_snapshot(str(arec.get("prompt_file") or ""), SNAPSHOT_MAX),
                "output": {"text": "", "truncated": False, "exists": False},
                "log": read_active_log(arec),
            })
        elif path == "/api/trace":
            qs = urllib.parse.parse_qs(parsed.query)
            run_id = (qs.get("id") or [""])[0]
            if not valid_run_id(run_id):
                self._json(400, {"error": "invalid run id"})
                return
            off_raw = (qs.get("offset") or ["0"])[0]
            if not re.fullmatch(r"[0-9]{1,15}", off_raw):
                self._json(400, {"error": "invalid offset"})
                return
            offset = int(off_raw)
            rec = find_record(run_id)
            is_active = False
            alive = False
            live_meta = None
            if rec is None:
                rec = find_active_record(run_id)
                if rec is None:
                    self._json(404, {"error": "no audit record matched run_id '%s'" % run_id})
                    return
                is_active = True
                alive = record_alive(rec)
                live_meta = peek_log_header(rec)
                sid = live_meta["session_id"]
            else:
                sid = str(rec.get("session_id") or rec.get("resumed_session_id") or "")
            if not sessions_enabled:
                self._json(200, {
                    "run_id": run_id, "active": is_active, "alive": alive,
                    "status": "running" if is_active else str(rec.get("status") or ""),
                    "enabled": False, "found": False, "reason": "disabled",
                    "session_id": sid if valid_uuid(sid) else "", "meta": live_meta,
                    "offset": 0, "size": 0, "reset": False, "unchanged": False, "has_more": False,
                    "events": [], "usage": None,
                })
                return
            if not valid_uuid(sid):
                self._json(200, {
                    "run_id": run_id, "active": is_active, "alive": alive,
                    "status": "running" if is_active else str(rec.get("status") or ""),
                    "enabled": True, "found": False, "reason": "pending_session" if is_active else "no_session",
                    "session_id": "", "meta": live_meta,
                    "offset": 0, "size": 0, "reset": False, "unchanged": False, "has_more": False,
                    "events": [], "usage": None,
                })
                return
            rollout = find_session_rollout(sid, str(rec.get("started_at") or ""))
            if not rollout:
                self._json(200, {
                    "run_id": run_id, "active": is_active, "alive": alive,
                    "status": "running" if is_active else str(rec.get("status") or ""),
                    "enabled": True, "found": False, "reason": "not_found",
                    "session_id": sid, "meta": live_meta,
                    "offset": 0, "size": 0, "reset": False, "unchanged": False, "has_more": False,
                    "events": [], "usage": None,
                })
                return
            try:
                chunk = read_trace_chunk(rollout, offset, is_active)
            except OSError:
                self._json(200, {
                    "run_id": run_id, "active": is_active, "alive": alive,
                    "status": "running" if is_active else str(rec.get("status") or ""),
                    "enabled": True, "found": False, "reason": "read_error",
                    "session_id": sid, "meta": live_meta,
                    "offset": offset, "size": 0, "reset": False, "unchanged": True, "has_more": False,
                    "events": [], "usage": None,
                })
                return
            resp_obj = {
                "run_id": run_id, "active": is_active, "alive": alive,
                "status": "running" if is_active else str(rec.get("status") or ""),
                "enabled": True, "found": True, "reason": "",
                "session_id": sid, "meta": live_meta,
            }
            resp_obj.update(chunk)
            self._json(200, resp_obj)
        elif path == "/favicon.ico":
            self._send(204, "", b"")
        else:
            self._json(404, {"error": "not found"})


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    # Allow rebinding TIME_WAIT sockets on Unix; keep False on Windows to prevent port hijacking.
    allow_reuse_address = (os.name != "nt")


BUSY_ERRNOS = {
    errno.EADDRINUSE,
    errno.EACCES,
    getattr(errno, "WSAEADDRINUSE", -1),
    getattr(errno, "WSAEACCES", -1),
}

server = None
attempts = 1 if port_explicit == "1" else 10
for offset in range(attempts):
    candidate = base_port + offset
    if candidate > 65535:
        break
    try:
        server = Server(("127.0.0.1", candidate), Handler)
        bound["port"] = candidate
        break
    except OSError as exc:
        winerr = getattr(exc, "winerror", None)
        if exc.errno not in BUSY_ERRNOS and winerr not in (10013, 10048):
            sys.stderr.write("error: unable to listen on 127.0.0.1:%d: %s\n" % (candidate, exc))
            sys.exit(1)
        if port_explicit != "1" and probe_existing(candidate):
            url = "http://127.0.0.1:%d/" % candidate
            print("Codex audit dashboard already running: " + url)
            sys.stdout.flush()
            open_browser(url, detached_only=True)
            sys.exit(0)
if server is None and port_explicit != "1":
    try:
        server = Server(("127.0.0.1", 0), Handler)
        bound["port"] = server.server_address[1]
    except OSError:
        server = None
if server is None:
    sys.stderr.write("error: unable to listen on 127.0.0.1:%d (port busy? pass --port <N>)\n" % base_port)
    sys.exit(1)

url = "http://127.0.0.1:%d/" % bound["port"]
print("Codex audit dashboard: " + url)
print("Audit ledger         : " + audit_file + ("" if os.path.isfile(audit_file) else " (not created yet)"))
print("Read-only, bound to 127.0.0.1 only. Press Ctrl+C to stop.")
sys.stdout.flush()
# Launch the browser asynchronously so a blocking opener can never stall serve_forever().
open_timer = threading.Timer(0.1, open_browser, args=(url,))
open_timer.daemon = True
open_timer.start()
try:
    server.serve_forever(poll_interval=0.25)
except KeyboardInterrupt:
    pass
finally:
    open_timer.cancel()
    server.server_close()
PY
  fi

  # Fallback when python3 is absent (or only an uninstalled macOS/Windows stub): zero-dep Node.js server.
  exec "$NODE_BIN" - "$AUDIT_DIR" "$AUDIT_FILE" "$VIEWER_HTML" "$SERVE_PORT" "$SERVE_PORT_EXPLICIT" "$NO_OPEN" "$CYGPATH_BIN" "$SESSIONS_DIR" "$NO_SESSIONS" <<'JS'
'use strict';
const cp = require('child_process');
const fs = require('fs');
const http = require('http');
const path = require('path');

const [rawAuditDir, rawAuditFile, rawViewerHtml, basePortRaw, portExplicit, noOpen, cygpathBin, rawSessionsDir, noSessionsFlag] = process.argv.slice(2);
const basePort = Number(basePortRaw);
const sessionsEnabled = noSessionsFlag !== '1' && Boolean(rawSessionsDir);
const SNAPSHOT_MAX = 2097152;
const LOG_TAIL_MAX = 262144;
const ACTIVE_JSON_MAX = 262144;
const LOG_HEAD_MAX = 8192;
const TRACE_CHUNK_MAX = 8388608;
const TRACE_LINE_SKIP_MAX = 33554432;
const TRACE_TEXT_MAX = 16384;
const TRACE_MAX_EVENTS = 1500;
const RUN_ID_RE = /^[A-Za-z0-9._-]{1,128}$/;
const UUID_RE = /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/;
const SKIP_LINE_RE = /^\s*\{.{0,180}"type"\s*:\s*"(world_state|session_meta)"/;
const USER_BOILERPLATE_PREFIXES = [
  '<environment_context>', '<permissions', '<collaboration_mode>',
  '<user_instructions>', '<skill>', '<agents', '# agents.md instructions',
];
const CSP = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; " +
  "img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";
const nativeCache = Object.create(null);
const sessionFileCache = new Map();

function uncShareRoot(p) {
  if (process.platform !== 'win32' || !p) return '';
  const norm = String(p).replace(/\//g, '\\');
  const low = norm.toLowerCase();
  let rest = '';
  if (low.startsWith('\\\\?\\unc\\') || low.startsWith('\\\\.\\unc\\')) rest = norm.slice(8);
  else if (norm.startsWith('\\\\') && !low.startsWith('\\\\?\\') && !low.startsWith('\\\\.\\')) rest = norm.slice(2);
  else return '';
  const parts = rest.split('\\').filter(Boolean);
  if (parts.length < 2) return '\\\\' + rest.toLowerCase();
  return '\\\\' + parts[0].toLowerCase() + '\\' + parts[1].toLowerCase();
}

function toNative(p) {
  if (process.platform !== 'win32' || !p.startsWith('/') || p.startsWith('//')) return p;
  if (!(p in nativeCache)) {
    if (cygpathBin && path.isAbsolute(cygpathBin)) {
      try {
        nativeCache[p] = cp.execFileSync(cygpathBin, ['-w', p], { encoding: 'utf8' }).trim() || p;
      } catch (_) {
        nativeCache[p] = p;
      }
    } else {
      nativeCache[p] = p;
    }
  }
  return nativeCache[p];
}

function realOrAbs(p) {
  try { return fs.realpathSync(p); } catch (_) { return path.resolve(p); }
}

function sameFile(a, b) {
  try {
    const sa = fs.statSync(a, { bigint: true });
    const sb = fs.statSync(b, { bigint: true });
    return sa.ino !== 0n && sa.dev === sb.dev && sa.ino === sb.ino;
  } catch (_) {
    return false;
  }
}

const auditDir = toNative(rawAuditDir);
const auditFile = toNative(rawAuditFile);
const activeDir = path.join(auditDir, 'active');
const viewerHtml = toNative(rawViewerHtml);
const sessionsDir = sessionsEnabled ? toNative(rawSessionsDir) : '';
const sessionsUncRoot = sessionsDir ? uncShareRoot(sessionsDir) : '';
const auditUncRoot = uncShareRoot(auditDir);
const auditReal = realOrAbs(auditDir);
const auditPrefixExact = auditReal.endsWith(path.sep) ? auditReal : auditReal + path.sep;
let boundPort = basePort;

function isForeignUnc(p) {
  if (process.platform !== 'win32' || !p) return false;
  const share = uncShareRoot(p);
  return Boolean(share) && share !== auditUncRoot;
}

function isFile(p) {
  try { return fs.statSync(p).isFile(); } catch (_) { return false; }
}

function isDir(p) {
  try { return fs.statSync(p).isDirectory(); } catch (_) { return false; }
}

function sameAuditDir(other) {
  if (!other) return false;
  const raw = String(other);
  if (isForeignUnc(raw)) return false;
  const native = toNative(raw);
  if (isForeignUnc(native)) return false;
  const otherReal = realOrAbs(native);
  if (otherReal === auditReal) return true;
  return isDir(auditReal) && isDir(otherReal) && sameFile(otherReal, auditReal);
}

function isWithinAuditDir(realPath) {
  if (realPath.startsWith(auditPrefixExact)) return true;
  if (!isDir(auditReal)) return false;
  let cur = path.dirname(realPath);
  while (true) {
    if (sameFile(cur, auditReal)) return true;
    const parent = path.dirname(cur);
    if (parent === cur) return false;
    cur = parent;
  }
}

function readBytes(filePath, maxBytes, fromTail) {
  const fd = fs.openSync(filePath, 'r');
  try {
    const size = fs.fstatSync(fd).size;
    const take = (maxBytes > 0 && size > maxBytes) ? maxBytes : size;
    const offset = (fromTail && take < size) ? (size - take) : 0;
    const buf = Buffer.allocUnsafe(take);
    let read = 0;
    while (read < take) {
      const n = fs.readSync(fd, buf, read, take - read, offset + read);
      if (n <= 0) break;
      read += n;
    }
    return { buf: read < take ? buf.subarray(0, read) : buf, truncated: take < size };
  } finally {
    fs.closeSync(fd);
  }
}

function readSnapshot(rawPath, maxBytes, fromTail) {
  const res = { text: '', truncated: false, exists: false };
  if (!rawPath || isForeignUnc(rawPath)) return res;
  const native = toNative(rawPath);
  if (isForeignUnc(native)) return res;
  let real;
  try { real = fs.realpathSync(native); } catch (_) { return res; }
  if (!isWithinAuditDir(real) || !isFile(real)) return res;
  const data = readBytes(real, maxBytes, fromTail);
  let text = data.buf.toString('utf8');
  if (text.charCodeAt(0) === 0xFEFF) text = text.slice(1);
  if (fromTail && data.truncated) {
    const nl = text.indexOf('\n');
    if (nl >= 0) text = text.slice(nl + 1);
  }
  return { text, truncated: data.truncated, exists: true };
}

function findRecord(runId) {
  if (!isFile(auditFile)) return null;
  let found = null;
  let rawText = readBytes(auditFile, 0, false).buf.toString('utf8');
  if (rawText.charCodeAt(0) === 0xFEFF) rawText = rawText.slice(1);
  const lines = rawText.split('\n');
  for (const line of lines) {
    if (!line.includes(runId)) continue;
    let rec;
    try { rec = JSON.parse(line); } catch (_) { continue; }
    if (rec && typeof rec === 'object' && !Array.isArray(rec) && rec.run_id === runId) found = rec;
  }
  return found;
}

function isSymlink(p) {
  try { return fs.lstatSync(p).isSymbolicLink(); } catch (_) { return false; }
}

function validRunId(v) {
  return typeof v === 'string' && RUN_ID_RE.test(v);
}

function validUuid(v) {
  return typeof v === 'string' && UUID_RE.test(v.trim());
}

function parsePosInt(v) {
  if (typeof v === 'boolean' || v === null || v === undefined) return 0;
  const n = Number(v);
  return Number.isInteger(n) && n > 0 ? n : 0;
}

function pidAlive(pid) {
  const p = parsePosInt(pid);
  if (p <= 0) return false;
  try { process.kill(p, 0); return true; } catch (e) { return Boolean(e && e.code === 'EPERM'); }
}

function recordAlive(rec) {
  if (!rec || typeof rec !== 'object') return false;
  return pidAlive(rec.wrapper_pid) || pidAlive(rec.child_pid);
}

function ledgerRunIds() {
  const ids = new Set();
  if (!isFile(auditFile)) return ids;
  try {
    let rawText = readBytes(auditFile, 0, false).buf.toString('utf8');
    if (rawText.charCodeAt(0) === 0xFEFF) rawText = rawText.slice(1);
    for (const line of rawText.split('\n')) {
      if (!line.includes('"run_id"')) continue;
      try {
        const rec = JSON.parse(line);
        if (rec && typeof rec === 'object' && !Array.isArray(rec) && typeof rec.run_id === 'string') ids.add(rec.run_id);
      } catch (_) {}
    }
  } catch (_) {}
  return ids;
}

function loadActiveFile(filePath, expectedId) {
  if (!filePath || isSymlink(filePath)) return null;
  let real;
  try { real = fs.realpathSync(filePath); } catch (_) { return null; }
  if (!isWithinAuditDir(real) || !isFile(real)) return null;
  let rec;
  try {
    if (fs.statSync(real).size > ACTIVE_JSON_MAX) return null;
    let text = readBytes(real, ACTIVE_JSON_MAX, false).buf.toString('utf8');
    if (text.charCodeAt(0) === 0xFEFF) text = text.slice(1);
    rec = JSON.parse(text);
  } catch (_) { return null; }
  if (!rec || typeof rec !== 'object' || Array.isArray(rec)) return null;
  if (!validRunId(rec.run_id)) return null;
  if (expectedId !== null && expectedId !== undefined && rec.run_id !== expectedId) return null;
  rec.status = 'running';
  return rec;
}

function listActiveRuns() {
  // Intentionally reads only tiny active/*.json manifests (never raw.log or session rollouts).
  const runs = [];
  let stale = 0;
  if (!isDir(activeDir) || isSymlink(activeDir)) return { runs, stale };
  let activeReal;
  try { activeReal = fs.realpathSync(activeDir); } catch (_) { return { runs, stale }; }
  if (!isWithinAuditDir(activeReal)) return { runs, stale };
  const doneIds = ledgerRunIds();
  let entries;
  try { entries = fs.readdirSync(activeReal); } catch (_) { return { runs, stale }; }
  for (const name of entries) {
    if (name.startsWith('.') || !name.endsWith('.json')) continue;
    const stem = name.slice(0, -5);
    if (!validRunId(stem) || doneIds.has(stem)) continue;
    const rec = loadActiveFile(path.join(activeReal, name), stem);
    if (!rec) continue;
    if (!recordAlive(rec)) { stale++; continue; }
    runs.push(rec);
  }
  runs.sort((a, b) => {
    const sa = String(a.started_at || ''), sb = String(b.started_at || '');
    if (sa !== sb) return sa < sb ? 1 : -1;
    const ra = String(a.run_id || ''), rb = String(b.run_id || '');
    return ra < rb ? 1 : (ra > rb ? -1 : 0);
  });
  return { runs, stale };
}

function findActiveRecord(runId) {
  if (!validRunId(runId) || !isDir(activeDir) || isSymlink(activeDir)) return null;
  let activeReal;
  try { activeReal = fs.realpathSync(activeDir); } catch (_) { return null; }
  if (!isWithinAuditDir(activeReal)) return null;
  return loadActiveFile(path.join(activeReal, runId + '.json'), runId);
}

function peekLogHeader(rec) {
  const meta = {
    session_id: String(rec.session_id || rec.resumed_session_id || ''),
    effective_model: String(rec.effective_model || rec.requested_model || ''),
    effective_effort: String(rec.effective_effort || rec.requested_effort || ''),
    effective_cwd: String(rec.effective_cwd || rec.cwd || ''),
    sandbox: String(rec.sandbox || ''),
  };
  const found = Object.create(null);
  for (const field of ['err_file', 'log_file']) {
    const p = String(rec[field] || '');
    if (!p) continue;
    const snap = readSnapshot(p, LOG_HEAD_MAX, false);
    if (!snap.exists || !snap.text) continue;
    for (const rawLine of snap.text.split(/\r?\n/)) {
      const low = rawLine.toLowerCase();
      const ci = rawLine.indexOf(':');
      if (ci < 0) continue;
      const v = rawLine.slice(ci + 1).trim();
      if (!('session_id' in found) && low.startsWith('session id:') && validUuid(v)) found.session_id = v;
      else if (!('effective_cwd' in found) && low.startsWith('workdir:') && v) found.effective_cwd = v;
      else if (!('effective_model' in found) && low.startsWith('model:') && v) found.effective_model = v;
      else if (!('effective_effort' in found) && low.startsWith('reasoning effort:') && v) found.effective_effort = v;
      else if (!('sandbox' in found) && low.startsWith('sandbox:') && v) found.sandbox = v;
    }
  }
  return Object.assign(meta, found);
}

function readActiveLog(rec) {
  const logSnap = readSnapshot(String(rec.log_file || ''), LOG_TAIL_MAX, true);
  const errPath = String(rec.err_file || '');
  if (!errPath) return logSnap;
  const errSnap = readSnapshot(errPath, LOG_TAIL_MAX, true);
  if (!errSnap.exists || !errSnap.text) return logSnap;
  if (!logSnap.exists || !logSnap.text) return errSnap;
  let combined = errSnap.text + (errSnap.text.endsWith('\n') ? '' : '\n') + logSnap.text;
  let trunc = errSnap.truncated || logSnap.truncated;
  const buf = Buffer.from(combined, 'utf8');
  if (buf.length > LOG_TAIL_MAX) {
    combined = buf.subarray(buf.length - LOG_TAIL_MAX).toString('utf8');
    const nl = combined.indexOf('\n');
    if (nl >= 0) combined = combined.slice(nl + 1);
    trunc = true;
  }
  return { text: combined, truncated: trunc, exists: true };
}

function isWithinDir(realPath, rootReal) {
  const prefix = rootReal.endsWith(path.sep) ? rootReal : rootReal + path.sep;
  if (realPath.startsWith(prefix)) return true;
  if (!isDir(rootReal)) return false;
  let cur = path.dirname(realPath);
  while (true) {
    if (sameFile(cur, rootReal)) return true;
    const parent = path.dirname(cur);
    if (parent === cur) return false;
    cur = parent;
  }
}

function safeSessionFile(candidate, sessReal) {
  if (!candidate || isSymlink(candidate)) return '';
  if (process.platform === 'win32') {
    const share = uncShareRoot(candidate);
    if (share && share !== sessionsUncRoot) return '';
  }
  let real;
  try { real = fs.realpathSync(candidate); } catch (_) { return ''; }
  if (!isWithinDir(real, sessReal) || !isFile(real)) return '';
  let cur = path.dirname(candidate);
  while (cur && cur !== sessReal) {
    if (isSymlink(cur)) return '';
    if (sameFile(cur, sessReal)) break;
    const parent = path.dirname(cur);
    if (parent === cur) break;
    cur = parent;
  }
  return real;
}

function matchRolloutInDir(dirPath, suffixLow, sessReal) {
  if (!isDir(dirPath) || isSymlink(dirPath)) return '';
  let names;
  try { names = fs.readdirSync(dirPath).sort().reverse(); } catch (_) { return ''; }
  for (const name of names) {
    const low = name.toLowerCase();
    if (low.startsWith('rollout-') && low.endsWith(suffixLow)) {
      const hit = safeSessionFile(path.join(dirPath, name), sessReal);
      if (hit) return hit;
    }
  }
  return '';
}

function findSessionRollout(sessionId, startedAt) {
  if (!sessionsEnabled || !sessionsDir || !validUuid(sessionId)) return '';
  if (isSymlink(sessionsDir) || !isDir(sessionsDir)) return '';
  let sessReal;
  try { sessReal = fs.realpathSync(sessionsDir); } catch (_) { return ''; }
  const key = sessionId.trim().toLowerCase();
  const cached = sessionFileCache.get(key);
  if (cached) {
    const ok = safeSessionFile(cached, sessReal);
    if (ok) return ok;
    sessionFileCache.delete(key);
  }
  const cacheSet = (hit) => {
    if (sessionFileCache.size >= 512) sessionFileCache.clear();
    sessionFileCache.set(key, hit);
    return hit;
  };
  const suffixLow = `-${key}.jsonl`;
  if (startedAt && startedAt.length >= 10) {
    const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(startedAt);
    if (m) {
      const baseMs = Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]));
      for (const delta of [0, -1, 1]) {
        const d = new Date(baseMs + delta * 86400000);
        const y = String(d.getUTCFullYear()).padStart(4, '0');
        const mo = String(d.getUTCMonth() + 1).padStart(2, '0');
        const dy = String(d.getUTCDate()).padStart(2, '0');
        const hit = matchRolloutInDir(path.join(sessReal, y, mo, dy), suffixLow, sessReal);
        if (hit) return cacheSet(hit);
      }
    }
  }
  let hit = matchRolloutInDir(sessReal, suffixLow, sessReal);
  if (hit) return cacheSet(hit);
  let years;
  try { years = fs.readdirSync(sessReal).sort().reverse(); } catch (_) { return ''; }
  for (const yr of years) {
    const yp = path.join(sessReal, yr);
    if (!isDir(yp) || isSymlink(yp)) continue;
    let months;
    try { months = fs.readdirSync(yp).sort().reverse(); } catch (_) { continue; }
    for (const mo of months) {
      const mp = path.join(yp, mo);
      if (!isDir(mp) || isSymlink(mp)) continue;
      let days;
      try { days = fs.readdirSync(mp).sort().reverse(); } catch (_) { continue; }
      for (const dy of days) {
        hit = matchRolloutInDir(path.join(mp, dy), suffixLow, sessReal);
        if (hit) return cacheSet(hit);
      }
    }
  }
  return '';
}

function truncText(val, limit = TRACE_TEXT_MAX) {
  const s = val === null || val === undefined ? '' : String(val);
  if (s.length > limit) return [s.slice(0, limit), true];
  return [s, false];
}

function flattenText(val) {
  if (val === null || val === undefined) return '';
  if (typeof val === 'string') return val;
  if (Array.isArray(val)) {
    const parts = [];
    for (const item of val) {
      if (typeof item === 'string') { if (item) parts.push(item); }
      else if (item && typeof item === 'object') {
        const txt = typeof item.text === 'string' ? item.text : (typeof item.summary_text === 'string' ? item.summary_text : '');
        if (txt) parts.push(txt);
      }
    }
    return parts.join('\n');
  }
  if (typeof val === 'object') {
    if (typeof val.text === 'string') return val.text;
    try { return JSON.stringify(val); } catch (_) { return String(val); }
  }
  return String(val);
}

function optInt(val) {
  if (typeof val === 'boolean' || val === null || val === undefined) return null;
  const n = Number(val);
  return Number.isFinite(n) ? Math.trunc(n) : null;
}

function extractUsage(obj, ctxWin) {
  if (!obj || typeof obj !== 'object' || Array.isArray(obj)) return null;
  const u = {
    input: optInt(obj.input_tokens),
    cached_input: optInt(obj.cached_input_tokens),
    output: optInt(obj.output_tokens),
    reasoning_output: optInt(obj.reasoning_output_tokens),
    total: optInt(obj.total_tokens),
    ctx_window: optInt(ctxWin),
  };
  return Object.values(u).every((v) => v === null) ? null : u;
}

function getTurnId(p) {
  if (typeof p.turn_id === 'string' && p.turn_id) return p.turn_id;
  const m = p.internal_chat_message_metadata_passthrough;
  return (m && typeof m === 'object' && typeof m.turn_id === 'string') ? m.turn_id : '';
}

function isUserBoilerplate(text) {
  const low = text.trimStart().toLowerCase();
  return USER_BOILERPLATE_PREFIXES.some((pref) => low.startsWith(pref));
}

function slimTraceLine(rawBuf, isFirst) {
  if (!rawBuf || rawBuf.length === 0) return [null, null];
  const head = rawBuf.subarray(0, Math.min(rawBuf.length, 240)).toString('utf8');
  if (SKIP_LINE_RE.test(head)) return [null, null];
  let text = rawBuf.toString('utf8');
  if (isFirst && text.charCodeAt(0) === 0xFEFF) text = text.slice(1);
  text = text.trim();
  if (!text) return [null, null];
  let obj;
  try { obj = JSON.parse(text); } catch (_) { return [null, null]; }
  if (!obj || typeof obj !== 'object' || Array.isArray(obj)) return [null, null];
  const otype = obj.type;
  const ts = String(obj.timestamp || '');
  const p = obj.payload;
  if (!p || typeof p !== 'object' || Array.isArray(p)) return [null, null];

  if (otype === 'turn_context') {
    let effort = String(p.effort || '');
    if (!effort && p.collaboration_mode && p.collaboration_mode.settings) {
      effort = String(p.collaboration_mode.settings.reasoning_effort || '');
    }
    return [{ k: 'turn_ctx', ts, tid: getTurnId(p), model: String(p.model || ''), effort, cwd: String(p.cwd || '') }, null];
  }
  if (otype === 'token_usage_record') {
    const uSrc = (p.thread_token_usage && typeof p.thread_token_usage === 'object') ? p.thread_token_usage : p.usage;
    const u = extractUsage(uSrc, null);
    if (u && p.turn_token_usage && typeof p.turn_token_usage === 'object') u.turn_total = optInt(p.turn_token_usage.total_tokens);
    return [null, u];
  }
  if (otype === 'event_msg') {
    const pt = p.type;
    const tid = getTurnId(p);
    if (pt === 'task_started') return [{ k: 'turn_start', ts, tid, ctx_window: optInt(p.model_context_window) }, null];
    if (pt === 'task_complete') return [{ k: 'turn_end', ts, tid, dur_ms: optInt(p.duration_ms) }, null];
    if (pt === 'turn_aborted') return [{ k: 'turn_abort', ts, tid, reason: String(p.reason || '') }, null];
    if (pt === 'agent_reasoning') {
      const [rt, tr] = truncText(String(p.text || '').trim());
      if (rt) return [{ k: 'reasoning', ts, tid, text: rt, enc: false, trunc: tr }, null];
    }
    if (pt === 'token_count' && p.info && typeof p.info === 'object') {
      const uSrc = (p.info.total_token_usage && typeof p.info.total_token_usage === 'object') ? p.info.total_token_usage : p.info.last_token_usage;
      return [null, extractUsage(uSrc, p.info.model_context_window)];
    }
    return [null, null];
  }
  if (otype === 'response_item') {
    const pt = p.type;
    const tid = getTurnId(p);
    if (pt === 'reasoning') {
      let rtxt = flattenText(p.summary).trim();
      if (!rtxt) rtxt = flattenText(p.content).trim();
      const hasEnc = Boolean(p.encrypted_content);
      if (rtxt || hasEnc) {
        const [rt, tr] = truncText(rtxt);
        return [{ k: 'reasoning', ts, tid, text: rt, enc: !rt && hasEnc, trunc: tr }, null];
      }
      return [null, null];
    }
    if (pt === 'message') {
      const role = String(p.role || '');
      if (role !== 'assistant' && role !== 'user') return [null, null];
      const mtxt = flattenText(p.content).trim();
      if (!mtxt) return [null, null];
      if (role === 'user' && isUserBoilerplate(mtxt)) return [null, null];
      const [mt, tr] = truncText(mtxt);
      return [{ k: 'msg', ts, tid, role, phase: String(p.phase || ''), text: mt, trunc: tr }, null];
    }
    if (pt === 'function_call' || pt === 'custom_tool_call') {
      const rawIn = pt === 'function_call' ? p.arguments : p.input;
      const inStr = typeof rawIn === 'string' ? rawIn : (rawIn === null || rawIn === undefined ? '' : JSON.stringify(rawIn));
      const [it, tr] = truncText(inStr);
      const cid = String(p.call_id || p.id || '');
      return [{ k: 'tool_call', ts, tid, cid, id: String(p.id || ''), name: String(p.name || 'tool'), input: it, trunc: tr }, null];
    }
    if (pt === 'local_shell_call') {
      const act = (p.action && typeof p.action === 'object') ? p.action : {};
      const cmdStr = Array.isArray(act.command) ? act.command.map(String).join(' ') : String(act.command || '');
      const [it, tr] = truncText(cmdStr);
      const cid = String(p.call_id || p.id || '');
      return [{ k: 'tool_call', ts, tid, cid, id: String(p.id || ''), name: 'shell', input: it, trunc: tr }, null];
    }
    if (pt === 'web_search_call') {
      const act = (p.action && typeof p.action === 'object') ? p.action : {};
      let q = act.query || p.query || '';
      if (!q && Array.isArray(act.queries)) q = act.queries.map(String).join(', ');
      const [it, tr] = truncText(String(q));
      const cid = String(p.call_id || p.id || '');
      return [{ k: 'tool_call', ts, tid, cid, id: String(p.id || ''), name: 'web_search', input: it, trunc: tr }, null];
    }
    if (pt === 'function_call_output' || pt === 'custom_tool_call_output') {
      const [ot, tr] = truncText(flattenText(p.output));
      const cid = String(p.call_id || p.id || '');
      return [{ k: 'tool_out', ts, tid, cid, id: String(p.id || ''), name: String(p.name || ''), output: ot, trunc: tr }, null];
    }
  }
  return [null, null];
}

function readTraceChunk(filePath, startOffset, isActive) {
  const size = fs.statSync(filePath).size;
  let offset = startOffset < 0 ? 0 : startOffset;
  let reset = false;
  if (offset > size) { offset = 0; reset = true; }
  if (offset === size) return { offset: size, size, reset, unchanged: true, has_more: false, events: [], usage: null };
  const fd = fs.openSync(filePath, 'r');
  try {
    const want = Math.min(TRACE_CHUNK_MAX, size - offset);
    const raw = Buffer.allocUnsafe(want);
    let got = 0;
    while (got < want) {
      const n = fs.readSync(fd, raw, got, want - got, offset + got);
      if (n <= 0) break;
      got += n;
    }
    const buf = got < want ? raw.subarray(0, got) : raw;
    const nlLast = buf.lastIndexOf(0x0A);
    let chunk;
    if (nlLast < 0) {
      if (offset + buf.length < size) {
        let skipped = buf.length;
        const scan = Buffer.allocUnsafe(262144);
        while (skipped < TRACE_LINE_SKIP_MAX) {
          const n = fs.readSync(fd, scan, 0, scan.length, offset + skipped);
          if (n <= 0) break;
          const pos = scan.subarray(0, n).indexOf(0x0A);
          if (pos >= 0) {
            const nextOff = offset + skipped + pos + 1;
            return { offset: nextOff, size, reset, unchanged: false, has_more: nextOff < size, events: [], usage: null };
          }
          skipped += n;
        }
        const nextOff = Math.min(size, offset + skipped);
        return { offset: nextOff, size, reset, unchanged: false, has_more: nextOff < size, events: [], usage: null };
      }
      if (isActive) return { offset, size, reset, unchanged: true, has_more: false, events: [], usage: null };
      chunk = buf;
    } else {
      chunk = buf.subarray(0, nlLast + 1);
    }
    const events = [];
    let latestUsage = null;
    let curOff = offset;
    let pos = 0;
    while (pos < chunk.length) {
      const nl = chunk.indexOf(0x0A, pos);
      const rawLine = nl < 0 ? chunk.subarray(pos) : chunk.subarray(pos, nl);
      const lineEnd = nl < 0 ? chunk.length : nl + 1;
      const [ev, usage] = slimTraceLine(rawLine, curOff === 0);
      curOff = offset + lineEnd;
      pos = lineEnd;
      if (usage) {
        if (!latestUsage) latestUsage = usage;
        else {
          for (const k of Object.keys(usage)) {
            if (usage[k] !== null && usage[k] !== undefined) latestUsage[k] = usage[k];
          }
        }
      }
      if (ev) {
        events.push(ev);
        if (events.length >= TRACE_MAX_EVENTS) break;
      }
    }
    return { offset: curOff, size, reset, unchanged: false, has_more: curOff < size, events, usage: latestUsage };
  } finally {
    fs.closeSync(fd);
  }
}

function send(res, code, ctype, body, headOnly, csp) {
  const buf = body || Buffer.alloc(0);
  const headers = {
    'Content-Length': String(buf.length),
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff',
    'X-Frame-Options': 'DENY',
    'Referrer-Policy': 'no-referrer',
    'Connection': 'close',
  };
  if (ctype) headers['Content-Type'] = ctype;
  if (code === 405) headers['Allow'] = 'GET, HEAD';
  if (csp) headers['Content-Security-Policy'] = csp;
  res.writeHead(code, headers);
  if (!headOnly && buf.length > 0) res.end(buf);
  else res.end();
}

function sendJson(res, code, obj, headOnly) {
  send(res, code, 'application/json; charset=utf-8', Buffer.from(JSON.stringify(obj), 'utf8'), headOnly);
}

function hostOk(req, res) {
  const hosts = [];
  for (let i = 0; i < req.rawHeaders.length; i += 2) {
    if (req.rawHeaders[i].toLowerCase() === 'host') hosts.push(req.rawHeaders[i + 1].trim().toLowerCase());
  }
  const ok = hosts.length === 1 && (
    hosts[0] === `127.0.0.1:${boundPort}` ||
    hosts[0] === `localhost:${boundPort}` ||
    (boundPort === 80 && (hosts[0] === '127.0.0.1' || hosts[0] === 'localhost'))
  );
  if (!ok) sendJson(res, 403, { error: 'forbidden host' }, req.method === 'HEAD');
  return ok;
}

function handleRequest(req, res) {
  if (!hostOk(req, res)) return;
  const headOnly = req.method === 'HEAD';
  if (req.method !== 'GET' && !headOnly) {
    sendJson(res, 405, { error: 'method not allowed' }, false);
    return;
  }
  let parsed;
  try { parsed = new URL(req.url || '/', 'http://127.0.0.1'); } catch (_) {
    send(res, 400, 'text/plain; charset=utf-8', Buffer.from('bad request'), headOnly);
    return;
  }
  const p = parsed.pathname;
  if (p === '/' || p === '/index.html') {
    send(res, 200, 'text/html; charset=utf-8', readBytes(viewerHtml, 0, false).buf, headOnly, CSP);
  } else if (p === '/api/meta') {
    const exists = isFile(auditFile);
    sendJson(res, 200, {
      audit_dir: auditDir,
      ledger_file: auditFile,
      exists,
      ledger_bytes: exists ? fs.statSync(auditFile).size : 0,
      sessions_enabled: sessionsEnabled,
      active_supported: true,
      server: 'audit_codex.sh',
      script_path: process.env.ACW_SERVE_SCRIPT || '',
      runtime: 'node',
      api_version: 1,
    }, headOnly);
  } else if (p === '/api/ledger') {
    const body = isFile(auditFile) ? readBytes(auditFile, 0, false).buf : Buffer.alloc(0);
    send(res, 200, 'application/x-ndjson; charset=utf-8', body, headOnly);
  } else if (p === '/api/active') {
    const info = listActiveRuns();
    sendJson(res, 200, {
      runs: info.runs,
      stale_count: info.stale,
      server_time: new Date().toISOString().replace(/\.\d{3}Z$/, 'Z'),
    }, headOnly);
  } else if (p === '/api/run') {
    const runId = parsed.searchParams.get('id') || '';
    if (!validRunId(runId)) {
      sendJson(res, 400, { error: 'invalid run id' }, headOnly);
      return;
    }
    const rec = findRecord(runId);
    if (rec) {
      sendJson(res, 200, {
        run_id: runId,
        active: false,
        alive: false,
        max_bytes: SNAPSHOT_MAX,
        record: rec,
        prompt: readSnapshot(String(rec.prompt_file || ''), SNAPSHOT_MAX, false),
        output: readSnapshot(String(rec.out_file || ''), SNAPSHOT_MAX, false),
        log: readSnapshot(String(rec.log_file || ''), LOG_TAIL_MAX, true),
      }, headOnly);
      return;
    }
    const arec = findActiveRecord(runId);
    if (!arec) {
      sendJson(res, 404, { error: `no audit record matched run_id '${runId}'` }, headOnly);
      return;
    }
    sendJson(res, 200, {
      run_id: runId,
      active: true,
      alive: recordAlive(arec),
      max_bytes: SNAPSHOT_MAX,
      meta: peekLogHeader(arec),
      prompt: readSnapshot(String(arec.prompt_file || ''), SNAPSHOT_MAX, false),
      output: { text: '', truncated: false, exists: false },
      log: readActiveLog(arec),
    }, headOnly);
  } else if (p === '/api/trace') {
    const runId = parsed.searchParams.get('id') || '';
    if (!validRunId(runId)) {
      sendJson(res, 400, { error: 'invalid run id' }, headOnly);
      return;
    }
    const offRaw = parsed.searchParams.get('offset') || '0';
    if (!/^[0-9]{1,15}$/.test(offRaw)) {
      sendJson(res, 400, { error: 'invalid offset' }, headOnly);
      return;
    }
    const offset = Number(offRaw);
    let rec = findRecord(runId);
    let isActive = false;
    let alive = false;
    let liveMeta = null;
    let sid = '';
    if (!rec) {
      rec = findActiveRecord(runId);
      if (!rec) {
        sendJson(res, 404, { error: `no audit record matched run_id '${runId}'` }, headOnly);
        return;
      }
      isActive = true;
      alive = recordAlive(rec);
      liveMeta = peekLogHeader(rec);
      sid = liveMeta.session_id;
    } else {
      sid = String(rec.session_id || rec.resumed_session_id || '');
    }
    const statusStr = isActive ? 'running' : String(rec.status || '');
    if (!sessionsEnabled) {
      sendJson(res, 200, {
        run_id: runId, active: isActive, alive, status: statusStr,
        enabled: false, found: false, reason: 'disabled',
        session_id: validUuid(sid) ? sid : '', meta: liveMeta,
        offset: 0, size: 0, reset: false, unchanged: false, has_more: false,
        events: [], usage: null,
      }, headOnly);
      return;
    }
    if (!validUuid(sid)) {
      sendJson(res, 200, {
        run_id: runId, active: isActive, alive, status: statusStr,
        enabled: true, found: false, reason: isActive ? 'pending_session' : 'no_session',
        session_id: '', meta: liveMeta,
        offset: 0, size: 0, reset: false, unchanged: false, has_more: false,
        events: [], usage: null,
      }, headOnly);
      return;
    }
    const rollout = findSessionRollout(sid, String(rec.started_at || ''));
    if (!rollout) {
      sendJson(res, 200, {
        run_id: runId, active: isActive, alive, status: statusStr,
        enabled: true, found: false, reason: 'not_found',
        session_id: sid, meta: liveMeta,
        offset: 0, size: 0, reset: false, unchanged: false, has_more: false,
        events: [], usage: null,
      }, headOnly);
      return;
    }
    let chunk;
    try { chunk = readTraceChunk(rollout, offset, isActive); } catch (_) {
      sendJson(res, 200, {
        run_id: runId, active: isActive, alive, status: statusStr,
        enabled: true, found: false, reason: 'read_error',
        session_id: sid, meta: liveMeta,
        offset, size: 0, reset: false, unchanged: true, has_more: false,
        events: [], usage: null,
      }, headOnly);
      return;
    }
    sendJson(res, 200, Object.assign({
      run_id: runId, active: isActive, alive, status: statusStr,
      enabled: true, found: true, reason: '',
      session_id: sid, meta: liveMeta,
    }, chunk), headOnly);
  } else if (p === '/favicon.ico') {
    send(res, 204, '', null, headOnly);
  } else {
    sendJson(res, 404, { error: 'not found' }, headOnly);
  }
}

function probeExisting(port) {
  return new Promise((resolve) => {
    let settled = false;
    let gotResponse = false;
    let req = null;
    const finish = (ok) => {
      if (settled) return;
      settled = true;
      clearTimeout(deadlineTimer);
      if (req) { try { req.destroy(); } catch (_) {} }
      resolve(ok);
    };
    const deadlineTimer = setTimeout(() => finish(false), 500);
    req = http.request({
      host: '127.0.0.1',
      port,
      path: '/api/meta',
      method: 'GET',
      headers: { Host: `127.0.0.1:${port}`, Connection: 'close' },
      timeout: 400,
    }, (res) => {
      gotResponse = true;
      if (res.statusCode !== 200) { res.resume(); finish(false); return; }
      const chunks = [];
      let total = 0;
      res.on('data', (c) => {
        total += c.length;
        if (total > 65536) { finish(false); return; }
        chunks.push(c);
      });
      res.on('aborted', () => finish(false));
      res.on('error', () => finish(false));
      res.on('close', () => { if (!res.complete) finish(false); });
      res.on('end', () => {
        if (!res.complete) { finish(false); return; }
        try {
          const data = JSON.parse(Buffer.concat(chunks).toString('utf8'));
          finish(Boolean(data && typeof data === 'object' && data.api_version === 1 && sameAuditDir(data.audit_dir) && Boolean(data.sessions_enabled) === sessionsEnabled));
        } catch (_) { finish(false); }
      });
    });
    req.on('timeout', () => finish(false));
    req.on('error', () => finish(false));
    req.on('close', () => { if (!gotResponse) finish(false); });
    req.end();
  });
}

function openBrowser(targetUrl) {
  if (noOpen === '1' || process.env.SSH_CONNECTION || process.env.SSH_TTY) return;
  const hasGui = process.platform === 'darwin' || process.platform === 'win32' || Boolean(process.env.DISPLAY || process.env.WAYLAND_DISPLAY);
  if (!hasGui) return;
  try {
    let cmd, args;
    if (process.platform === 'darwin') { cmd = '/usr/bin/open'; args = [targetUrl]; }
    else if (process.platform === 'win32') {
      cmd = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'cmd.exe');
      args = ['/d', '/c', 'start', '', targetUrl];
    } else { cmd = 'xdg-open'; args = [targetUrl]; }
    const child = cp.spawn(cmd, args, { detached: true, stdio: 'ignore' });
    child.on('error', () => process.stderr.write(`warning: unable to open a browser automatically; visit ${targetUrl}\n`));
    child.unref();
  } catch (_) {
    process.stderr.write(`warning: unable to open a browser automatically; visit ${targetUrl}\n`);
  }
}

function tryListen(port) {
  return new Promise((resolve, reject) => {
    const srv = http.createServer((req, res) => {
      try {
        handleRequest(req, res);
      } catch (err) {
        process.stderr.write(`warning: request failed: ${err && err.message ? err.message : err}\n`);
        if (!res.headersSent) sendJson(res, 500, { error: 'internal error' }, false);
        else res.destroy();
      }
    });
    srv.once('error', (err) => reject(err));
    srv.once('listening', () => resolve(srv));
    srv.listen({ host: '127.0.0.1', port, exclusive: true });
  });
}

(async () => {
  let server = null;
  const attempts = portExplicit === '1' ? 1 : 10;
  for (let offset = 0; offset < attempts; offset++) {
    const candidate = basePort + offset;
    if (candidate > 65535) break;
    try {
      server = await tryListen(candidate);
      boundPort = candidate;
      break;
    } catch (err) {
      if (err.code !== 'EADDRINUSE' && err.code !== 'EACCES') {
        process.stderr.write(`error: unable to listen on 127.0.0.1:${candidate}: ${err.message}\n`);
        process.exit(1);
      }
      if (portExplicit !== '1' && await probeExisting(candidate)) {
        const existingUrl = `http://127.0.0.1:${candidate}/`;
        process.stdout.write(`Codex audit dashboard already running: ${existingUrl}\n`);
        openBrowser(existingUrl);
        process.exit(0);
      }
    }
  }
  if (!server && portExplicit !== '1') {
    try {
      server = await tryListen(0);
      boundPort = server.address().port;
    } catch (_) {
      server = null;
    }
  }
  if (!server) {
    process.stderr.write(`error: unable to listen on 127.0.0.1:${basePort} (port busy? pass --port <N>)\n`);
    process.exit(1);
  }
  const url = `http://127.0.0.1:${boundPort}/`;
  process.stdout.write(`Codex audit dashboard: ${url}\n`);
  process.stdout.write(`Audit ledger         : ${auditFile}${isFile(auditFile) ? '' : ' (not created yet)'}\n`);
  process.stdout.write('Read-only, bound to 127.0.0.1 only. Press Ctrl+C to stop.\n');
  openBrowser(url);
  const shutdown = () => { server.close(() => process.exit(0)); setTimeout(() => process.exit(0), 250).unref(); };
  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
})();
JS
fi

# Handle --prune directly.
if [[ "$ACTION" == "prune" ]]; then
  PRUNE_DAYS="$DAYS_FILTER"
  if [[ -z "$PRUNE_DAYS" && -n "${CODEX_WORKER_AUDIT_RETENTION_DAYS:-}" ]]; then
    PRUNE_DAYS="$(validate_nonneg_int "$CODEX_WORKER_AUDIT_RETENTION_DAYS" "CODEX_WORKER_AUDIT_RETENTION_DAYS")"
  elif [[ -z "$PRUNE_DAYS" && -n "$CFG_RETENTION_DAYS" ]]; then
    PRUNE_DAYS="$(validate_nonneg_int "$CFG_RETENTION_DAYS" "[audit].retention_days")"
  fi
  if [[ -z "$PRUNE_DAYS" || "$PRUNE_DAYS" -le 0 ]]; then
    echo "error: --prune requires --days <N> (N > 0) or retention_days > 0 in config.toml" >&2
    exit 2
  fi
  CUTOFF_STAMP="$(format_cutoff_stamp "$PRUNE_DAYS")"
  if [[ ! "$CUTOFF_STAMP" =~ ^[0-9]{8}T[0-9]{6}Z$ ]]; then
    echo "error: unable to compute cutoff timestamp for --days $PRUNE_DAYS" >&2
    exit 1
  fi
  if [[ -L "$RUNS_DIR" ]]; then
    echo "error: refusing to prune through symlinked runs directory: $RUNS_DIR" >&2
    exit 1
  fi
  if [[ ! -d "$RUNS_DIR" ]]; then
    echo "No snapshot directory found at $RUNS_DIR (0 directories pruned)."
    exit 0
  fi
  if ! RUNS_REAL="$(resolve_existing_dir "$RUNS_DIR")" || [[ -z "$RUNS_REAL" || "$RUNS_REAL" == "/" ]]; then
    echo "error: unable to resolve runs directory safely: $RUNS_DIR" >&2
    exit 1
  fi

  PRUNED=0
  KEPT=0
  for month_dir in "$RUNS_REAL"/*; do
    [[ -d "$month_dir" && ! -L "$month_dir" ]] || continue
    for run_dir in "$month_dir"/*; do
      [[ -d "$run_dir" && ! -L "$run_dir" ]] || continue
      base="$(basename -- "$run_dir")"
      stamp="${base%%_*}"
      if [[ "$stamp" =~ ^[0-9]{8}T[0-9]{6}Z$ && "$stamp" < "$CUTOFF_STAMP" ]]; then
        run_real="$(resolve_existing_dir "$run_dir" 2>/dev/null || true)"
        if [[ -z "$run_real" || "$run_real" != "${RUNS_REAL%/}/"* ]]; then
          echo "warning: skipping path outside $RUNS_REAL: $run_dir" >&2
          continue
        fi
        if [[ "$DRY_RUN" -eq 1 ]]; then
          echo "[dry-run] would remove: $run_real"
        else
          rm -rf -- "$run_real"
        fi
        PRUNED=$((PRUNED + 1))
      else
        KEPT=$((KEPT + 1))
      fi
    done
    if [[ "$DRY_RUN" -eq 0 ]]; then
      rmdir -- "$month_dir" 2>/dev/null || true
    fi
  done

  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "Dry run complete: $PRUNED snapshot(s) older than $PRUNE_DAYS day(s) would be removed ($KEPT kept; audit.jsonl preserved)."
  else
    echo "Pruned $PRUNED snapshot(s) older than $PRUNE_DAYS day(s) ($KEPT kept; audit.jsonl preserved)."
  fi
  exit 0
fi

# All read actions read audit.jsonl.
if [[ ! -f "$AUDIT_FILE" ]]; then
  if [[ "$ACTION" == "show" ]]; then
    echo "error: no audit ledger found at $AUDIT_FILE" >&2
    exit 1
  elif [[ "$ACTION" == "stats" && "$JSON_OUT" -eq 1 ]]; then
    ESC_AUDIT_DIR="${AUDIT_DIR//\\/\\\\}"
    ESC_AUDIT_DIR="${ESC_AUDIT_DIR//\"/\\\"}"
    printf '{"audit_dir":"%s","matching_runs":0,"ok_runs":0,"failed_runs":0,"interrupted_runs":0,"unique_sessions":0,"resumed_runs":0,"l3_runs":0,"antigravity_runs":0,"claude_code_runs":0,"other_runs":0,"unique_conversations":0,"total_duration_ms":0,"avg_duration_ms":0,"deduped_tokens":0,"raw_tokens":0,"by_scene":{},"by_model":{},"by_repo":{}}\n' "$ESC_AUDIT_DIR"
    exit 0
  elif [[ "$JSON_OUT" -eq 1 ]]; then
    exit 0
  else
    echo "No audit records found at $AUDIT_FILE."
    exit 0
  fi
fi

CUTOFF_ISO=""
if [[ -n "$DAYS_FILTER" && "$DAYS_FILTER" -gt 0 ]]; then
  CUTOFF_ISO="$(format_cutoff_iso "$DAYS_FILTER")"
fi

if [[ "$ACTION" == "show" ]]; then
  SHOW_RESULT="$(
    LC_ALL=C \
    Q_SHOW="$SHOW_ID" \
    awk '
      function hexval(h,    i, c, v, idx) {
        v = 0
        for (i = 1; i <= length(h); i++) {
          c = tolower(substr(h, i, 1))
          idx = index("0123456789abcdef", c)
          if (idx == 0) return -1
          v = v * 16 + (idx - 1)
        }
        return v
      }
      function parse_json(line, out,    i, n, c, key, val, hex, code, closed, str_ok, need_comma) {
        delete out
        n = length(line)
        i = 1
        closed = 0
        need_comma = 0
        while (i <= n && substr(line, i, 1) ~ /[ \t\r\n]/) i++
        if (i > n || substr(line, i, 1) != "{") return 0
        i++
        while (i <= n) {
          while (i <= n && substr(line, i, 1) ~ /[ \t\r\n]/) i++
          if (i > n) return 0
          if (substr(line, i, 1) == "}") { i++; closed = 1; break }
          if (need_comma) {
            if (substr(line, i, 1) != ",") return 0
            i++
            while (i <= n && substr(line, i, 1) ~ /[ \t\r\n]/) i++
            if (i > n) return 0
          }
          if (substr(line, i, 1) != "\"") return 0
          i++
          key = ""; str_ok = 0
          while (i <= n) {
            c = substr(line, i, 1)
            if (c == "\"") { i++; str_ok = 1; break }
            if (c == "\\") {
              i++
              if (i > n) return 0
              c = substr(line, i, 1)
            }
            key = key c
            i++
          }
          if (!str_ok) return 0
          while (i <= n && substr(line, i, 1) ~ /[ \t\r\n]/) i++
          if (i > n || substr(line, i, 1) != ":") return 0
          i++
          while (i <= n && substr(line, i, 1) ~ /[ \t\r\n]/) i++
          if (i > n) return 0
          c = substr(line, i, 1)
          if (c == "\"") {
            i++
            val = ""; str_ok = 0
            while (i <= n) {
              c = substr(line, i, 1)
              if (c == "\"") { i++; str_ok = 1; break }
              if (c == "\\") {
                i++
                if (i > n) return 0
                c = substr(line, i, 1)
                if (c == "n") val = val "\n"
                else if (c == "r") val = val "\r"
                else if (c == "t") val = val "\t"
                else if (c == "b") val = val "\b"
                else if (c == "f") val = val "\f"
                else if (c == "u" && i + 4 <= n) {
                  hex = substr(line, i + 1, 4)
                  code = hexval(hex)
                  if (code >= 32 && code < 128) val = val sprintf("%c", code)
                  else if (code >= 0 && code < 32) val = val " "
                  else val = val "\\u" hex
                  i += 4
                } else val = val c
              } else val = val c
              i++
            }
            if (!str_ok) return 0
            out[key] = val
          } else {
            val = ""
            while (i <= n) {
              c = substr(line, i, 1)
              if (c == "," || c == "}" || c ~ /[ \t\r\n]/) break
              val = val c
              i++
            }
            if (val == "") return 0
            out[key] = (val == "null" ? "" : val)
          }
          need_comma = 1
        }
        if (!closed) return 0
        while (i <= n && substr(line, i, 1) ~ /[ \t\r\n]/) i++
        if (i <= n) return 0
        return ("run_id" in out)
      }
      BEGIN {
        q = ENVIRON["Q_SHOW"]
        exact_idx = 0
        prefix_count = 0
      }
      {
        sub(/\r$/, "")
        if ($0 == "") next
        if (!parse_json($0, r)) next
        rid = r["run_id"]
        if (rid == q) {
          exact_idx = NR
          exact_raw = $0
          for (k in r) exact_rec[k] = r[k]
        } else if (length(q) > 0 && substr(rid, 1, length(q)) == q) {
          prefix_count++
          prefix_ids[prefix_count] = rid
          if (prefix_count == 1) {
            prefix_raw = $0
            for (k in r) prefix_rec[k] = r[k]
          }
        }
      }
      END {
        if (exact_idx > 0) {
          print "MATCH_OK"
          print "RAW=" exact_raw
          for (k in exact_rec) {
            v = exact_rec[k]
            gsub(/\n/, " ", v)
            print "K:" k "=" v
          }
        } else if (prefix_count == 1) {
          print "MATCH_OK"
          print "RAW=" prefix_raw
          for (k in prefix_rec) {
            v = prefix_rec[k]
            gsub(/\n/, " ", v)
            print "K:" k "=" v
          }
        } else if (prefix_count > 1) {
          print "MATCH_AMBIGUOUS"
          for (i = 1; i <= prefix_count && i <= 10; i++) print prefix_ids[i]
        } else {
          print "MATCH_NONE"
        }
      }
    ' "$AUDIT_FILE"
  )"

  FIRST_LINE="${SHOW_RESULT%%$'\n'*}"
  if [[ "$FIRST_LINE" == "MATCH_NONE" ]]; then
    echo "error: no audit record matched run_id '$SHOW_ID'" >&2
    exit 1
  elif [[ "$FIRST_LINE" == "MATCH_AMBIGUOUS" ]]; then
    echo "error: ambiguous run_id prefix '$SHOW_ID'; matching runs:" >&2
    printf '%s\n' "$SHOW_RESULT" | tail -n +2 | sed 's/^/  /' >&2
    exit 2
  fi

  if [[ "$JSON_OUT" -eq 1 ]]; then
    printf '%s\n' "$SHOW_RESULT" | awk '/^RAW=/ { print substr($0, 5); exit }'
    exit 0
  fi

  R_RUN_ID="" R_STARTED="" R_FINISHED="" R_DUR="" R_CALLER="" R_CONV="" R_CONV_TITLE="" R_TRAJ="" R_PROJ=""
  R_CC_SESSION="" R_CC_TITLE="" R_CC_ENTRY=""
  R_MODE="" R_SCENE="" R_LABEL="" R_REQ_MODEL="" R_EFF_MODEL="" R_REQ_EFFORT="" R_EFF_EFFORT=""
  R_SANDBOX="" R_WORKTREE="" R_REVFLAG="" R_REPO="" R_CWD="" R_EFF_CWD="" R_BRANCH="" R_HEAD=""
  R_SESSION="" R_RESUMED="" R_STATUS="" R_EXIT="" R_TOKENS="" R_RUN_DIR="" R_PROMPT_FILE="" R_OUT_FILE="" R_LOG_FILE=""

  while IFS= read -r line; do
    case "$line" in
      K:*)
        kv="${line#K:}"
        k="${kv%%=*}"
        v="${kv#*=}"
        case "$k" in
          run_id) R_RUN_ID="$v" ;;
          started_at) R_STARTED="$v" ;;
          finished_at) R_FINISHED="$v" ;;
          duration_ms) R_DUR="$v" ;;
          caller) R_CALLER="$v" ;;
          antigravity_conversation_id) R_CONV="$v" ;;
          antigravity_conversation_title) R_CONV_TITLE="$v" ;;
          antigravity_trajectory_id) R_TRAJ="$v" ;;
          antigravity_project_id) R_PROJ="$v" ;;
          claude_session_id) R_CC_SESSION="$v" ;;
          claude_entrypoint) R_CC_ENTRY="$v" ;;
          mode) R_MODE="$v" ;;
          scene) R_SCENE="$v" ;;
          label) R_LABEL="$v" ;;
          requested_model) R_REQ_MODEL="$v" ;;
          effective_model) R_EFF_MODEL="$v" ;;
          requested_effort) R_REQ_EFFORT="$v" ;;
          effective_effort) R_EFF_EFFORT="$v" ;;
          sandbox) R_SANDBOX="$v" ;;
          worktree) R_WORKTREE="$v" ;;
          review_flag) R_REVFLAG="$v" ;;
          repo_root) R_REPO="$v" ;;
          cwd) R_CWD="$v" ;;
          effective_cwd) R_EFF_CWD="$v" ;;
          git_branch) R_BRANCH="$v" ;;
          git_head) R_HEAD="$v" ;;
          session_id) R_SESSION="$v" ;;
          resumed_session_id) R_RESUMED="$v" ;;
          status) R_STATUS="$v" ;;
          exit_code) R_EXIT="$v" ;;
          tokens_used) R_TOKENS="$v" ;;
          run_dir) R_RUN_DIR="$v" ;;
          prompt_file) R_PROMPT_FILE="$v" ;;
          out_file) R_OUT_FILE="$v" ;;
          log_file) R_LOG_FILE="$v" ;;
        esac
        ;;
    esac
  done <<< "$SHOW_RESULT"

  echo "run_id         : $R_RUN_ID"
  echo "status         : $R_STATUS (exit $R_EXIT)"
  echo "time           : $R_STARTED -> $R_FINISHED (${R_DUR:-0}ms)"
  echo "caller         : $R_CALLER"
  [[ -n "$R_CONV" ]] && echo "antigravity    : conversation://$R_CONV"
  [[ -n "$R_CONV_TITLE" ]] && echo "agy_title      : $R_CONV_TITLE"
  [[ -n "$R_TRAJ" ]] && echo "trajectory_id  : $R_TRAJ"
  [[ -n "$R_PROJ" ]] && echo "project_id     : $R_PROJ"
  if [[ -n "$R_CC_SESSION" ]]; then
    # Claude Code resolves --resume against the project directory it was started in.
    if [[ -n "$R_REPO" ]]; then
      echo "claude-code    : cd \"$R_REPO\" && claude --resume $R_CC_SESSION"
    else
      echo "claude-code    : claude --resume $R_CC_SESSION"
    fi
  fi
  echo "mode / scene   : $R_MODE / ${R_SCENE:--}"
  [[ -n "$R_LABEL" ]] && echo "label          : $R_LABEL"
  echo "model / effort : ${R_EFF_MODEL:--} (req: ${R_REQ_MODEL:--}) / ${R_EFF_EFFORT:--} (req: ${R_REQ_EFFORT:--})"
  echo "sandbox        : ${R_SANDBOX:--} (worktree: ${R_WORKTREE:-false})"
  [[ -n "$R_REVFLAG" ]] && echo "review_flag    : $R_REVFLAG"
  [[ -n "$R_REPO" ]] && echo "repo_root      : $R_REPO (${R_BRANCH:--}@${R_HEAD:--})"
  echo "cwd            : ${R_EFF_CWD:-${R_CWD:--}}"
  [[ -n "$R_SESSION" ]] && echo "session_id     : $R_SESSION"
  [[ -n "$R_RESUMED" ]] && echo "resumed_from   : $R_RESUMED"
  echo "tokens_used    : ${R_TOKENS:--}"
  [[ -n "$R_RUN_DIR" ]] && echo "run_dir        : $R_RUN_DIR"
  [[ -n "$R_LOG_FILE" ]] && echo "log_file       : $R_LOG_FILE"

  echo ""
  echo "--- PROMPT ---"
  if [[ -n "$R_PROMPT_FILE" && -f "$R_PROMPT_FILE" && -s "$R_PROMPT_FILE" ]]; then
    cat -- "$R_PROMPT_FILE"
    printf '\n'
  else
    echo "(not saved or empty)"
  fi

  echo "--- FINAL OUTPUT ---"
  if [[ -n "$R_OUT_FILE" && -f "$R_OUT_FILE" && -s "$R_OUT_FILE" ]]; then
    cat -- "$R_OUT_FILE"
    printf '\n'
  else
    echo "(not saved or empty)"
  fi

  if [[ -n "$R_LOG_FILE" && -f "$R_LOG_FILE" && "$R_STATUS" != "ok" ]]; then
    echo "--- RAW LOG TAIL ($R_LOG_FILE) ---"
    tail -n 40 -- "$R_LOG_FILE"
  fi
  exit 0
fi

# --recent or --stats via single-pass pure POSIX/BSD awk.
LC_ALL=C \
Q_ACTION="$ACTION" \
Q_LIMIT="$LIMIT" \
Q_JSON="$JSON_OUT" \
Q_AUDIT_DIR="$AUDIT_DIR" \
Q_REPO="$REPO_FILTER" \
Q_REPO_ROOT="$REPO_FILTER_ROOT" \
Q_SCENE="$SCENE_FILTER" \
Q_MODE="$MODE_FILTER" \
Q_STATUS="$STATUS_FILTER" \
Q_CALLER="$CALLER_FILTER" \
Q_CONV="$CONV_FILTER" \
Q_SESSION="$SESSION_FILTER" \
Q_CUTOFF_ISO="$CUTOFF_ISO" \
Q_GREP="$GREP_FILTER" \
awk '
  function hexval(h,    i, c, v, idx) {
    v = 0
    for (i = 1; i <= length(h); i++) {
      c = tolower(substr(h, i, 1))
      idx = index("0123456789abcdef", c)
      if (idx == 0) return -1
      v = v * 16 + (idx - 1)
    }
    return v
  }
  function jstr(s,    i, n, c, out) {
    out = "\""
    n = length(s)
    for (i = 1; i <= n; i++) {
      c = substr(s, i, 1)
      if (c == "\\") out = out "\\\\"
      else if (c == "\"") out = out "\\\""
      else if (c in jctrl) out = out jctrl[c]
      else out = out c
    }
    return out "\""
  }
  function parse_json(line, out,    i, n, c, key, val, hex, code, closed, str_ok, need_comma) {
    delete out
    n = length(line)
    i = 1
    closed = 0
    need_comma = 0
    while (i <= n && substr(line, i, 1) ~ /[ \t\r\n]/) i++
    if (i > n || substr(line, i, 1) != "{") return 0
    i++
    while (i <= n) {
      while (i <= n && substr(line, i, 1) ~ /[ \t\r\n]/) i++
      if (i > n) return 0
      if (substr(line, i, 1) == "}") { i++; closed = 1; break }
      if (need_comma) {
        if (substr(line, i, 1) != ",") return 0
        i++
        while (i <= n && substr(line, i, 1) ~ /[ \t\r\n]/) i++
        if (i > n) return 0
      }
      if (substr(line, i, 1) != "\"") return 0
      i++
      key = ""; str_ok = 0
      while (i <= n) {
        c = substr(line, i, 1)
        if (c == "\"") { i++; str_ok = 1; break }
        if (c == "\\") {
          i++
          if (i > n) return 0
          c = substr(line, i, 1)
        }
        key = key c
        i++
      }
      if (!str_ok) return 0
      while (i <= n && substr(line, i, 1) ~ /[ \t\r\n]/) i++
      if (i > n || substr(line, i, 1) != ":") return 0
      i++
      while (i <= n && substr(line, i, 1) ~ /[ \t\r\n]/) i++
      if (i > n) return 0
      c = substr(line, i, 1)
      if (c == "\"") {
        i++
        val = ""; str_ok = 0
        while (i <= n) {
          c = substr(line, i, 1)
          if (c == "\"") { i++; str_ok = 1; break }
          if (c == "\\") {
            i++
            if (i > n) return 0
            c = substr(line, i, 1)
            if (c == "n") val = val "\n"
            else if (c == "r") val = val "\r"
            else if (c == "t") val = val "\t"
            else if (c == "b") val = val "\b"
            else if (c == "f") val = val "\f"
            else if (c == "u" && i + 4 <= n) {
              hex = substr(line, i + 1, 4)
              code = hexval(hex)
              if (code >= 32 && code < 128) val = val sprintf("%c", code)
              else if (code >= 0 && code < 32) val = val " "
              else val = val "\\u" hex
              i += 4
            } else val = val c
          } else val = val c
          i++
        }
        if (!str_ok) return 0
        out[key] = val
      } else {
        val = ""
        while (i <= n) {
          c = substr(line, i, 1)
          if (c == "," || c == "}" || c ~ /[ \t\r\n]/) break
          val = val c
          i++
        }
        if (val == "") return 0
        out[key] = (val == "null" ? "" : val)
      }
      need_comma = 1
    }
    if (!closed) return 0
    while (i <= n && substr(line, i, 1) ~ /[ \t\r\n]/) i++
    if (i <= n) return 0
    return ("run_id" in out)
  }
  function utf8_trunc(s, max_chars,    i, n, chars, keep, b, step, full, prefix) {
    n = length(s)
    keep = (max_chars > 3 ? max_chars - 3 : 0)
    i = 1; chars = 0; full = ""; prefix = ""
    while (i <= n) {
      b = ord[substr(s, i, 1)]
      if (b < 128) step = 1
      else if (b < 224) step = 2
      else if (b < 240) step = 3
      else step = 4
      if (i + step - 1 > n) break
      if (chars >= max_chars) {
        return (max_chars > 3 ? prefix "..." : substr("...", 1, max_chars))
      }
      full = full substr(s, i, step)
      if (chars < keep) prefix = prefix substr(s, i, step)
      i += step
      chars++
    }
    return full
  }
  function basename_str(p,    idx) {
    if (p == "") return "-"
    gsub(/\\/, "/", p)
    sub(/\/+$/, "", p)
    if (p == "") return "/"
    while ((idx = index(p, "/")) > 0) p = substr(p, idx + 1)
    return p
  }
  function path_eq_or_under(p, prefix) {
    if (p == "" || prefix == "") return 0
    if (p == prefix) return 1
    if (prefix == "/") return (substr(p, 1, 1) == "/")
    return (substr(p, 1, length(prefix) + 1) == prefix "/")
  }
  function fmt_commas(num,    s, out, i, len, rem) {
    if (num == "" || num < 0) return "-"
    s = sprintf("%.0f", num + 0)
    len = length(s)
    if (len <= 3) return s
    out = ""
    rem = len % 3
    if (rem > 0) out = substr(s, 1, rem)
    for (i = rem + 1; i <= len; i += 3) {
      if (out != "") out = out ","
      out = out substr(s, i, 3)
    }
    return out
  }
  function fmt_dur(ms,    sec, mins, rem_sec) {
    ms = ms + 0
    if (ms < 1000) return sprintf("%dms", ms)
    if (ms < 60000) return sprintf("%.1fs", ms / 1000.0)
    sec = int(ms / 1000)
    mins = int(sec / 60)
    rem_sec = sec % 60
    return sprintf("%dm%02ds", mins, rem_sec)
  }
  function file_contains_ci(fpath, q_low,    ln, found) {
    if (fpath == "") return 0
    found = 0
    while ((getline ln < fpath) > 0) {
      if (index(tolower(ln), q_low) > 0) {
        found = 1
        break
      }
    }
    close(fpath)
    return found
  }
  function print_group_table(title, counts, oks, toks,    n, i, j, keys, tmp, k) {
    n = 0
    for (k in counts) {
      n++
      keys[n] = k
    }
    if (n == 0) return
    # Sort descending by count, then ascending by key.
    for (i = 1; i <= n; i++) {
      for (j = i + 1; j <= n; j++) {
        if (counts[keys[j]] > counts[keys[i]] ||
            (counts[keys[j]] == counts[keys[i]] && keys[j] < keys[i])) {
          tmp = keys[i]; keys[i] = keys[j]; keys[j] = tmp
        }
      }
    }
    print ""
    print title ":"
    for (i = 1; i <= n; i++) {
      k = keys[i]
      printf "  %-28s %4d run(s)  (ok %4d)  %12s tokens\n", utf8_trunc(k, 28), counts[k], oks[k] + 0, fmt_commas(toks[k] + 0)
    }
  }
  function emit_group_json(counts, oks, toks,    n, i, j, keys, tmp, k) {
    n = 0
    for (k in counts) {
      n++
      keys[n] = k
    }
    for (i = 1; i <= n; i++) {
      for (j = i + 1; j <= n; j++) {
        if (keys[j] < keys[i]) {
          tmp = keys[i]; keys[i] = keys[j]; keys[j] = tmp
        }
      }
    }
    printf "{"
    for (i = 1; i <= n; i++) {
      k = keys[i]
      if (i > 1) printf ","
      printf "%s:{\"runs\":%d,\"ok\":%d,\"deduped_tokens\":%.0f}", jstr(k), counts[k], oks[k] + 0, toks[k] + 0
    }
    printf "}"
  }
  BEGIN {
    for (i = 0; i < 256; i++) ord[sprintf("%c", i)] = i
    for (i = 0; i < 32; i++) jctrl[sprintf("%c", i)] = sprintf("\\u%04x", i)
    jctrl["\b"] = "\\b"; jctrl["\f"] = "\\f"; jctrl["\n"] = "\\n"; jctrl["\r"] = "\\r"; jctrl["\t"] = "\\t"

    action = ENVIRON["Q_ACTION"]
    limit = ENVIRON["Q_LIMIT"] + 0
    json_out = ENVIRON["Q_JSON"] + 0
    audit_dir = ENVIRON["Q_AUDIT_DIR"]
    f_repo = ENVIRON["Q_REPO"]
    f_repo_root = ENVIRON["Q_REPO_ROOT"]
    f_scene = ENVIRON["Q_SCENE"]
    f_mode = ENVIRON["Q_MODE"]
    f_status = ENVIRON["Q_STATUS"]
    f_caller = ENVIRON["Q_CALLER"]
    f_conv = ENVIRON["Q_CONV"]
    f_sess = ENVIRON["Q_SESSION"]
    f_cutoff = ENVIRON["Q_CUTOFF_ISO"]
    f_grep = tolower(ENVIRON["Q_GREP"])

    total_ledger = 0
    match_count = 0
    ok_runs = 0; fail_runs = 0; int_runs = 0
    resumed_runs = 0; l3_runs = 0; agy_runs = 0; cc_runs = 0; other_runs = 0
    tot_dur = 0; dedup_tok = 0; raw_tok = 0
  }
  {
    sub(/\r$/, "")
    if ($0 == "") next
    if (!parse_json($0, r)) next
    total_ledger++

    # Track per-session cumulative tokens across the full ledger before filtering
    # so resumed runs inside a filtered window get accurate incremental token deltas.
    sid = r["session_id"]
    if (sid == "") sid = r["resumed_session_id"]
    tok_raw = r["tokens_used"]
    delta_tok = 0
    has_tok = (tok_raw ~ /^[0-9]+$/)
    if (has_tok) {
      tval = tok_raw + 0
      if (sid != "") {
        prev_t = (sid in sess_prev_tok) ? sess_prev_tok[sid] : 0
        if (tval >= prev_t) delta_tok = tval - prev_t
        else delta_tok = tval
        sess_prev_tok[sid] = tval
      } else {
        delta_tok = tval
      }
    }

    if (f_cutoff != "" && r["started_at"] < f_cutoff) next
    if (f_scene != "" && r["scene"] != f_scene) next
    if (f_mode != "" && r["mode"] != f_mode) next
    if (f_status != "" && r["status"] != f_status) next
    if (f_caller != "" && r["caller"] != f_caller) next
    if (f_conv != "" && r["antigravity_conversation_id"] != f_conv && r["claude_session_id"] != f_conv) next
    if (f_sess != "" && r["session_id"] != f_sess && r["resumed_session_id"] != f_sess) next

    if (f_repo != "") {
      repo_ok = 0
      if (f_repo_root != "" && r["repo_root"] == f_repo_root) repo_ok = 1
      else if (path_eq_or_under(r["repo_root"], f_repo)) repo_ok = 1
      else if (path_eq_or_under(r["cwd"], f_repo)) repo_ok = 1
      else if (path_eq_or_under(r["effective_cwd"], f_repo)) repo_ok = 1
      if (!repo_ok) next
    }

    if (f_grep != "") {
      if (index(tolower(r["label"]), f_grep) == 0 &&
          index(tolower(r["antigravity_conversation_title"]), f_grep) == 0 &&
          index(tolower(r["prompt_preview"]), f_grep) == 0 &&
          !file_contains_ci(r["prompt_file"], f_grep) &&
          !file_contains_ci(r["out_file"], f_grep)) {
        next
      }
    }

    match_count++
    # Host conversation id: prefer the Claude Code session when it is the caller
    # (it is the innermost host when nested), otherwise the Antigravity conversation.
    conv_id = ((r["caller"] == "claude-code" && r["claude_session_id"] != "") ? r["claude_session_id"] : r["antigravity_conversation_id"])
    if (conv_id == "") conv_id = r["claude_session_id"]
    if (action == "recent") {
      m_raw[match_count] = $0
      m_rid[match_count] = r["run_id"]
      m_started[match_count] = r["started_at"]
      m_repo[match_count] = (r["repo_root"] != "" ? r["repo_root"] : (r["effective_cwd"] != "" ? r["effective_cwd"] : r["cwd"]))
      m_scene[match_count] = (r["scene"] != "" ? r["scene"] : r["mode"])
      m_model[match_count] = (r["effective_model"] != "" ? r["effective_model"] : "-")
      m_effort[match_count] = (r["effective_effort"] != "" ? r["effective_effort"] : "-")
      m_status[match_count] = r["status"]
      m_dur[match_count] = r["duration_ms"] + 0
      m_tok[match_count] = (has_tok ? tok_raw : "")
      m_conv[match_count] = conv_id
      m_prev[match_count] = r["prompt_preview"]
    } else {
      st = r["status"]
      if (st == "ok") ok_runs++
      else if (st == "interrupted") int_runs++
      else fail_runs++

      if (sid != "") uniq_sess[sid] = 1
      if (r["mode"] == "resume") resumed_runs++
      if (r["scene"] == "review.l3") l3_runs++
      if (r["caller"] == "antigravity") agy_runs++
      else if (r["caller"] == "claude-code") cc_runs++
      else other_runs++
      if (conv_id != "") uniq_conv[conv_id] = 1

      tot_dur += (r["duration_ms"] + 0)
      dedup_tok += delta_tok
      if (has_tok) raw_tok += (tok_raw + 0)

      sc_key = (r["scene"] != "" ? r["scene"] : "(none)")
      sc_cnt[sc_key]++; sc_tok[sc_key] += delta_tok
      if (st == "ok") sc_ok[sc_key]++

      md_key = (r["effective_model"] != "" ? r["effective_model"] : "(default)")
      md_cnt[md_key]++; md_tok[md_key] += delta_tok
      if (st == "ok") md_ok[md_key]++

      rp_src = (r["repo_root"] != "" ? r["repo_root"] : (r["effective_cwd"] != "" ? r["effective_cwd"] : r["cwd"]))
      rp_key = basename_str(rp_src)
      rp_cnt[rp_key]++; rp_tok[rp_key] += delta_tok
      if (st == "ok") rp_ok[rp_key]++
    }
  }
  END {
    if (action == "recent") {
      if (match_count == 0) {
        if (!json_out) printf "No matching audit records (total in ledger: %d).\n", total_ledger
        exit 0
      }
      start_i = match_count
      end_i = match_count - limit + 1
      if (end_i < 1) end_i = 1
      if (json_out) {
        for (i = start_i; i >= end_i; i--) print m_raw[i]
        exit 0
      }
      printf "%-25s %-19s %-16s %-9s %-14s %-6s %-11s %7s %9s %-8s %s\n", \
        "RUN_ID", "STARTED_UTC", "REPO", "SCENE", "MODEL", "EFFORT", "STATUS", "DUR", "TOKENS", "CONV", "PREVIEW"
      for (i = start_i; i >= end_i; i--) {
        ts = m_started[i]
        gsub(/T/, " ", ts)
        gsub(/Z$/, "", ts)
        conv_short = (m_conv[i] != "" ? substr(m_conv[i], 1, 8) : "-")
        tok_s = (m_tok[i] != "" ? fmt_commas(m_tok[i]) : "-")
        printf "%-25s %-19s %-16s %-9s %-14s %-6s %-11s %7s %9s %-8s %s\n", \
          m_rid[i], ts, utf8_trunc(basename_str(m_repo[i]), 16), utf8_trunc(m_scene[i], 9), \
          utf8_trunc(m_model[i], 14), utf8_trunc(m_effort[i], 6), m_status[i], \
          fmt_dur(m_dur[i]), tok_s, conv_short, utf8_trunc(m_prev[i], 48)
      }
      shown = start_i - end_i + 1
      printf "\nShowing %d of %d matching run(s) (total in ledger: %d). Use --show <run_id> for details.\n", shown, match_count, total_ledger
      exit 0
    }

    # --stats output
    u_sess = 0; for (k in uniq_sess) u_sess++
    u_conv = 0; for (k in uniq_conv) u_conv++
    avg_dur = (match_count > 0 ? int(tot_dur / match_count) : 0)
    succ_pct = (match_count > 0 ? (ok_runs * 100.0 / match_count) : 0.0)

    if (json_out) {
      printf "{\"audit_dir\":%s,\"matching_runs\":%d,\"ok_runs\":%d,\"failed_runs\":%d,\"interrupted_runs\":%d,\"unique_sessions\":%d,\"resumed_runs\":%d,\"l3_runs\":%d,\"antigravity_runs\":%d,\"claude_code_runs\":%d,\"other_runs\":%d,\"unique_conversations\":%d,\"total_duration_ms\":%.0f,\"avg_duration_ms\":%.0f,\"deduped_tokens\":%.0f,\"raw_tokens\":%.0f,\"by_scene\":", \
        jstr(audit_dir), match_count, ok_runs, fail_runs, int_runs, u_sess, resumed_runs, l3_runs, agy_runs, cc_runs, other_runs, u_conv, tot_dur, avg_dur, dedup_tok, raw_tok
      emit_group_json(sc_cnt, sc_ok, sc_tok)
      printf ",\"by_model\":"
      emit_group_json(md_cnt, md_ok, md_tok)
      printf ",\"by_repo\":"
      emit_group_json(rp_cnt, rp_ok, rp_tok)
      printf "}\n"
      exit 0
    }

    print "Codex Worker Audit Summary"
    print "--------------------------"
    printf "Audit dir       : %s\n", audit_dir
    printf "Matching runs   : %d (ok: %d, failed: %d, interrupted: %d; success rate: %.1f%%)\n", match_count, ok_runs, fail_runs, int_runs, succ_pct
    printf "Unique sessions : %d (resumed runs: %d)\n", u_sess, resumed_runs
    printf "Frontier L3 runs: %d\n", l3_runs
    printf "Callers         : antigravity=%d, claude-code=%d, other=%d\n", agy_runs, cc_runs, other_runs
    printf "Conversations   : %d unique host conversation(s)\n", u_conv
    printf "Total duration  : %s (avg: %s)\n", fmt_dur(tot_dur), fmt_dur(avg_dur)
    printf "Tokens (deduped): %s (raw sum: %s)\n", fmt_commas(dedup_tok), fmt_commas(raw_tok)

    print_group_table("By scene", sc_cnt, sc_ok, sc_tok)
    print_group_table("By model", md_cnt, md_ok, md_tok)
    print_group_table("By repo", rp_cnt, rp_ok, rp_tok)
  }
' "$AUDIT_FILE"
          claude_session_title) R_CC_TITLE="$v" ;;
  [[ -n "$R_CC_TITLE" ]] && echo "cc_title       : $R_CC_TITLE"
  [[ -n "$R_CC_SESSION" && -n "$R_CC_ENTRY" ]] && echo "cc_entrypoint  : $R_CC_ENTRY"
          index(tolower(r["claude_session_title"]), f_grep) == 0 &&
