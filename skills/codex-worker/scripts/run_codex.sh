#!/usr/bin/env bash
set -euo pipefail

if [[ "${CODEX_WORKER_ACTIVE:-0}" == "1" ]]; then
  echo "error: nested run_codex.sh invocation is not allowed (CODEX_WORKER_ACTIVE=1)" >&2
  exit 2
fi

MODE="exec"
SCENE=""
LABEL=""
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
OUT_WRITTEN=0
LOG_FILE=""
LOG_USER_SET=0
REPORT_OUT_FILE=""
REPORT_LOG_FILE=""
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

AUDIT_MODE="full"
AUDIT_RAW_LOG="on-error"
AUDIT_RETENTION_DAYS="0"
AUDIT_DIR=""
AUDIT_LOCK_HELD=""
ACTIVE_BASE=""
ACTIVE_RECORD_FILE=""
ACTIVE_TMP_FILE=""
ACTIVE_PROMPT_FILE=""
ACTIVE_LOG_FILE=""

RUN_ID=""
STARTED_AT=""
STARTED_MS=""
FINISHED_AT=""
DURATION_MS=0

EXTRACTED_SESSION=""
EXTRACTED_WORKDIR=""
EXTRACTED_MODEL=""
EXTRACTED_EFFORT=""
EXTRACTED_SANDBOX=""
TOKENS_USED=""
TOKENS_USED_INT=""
EFFECTIVE_MODEL=""
EFFECTIVE_EFFORT=""
EFFECTIVE_SANDBOX=""
AGY_CONV_TITLE=""
AGY_CONV_TITLE_FINAL=0
CC_SESSION_TITLE=""
FINALIZED=0

cleanup() {
  if [[ -n "$AUDIT_LOCK_HELD" && -d "$AUDIT_LOCK_HELD" ]]; then
    rmdir -- "$AUDIT_LOCK_HELD" 2>/dev/null || true
    AUDIT_LOCK_HELD=""
  fi
  clear_active_run
  if [[ "$FINALIZED" -eq 0 && -n "$ACTIVE_LOG_FILE" ]]; then
    rm -f -- "$ACTIVE_LOG_FILE" 2>/dev/null || true
    ACTIVE_LOG_FILE=""
  fi
  if [[ ${#CLEANUP_FILES[@]} -gt 0 ]]; then
    rm -f -- "${CLEANUP_FILES[@]}"
  fi
}

clear_active_run() {
  if [[ -n "$ACTIVE_TMP_FILE" ]]; then
    rm -f -- "$ACTIVE_TMP_FILE" 2>/dev/null || true
    ACTIVE_TMP_FILE=""
  fi
  if [[ -n "$ACTIVE_RECORD_FILE" ]]; then
    rm -f -- "$ACTIVE_RECORD_FILE" 2>/dev/null || true
    ACTIVE_RECORD_FILE=""
  fi
  if [[ -n "$ACTIVE_PROMPT_FILE" ]]; then
    rm -f -- "$ACTIVE_PROMPT_FILE" 2>/dev/null || true
    ACTIVE_PROMPT_FILE=""
  fi
}

prepare_active_files() {
  # Fail-open: never block or abort Codex execution if the audit directory is unavailable.
  if [[ "$AUDIT_MODE" == "off" || -z "$AUDIT_DIR" ]]; then
    return 0
  fi
  local old_umask audit_existed=0 active_base active_prompt active_log
  old_umask="$(umask)"
  umask 077
  [[ -d "$AUDIT_DIR" ]] && audit_existed=1
  if mkdir -p -- "$AUDIT_DIR" 2>/dev/null; then
    [[ "$audit_existed" -eq 0 ]] && chmod 700 -- "$AUDIT_DIR" 2>/dev/null || true
    active_base="${AUDIT_DIR%/}/active"
    if [[ ! -L "$active_base" ]] && mkdir -p -- "$active_base" 2>/dev/null; then
      chmod 700 -- "$active_base" 2>/dev/null || true
      ACTIVE_BASE="$active_base"
      if [[ "$AUDIT_MODE" == "full" ]]; then
        if [[ "${HAS_PROMPT:-0}" -eq 1 && -f "${PROMPT_FILE:-}" && -s "${PROMPT_FILE:-}" ]]; then
          active_prompt="${active_base}/${RUN_ID}.prompt.txt"
          if cp -- "$PROMPT_FILE" "$active_prompt" 2>/dev/null; then
            chmod 600 -- "$active_prompt" 2>/dev/null || true
            ACTIVE_PROMPT_FILE="$active_prompt"
          fi
        fi
        if [[ "$LOG_USER_SET" -eq 0 ]]; then
          active_log="${active_base}/${RUN_ID}.log"
          if : >"$active_log" 2>/dev/null; then
            chmod 600 -- "$active_log" 2>/dev/null || true
            rm -f -- "$LOG_FILE" 2>/dev/null || true
            LOG_FILE="$active_log"
            ACTIVE_LOG_FILE="$active_log"
          fi
        fi
      fi
    fi
  fi
  umask "$old_umask"
  return 0
}

# Identify the coordinating host agent from the inherited environment.
# Claude Code is checked first: when hosts nest, it is the innermost caller.
detect_caller() {
  if [[ "${CLAUDECODE:-}" == "1" || -n "${CLAUDE_CODE_SESSION_ID:-}" ]]; then
    printf 'claude-code'
  elif [[ "${ANTIGRAVITY_AGENT:-}" == "1" || -n "${ANTIGRAVITY_CONVERSATION_ID:-}" ]]; then
    printf 'antigravity'
  else
    printf 'other'
  fi
}

# Collapse control chars/whitespace into a single line and truncate cleanly by UTF-8 codepoints.
sanitize_single_line() {
  local raw="$1"
  local max_len="${2:-120}"
  [[ -n "$raw" ]] || return 0
  LC_ALL=C S_RAW="$raw" S_MAX="$max_len" awk '
    BEGIN {
      for (i = 0; i < 256; i++) ord[sprintf("%c", i)] = i
      s = ENVIRON["S_RAW"]
      max_len = ENVIRON["S_MAX"] + 0
      if (max_len < 1) max_len = 120
      n = length(s)
      i = 1
      buf = ""
      prev_space = 1
      while (i <= n) {
        b = ord[substr(s, i, 1)]
        if (b < 128) step = 1
        else if (b < 224) step = 2
        else if (b < 240) step = 3
        else step = 4
        if (i + step - 1 > n) break
        tok = substr(s, i, step)
        i += step
        if (step == 1 && (b <= 32 || b == 127)) {
          if (!prev_space) {
            buf = buf " "
            prev_space = 1
          }
        } else {
          buf = buf tok
          prev_space = 0
        }
      }
      sub(/ +$/, "", buf)
      n = length(buf)
      i = 1; c = 0; cut = ""
      cut_limit = (max_len > 3) ? (max_len - 3) : max_len
      while (i <= n) {
        b = ord[substr(buf, i, 1)]
        if (b < 128) step = 1
        else if (b < 224) step = 2
        else if (b < 240) step = 3
        else step = 4
        if (i + step - 1 > n) break
        c++
        if (c <= cut_limit) cut = cut substr(buf, i, step)
        i += step
      }
      if (c > max_len) {
        sub(/ +$/, "", cut)
        if (max_len > 3) printf "%s...", cut
        else printf "%s", cut
      } else {
        printf "%s", buf
      }
    }
  ' 2>/dev/null || true
}

# Fetch the Antigravity conversation title via loopback ConversationService (fail-open).
refresh_antigravity_conversation_title() {
  [[ "$AGY_CONV_TITLE_FINAL" -eq 1 ]] && return 0
  local conv_id="${ANTIGRAVITY_CONVERSATION_ID:-}"
  local ls_addr="${ANTIGRAVITY_LS_ADDRESS:-}"
  local csrf="${ANTIGRAVITY_CSRF_TOKEN:-}"
  [[ -n "$conv_id" && -n "$ls_addr" && -n "$csrf" ]] || return 0
  # Reject ASCII control chars before building HTTP headers or JSON payload.
  if [[ "$conv_id" == *[[:cntrl:]]* || "$csrf" == *[[:cntrl:]]* ]]; then
    return 0
  fi
  # Only allow loopback addresses so CSRF tokens are never sent off-machine.
  local loopback_re='^(localhost|127\.0\.0\.1|\[::1\]):([0-9]{1,5})$'
  [[ "$ls_addr" =~ $loopback_re ]] || return 0
  local ls_port="${BASH_REMATCH[2]}"
  ls_port="${ls_port#"${ls_port%%[!0]*}"}"
  [[ -n "$ls_port" && "$ls_port" -ge 1 && "$ls_port" -le 65535 ]] || return 0
  command -v curl >/dev/null 2>&1 || return 0

  local escaped_csrf="${csrf//\\/\\\\}"
  escaped_csrf="${escaped_csrf//\"/\\\"}"
  local escaped_conv="${conv_id//\\/\\\\}"
  escaped_conv="${escaped_conv//\"/\\\"}"

  local resp=""
  # Disable ~/.curlrc (-q) and proxies (--noproxy '*'), and pass headers via stdin so the token stays out of argv.
  resp="$(
    curl -q --noproxy '*' -sS -f --connect-timeout 1 --max-time 1 -X POST \
      -K - \
      -d "{\"conversationId\":\"${escaped_conv}\"}" \
      "http://${ls_addr}/product.v1.ConversationService/GetConversation" <<EOF 2>/dev/null || true
header = "Content-Type: application/json"
header = "Connect-Protocol-Version: 1"
header = "x-antigravity-csrf-token: ${escaped_csrf}"
EOF
  )"
  [[ -n "$resp" ]] || return 0

  local parsed=""
  if command -v node >/dev/null 2>&1; then
    parsed="$(printf '%s' "$resp" | node -e '
      try {
        const d = JSON.parse(require("fs").readFileSync(0, "utf8"));
        const c = (d && typeof d.conversation === "object" && d.conversation) ? d.conversation : (d || {});
        const clean = (v) => (typeof v === "string" ? v.replace(/[\r\n\t]+/g, " ").trim() : "");
        const t = clean(c.annotations && c.annotations.title);
        const s = clean(c.state && c.state.summary);
        if (t) process.stdout.write("final\t" + t);
        else if (s) process.stdout.write("fallback\t" + s);
      } catch {}
    ' 2>/dev/null || true)"
  elif command -v python3 >/dev/null 2>&1; then
    parsed="$(printf '%s' "$resp" | python3 -I -c '
import json, re, sys
try:
    d = json.load(sys.stdin)
    c = d.get("conversation") if isinstance(d, dict) and isinstance(d.get("conversation"), dict) else (d if isinstance(d, dict) else {})
    def clean(v):
        return re.sub(r"[\r\n\t]+", " ", v).strip() if isinstance(v, str) else ""
    t = clean((c.get("annotations") or {}).get("title") if isinstance(c.get("annotations"), dict) else "")
    s = clean((c.get("state") or {}).get("summary") if isinstance(c.get("state"), dict) else "")
    if t:
        sys.stdout.write("final\t" + t)
    elif s:
        sys.stdout.write("fallback\t" + s)
except Exception:
    pass
' 2>/dev/null || true)"
  fi
  [[ -n "$parsed" ]] || return 0

  local kind="${parsed%%$'\t'*}"
  local raw_title="${parsed#*$'\t'}"
  local clean_title=""
  clean_title="$(sanitize_single_line "$raw_title" 120)"
  [[ -n "$clean_title" ]] || return 0
  if [[ "$kind" == "final" ]]; then
    AGY_CONV_TITLE="$clean_title"
    AGY_CONV_TITLE_FINAL=1
  elif [[ "$AGY_CONV_TITLE_FINAL" -eq 0 ]]; then
    AGY_CONV_TITLE="$clean_title"
  fi
}

# Look up the Claude Code session title from local project transcripts (fail-open).
refresh_claude_session_title() {
  local session_id="${CLAUDE_CODE_SESSION_ID:-}"
  local uuid_re='^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$'
  [[ "$session_id" =~ $uuid_re ]] || return 0

  local cfg_dir="${CLAUDE_CONFIG_DIR:-}"
  if [[ -z "$cfg_dir" ]]; then
    [[ -n "${HOME:-}" ]] || return 0
    cfg_dir="${HOME%/}/.claude"
  else
    cfg_dir="$(expand_tilde_path "$cfg_dir")"
  fi
  local projects_dir="${cfg_dir%/}/projects"
  [[ -d "$projects_dir" ]] || return 0

  local raw_title=""
  if command -v node >/dev/null 2>&1; then
    raw_title="$(
      node -e '
        const fs = require("fs");
        const path = require("path");
        const MAX_BYTES = 2 * 1024 * 1024;
        try {
          const projectsDir = process.argv[1] || "";
          const sid = process.argv[2] || "";
          if (!projectsDir || !sid) process.exit(0);
          const projectsReal = fs.realpathSync(projectsDir);
          const isInside = (target) => {
            const rel = path.relative(projectsReal, target);
            return Boolean(rel) && !rel.startsWith("..") && !path.isAbsolute(rel);
          };
          let bestPath = "";
          let bestMtime = -1;
          for (const ent of fs.readdirSync(projectsReal, { withFileTypes: true })) {
            const subdir = path.join(projectsReal, ent.name);
            let subdirReal;
            try {
              subdirReal = fs.realpathSync(subdir);
              if (!isInside(subdirReal) || !fs.statSync(subdirReal).isDirectory()) continue;
            } catch {
              continue;
            }
            const cand = path.join(subdirReal, sid + ".jsonl");
            try {
              const candReal = fs.realpathSync(cand);
              if (!isInside(candReal)) continue;
              const st = fs.statSync(candReal);
              if (!st.isFile()) continue;
              if (st.mtimeMs > bestMtime) {
                bestMtime = st.mtimeMs;
                bestPath = candReal;
              }
            } catch {
              continue;
            }
          }
          if (!bestPath) process.exit(0);
          const fd = fs.openSync(bestPath, "r");
          let text = "";
          try {
            const size = fs.fstatSync(fd).size;
            if (size <= 0) process.exit(0);
            const start = size > MAX_BYTES ? size - MAX_BYTES : 0;
            const len = size - start;
            const buf = Buffer.allocUnsafe(len);
            let off = 0;
            while (off < len) {
              const n = fs.readSync(fd, buf, off, len - off, start + off);
              if (n <= 0) break;
              off += n;
            }
            text = buf.subarray(0, off).toString("utf8");
            if (start > 0) {
              const nl = text.indexOf("\n");
              if (nl >= 0) text = text.slice(nl + 1);
            }
          } finally {
            fs.closeSync(fd);
          }
          const lines = text.split(/\r?\n/);
          let customTitle = "";
          let aiTitle = "";
          for (let i = lines.length - 1; i >= 0; i--) {
            const ln = lines[i];
            if (!ln || (!ln.includes("custom-title") && !ln.includes("ai-title"))) continue;
            let obj;
            try {
              obj = JSON.parse(ln);
            } catch {
              continue;
            }
            if (!obj || typeof obj !== "object") continue;
            if (Object.prototype.hasOwnProperty.call(obj, "sessionId") && obj.sessionId !== undefined && obj.sessionId !== null && obj.sessionId !== sid) {
              continue;
            }
            if (obj.type === "custom-title" && typeof obj.customTitle === "string") {
              const v = obj.customTitle.replace(/[\x00-\x1F\x7F]+/g, " ").trim();
              if (v) {
                customTitle = obj.customTitle;
                break;
              }
            } else if (!aiTitle && obj.type === "ai-title" && typeof obj.aiTitle === "string") {
              const v = obj.aiTitle.replace(/[\x00-\x1F\x7F]+/g, " ").trim();
              if (v) aiTitle = obj.aiTitle;
            }
          }
          const chosen = customTitle || aiTitle;
          if (chosen) process.stdout.write(chosen);
        } catch {}
      ' -- "$projects_dir" "$session_id" 2>/dev/null || true
    )"
  elif command -v python3 >/dev/null 2>&1; then
    raw_title="$(
      python3 -I -c '
import json, os, re, sys
MAX_BYTES = 2 * 1024 * 1024
try:
    projects_dir = sys.argv[1] if len(sys.argv) > 1 else ""
    sid = sys.argv[2] if len(sys.argv) > 2 else ""
    if not projects_dir or not sid:
        sys.exit(0)
    projects_real = os.path.realpath(projects_dir)
    if not os.path.isdir(projects_real):
        sys.exit(0)
    def is_inside(target):
        try:
            return os.path.commonpath([projects_real, target]) == projects_real and target != projects_real
        except ValueError:
            return False
    best_path = ""
    best_mtime = -1.0
    for name in os.listdir(projects_real):
        subdir = os.path.join(projects_real, name)
        subdir_real = os.path.realpath(subdir)
        if not is_inside(subdir_real) or not os.path.isdir(subdir_real):
            continue
        cand = os.path.join(subdir_real, sid + ".jsonl")
        if not os.path.exists(cand):
            continue
        cand_real = os.path.realpath(cand)
        if not is_inside(cand_real) or not os.path.isfile(cand_real):
            continue
        st = os.stat(cand_real)
        if st.st_mtime > best_mtime:
            best_mtime = st.st_mtime
            best_path = cand_real
    if not best_path:
        sys.exit(0)
    with open(best_path, "rb") as f:
        f.seek(0, os.SEEK_END)
        size = f.tell()
        if size <= 0:
            sys.exit(0)
        start = size - MAX_BYTES if size > MAX_BYTES else 0
        f.seek(start)
        data = f.read(size - start)
    text = data.decode("utf-8", errors="replace")
    if start > 0:
        nl = text.find("\n")
        if nl >= 0:
            text = text[nl + 1:]
    custom_title = ""
    ai_title = ""
    for ln in reversed(text.splitlines()):
        if not ln or ("custom-title" not in ln and "ai-title" not in ln):
            continue
        try:
            obj = json.loads(ln)
        except Exception:
            continue
        if not isinstance(obj, dict):
            continue
        if "sessionId" in obj and obj["sessionId"] is not None and obj["sessionId"] != sid:
            continue
        t = obj.get("type")
        if t == "custom-title" and isinstance(obj.get("customTitle"), str):
            if re.sub(r"[\x00-\x1f\x7f]+", " ", obj["customTitle"]).strip():
                custom_title = obj["customTitle"]
                break
        elif not ai_title and t == "ai-title" and isinstance(obj.get("aiTitle"), str):
            if re.sub(r"[\x00-\x1f\x7f]+", " ", obj["aiTitle"]).strip():
                ai_title = obj["aiTitle"]
    chosen = custom_title or ai_title
    if chosen:
        sys.stdout.write(chosen)
except Exception:
    pass
' "$projects_dir" "$session_id" 2>/dev/null || true
    )"
  fi
  [[ -n "$raw_title" ]] || return 0
  local clean_title=""
  clean_title="$(sanitize_single_line "$raw_title" 120)"
  [[ -n "$clean_title" ]] || return 0
  CC_SESSION_TITLE="$clean_title"
}

write_active_record() {
  if [[ -z "$ACTIVE_BASE" || -L "$ACTIVE_BASE" || "$FINALIZED" -eq 1 || "$TERMINATING" -eq 1 ]]; then
    return 0
  fi
  local old_umask caller="other" caller_cwd="$CWD" repo_root="" git_branch="" git_head=""
  local review_flag_str="" record_session="" resumed_session="" prompt_chars=0 prompt_preview=""
  local sandbox_val="$SANDBOX" worktree_bool="false" active_log_ref="" json_line=""
  local tmp_file="${ACTIVE_BASE}/.${RUN_ID}.json.tmp"
  local dest_file="${ACTIVE_BASE}/${RUN_ID}.json"

  old_umask="$(umask)"
  umask 077

  caller="$(detect_caller)"
  refresh_antigravity_conversation_title
  refresh_claude_session_title
  if [[ "$MODE" == "resume" && "$CWD_SET" -eq 0 ]]; then
    caller_cwd=""
  fi
  if [[ -n "$caller_cwd" && -d "$caller_cwd" ]] && command -v git >/dev/null 2>&1; then
    repo_root="$(git -C "$caller_cwd" rev-parse --show-toplevel 2>/dev/null || true)"
    if [[ -n "$repo_root" && -d "$repo_root" ]]; then
      repo_root="$(resolve_existing_dir "$repo_root" 2>/dev/null || printf '%s' "$repo_root")"
    fi
    git_branch="$(git -C "$caller_cwd" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    git_head="$(git -C "$caller_cwd" rev-parse --short HEAD 2>/dev/null || true)"
  fi
  if [[ ${#REVIEW_SELECTOR[@]} -gt 0 ]]; then
    review_flag_str="${REVIEW_SELECTOR[*]}"
  fi
  if [[ "$MODE" == "resume" ]]; then
    record_session="$SESSION_ID"
    resumed_session="$SESSION_ID"
    [[ "$SANDBOX_SET" -eq 0 ]] && sandbox_val=""
  elif [[ "$MODE" == "review" ]]; then
    sandbox_val="read-only"
  fi
  [[ "$WORKTREE" -eq 1 ]] && worktree_bool="true"
  if [[ "${HAS_PROMPT:-0}" -eq 1 && -f "${PROMPT_FILE:-}" ]]; then
    prompt_chars="$(count_file_chars "$PROMPT_FILE")"
    prompt_preview="$(make_prompt_preview "$PROMPT_FILE")"
  fi
  if [[ -n "$ACTIVE_LOG_FILE" ]]; then
    active_log_ref="$ACTIVE_LOG_FILE"
  elif [[ "$LOG_USER_SET" -eq 1 && -n "$LOG_FILE" ]]; then
    active_log_ref="$LOG_FILE"
  fi

  json_line="$(
    LC_ALL=C \
    A_RUN_ID="$RUN_ID" \
    A_STARTED_AT="$STARTED_AT" \
    A_WRAPPER_PID="$$" \
    A_CHILD_PID="${CHILD_PID:-0}" \
    A_CALLER="$caller" \
    A_AGY_CONV="${ANTIGRAVITY_CONVERSATION_ID:-}" \
    A_AGY_CONV_TITLE="$AGY_CONV_TITLE" \
    A_AGY_TRAJ="${ANTIGRAVITY_TRAJECTORY_ID:-}" \
    A_AGY_PROJ="${ANTIGRAVITY_PROJECT_ID:-}" \
    A_CC_SESSION="${CLAUDE_CODE_SESSION_ID:-}" \
    A_CC_TITLE="$CC_SESSION_TITLE" \
    A_CC_ENTRY="${CLAUDE_CODE_ENTRYPOINT:-}" \
    A_MODE="$MODE" \
    A_SCENE="$SCENE" \
    A_LABEL="$LABEL" \
    A_REQ_MODEL="$MODEL" \
    A_REQ_EFFORT="$EFFORT" \
    A_SANDBOX="$sandbox_val" \
    A_WORKTREE="$worktree_bool" \
    A_REVIEW_FLAG="$review_flag_str" \
    A_REPO_ROOT="$repo_root" \
    A_CWD="$caller_cwd" \
    A_GIT_BRANCH="$git_branch" \
    A_GIT_HEAD="$git_head" \
    A_SESSION_ID="$record_session" \
    A_RESUMED_SESSION_ID="$resumed_session" \
    A_PROMPT_CHARS="$prompt_chars" \
    A_PROMPT_PREVIEW="$prompt_preview" \
    A_PROMPT_FILE="$ACTIVE_PROMPT_FILE" \
    A_LOG_FILE="$active_log_ref" \
    awk '
      function jstr(s,    i, n, c, out) {
        out = "\""
        n = length(s)
        for (i = 1; i <= n; i++) {
          c = substr(s, i, 1)
          if (c == "\\") out = out "\\\\"
          else if (c == "\"") out = out "\\\""
          else if (c in ctrl) out = out ctrl[c]
          else out = out c
        }
        return out "\""
      }
      BEGIN {
        for (i = 0; i < 32; i++) ctrl[sprintf("%c", i)] = sprintf("\\u%04x", i)
        ctrl["\b"] = "\\b"; ctrl["\f"] = "\\f"; ctrl["\n"] = "\\n"; ctrl["\r"] = "\\r"; ctrl["\t"] = "\\t"
        wpid = (ENVIRON["A_WRAPPER_PID"] ~ /^[0-9]+$/) ? ENVIRON["A_WRAPPER_PID"] : "0"
        cpid = (ENVIRON["A_CHILD_PID"] ~ /^[0-9]+$/) ? ENVIRON["A_CHILD_PID"] : "0"
        printf "{\"schema_version\":1"
        printf ",\"run_id\":%s", jstr(ENVIRON["A_RUN_ID"])
        printf ",\"status\":\"running\""
        printf ",\"started_at\":%s", jstr(ENVIRON["A_STARTED_AT"])
        printf ",\"wrapper_pid\":%s", wpid
        printf ",\"child_pid\":%s", cpid
        printf ",\"caller\":%s", jstr(ENVIRON["A_CALLER"])
        printf ",\"antigravity_conversation_id\":%s", jstr(ENVIRON["A_AGY_CONV"])
        printf ",\"antigravity_conversation_title\":%s", jstr(ENVIRON["A_AGY_CONV_TITLE"])
        printf ",\"antigravity_trajectory_id\":%s", jstr(ENVIRON["A_AGY_TRAJ"])
        printf ",\"antigravity_project_id\":%s", jstr(ENVIRON["A_AGY_PROJ"])
        printf ",\"claude_session_id\":%s", jstr(ENVIRON["A_CC_SESSION"])
        printf ",\"claude_session_title\":%s", jstr(ENVIRON["A_CC_TITLE"])
        printf ",\"claude_entrypoint\":%s", jstr(ENVIRON["A_CC_ENTRY"])
        printf ",\"mode\":%s", jstr(ENVIRON["A_MODE"])
        printf ",\"scene\":%s", jstr(ENVIRON["A_SCENE"])
        printf ",\"label\":%s", jstr(ENVIRON["A_LABEL"])
        printf ",\"requested_model\":%s", jstr(ENVIRON["A_REQ_MODEL"])
        printf ",\"effective_model\":%s", jstr(ENVIRON["A_REQ_MODEL"])
        printf ",\"requested_effort\":%s", jstr(ENVIRON["A_REQ_EFFORT"])
        printf ",\"effective_effort\":%s", jstr(ENVIRON["A_REQ_EFFORT"])
        printf ",\"sandbox\":%s", jstr(ENVIRON["A_SANDBOX"])
        printf ",\"worktree\":%s", ENVIRON["A_WORKTREE"]
        printf ",\"review_flag\":%s", jstr(ENVIRON["A_REVIEW_FLAG"])
        printf ",\"repo_root\":%s", jstr(ENVIRON["A_REPO_ROOT"])
        printf ",\"cwd\":%s", jstr(ENVIRON["A_CWD"])
        printf ",\"effective_cwd\":%s", jstr(ENVIRON["A_CWD"])
        printf ",\"git_branch\":%s", jstr(ENVIRON["A_GIT_BRANCH"])
        printf ",\"git_head\":%s", jstr(ENVIRON["A_GIT_HEAD"])
        printf ",\"session_id\":%s", jstr(ENVIRON["A_SESSION_ID"])
        printf ",\"resumed_session_id\":%s", jstr(ENVIRON["A_RESUMED_SESSION_ID"])
        printf ",\"prompt_chars\":%s", ENVIRON["A_PROMPT_CHARS"]
        printf ",\"prompt_preview\":%s", jstr(ENVIRON["A_PROMPT_PREVIEW"])
        printf ",\"prompt_file\":%s", jstr(ENVIRON["A_PROMPT_FILE"])
        printf ",\"log_file\":%s", jstr(ENVIRON["A_LOG_FILE"])
        printf ",\"err_file\":\"\""
        printf "}\n"
      }
    ' 2>/dev/null || true)"

  if [[ -n "$json_line" && "$FINALIZED" -eq 0 && "$TERMINATING" -eq 0 ]]; then
    ACTIVE_TMP_FILE="$tmp_file"
    if printf '%s\n' "$json_line" >"$tmp_file" 2>/dev/null; then
      chmod 600 -- "$tmp_file" 2>/dev/null || true
      if mv -f -- "$tmp_file" "$dest_file" 2>/dev/null; then
        ACTIVE_TMP_FILE=""
        ACTIVE_RECORD_FILE="$dest_file"
      else
        rm -f -- "$tmp_file" 2>/dev/null || true
        ACTIVE_TMP_FILE=""
      fi
    else
      ACTIVE_TMP_FILE=""
    fi
  fi
  umask "$old_umask"
  return 0
}

now_ms() {
  if command -v perl >/dev/null 2>&1; then
    perl -MTime::HiRes=time -e 'printf "%.0f\n", time() * 1000' 2>/dev/null && return 0
  fi
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import time; print(int(time.time() * 1000))' 2>/dev/null && return 0
  fi
  printf '%s000\n' "$(date +%s)"
}

generate_run_id() {
  local stamp="$1"
  local rand=""
  stamp="${stamp//-/}"
  stamp="${stamp//:/}"
  if [[ -r /dev/urandom ]] && command -v od >/dev/null 2>&1; then
    rand="$(od -An -tx1 -N4 /dev/urandom 2>/dev/null | tr -d ' \t\r\n' || true)"
  fi
  if [[ -z "$rand" ]]; then
    printf -v rand '%04x%04x' "$(( $$ % 65536 ))" "$(( ${RANDOM:-0} % 65536 ))"
  fi
  printf '%s_%s\n' "$stamp" "$rand"
}

expand_tilde_path() {
  local p="$1"
  case "$p" in
    "~")
      printf '%s\n' "${HOME:-}"
      ;;
    "~/"*)
      printf '%s/%s\n' "${HOME%/}" "${p:2}"
      ;;
    *)
      printf '%s\n' "$p"
      ;;
  esac
}

format_cutoff_stamp() {
  local days="$1"
  local now_sec cutoff_sec out=""
  now_sec="$(date +%s)"
  if [[ "$days" -gt 36500 ]]; then
    printf '00000000T000000Z\n'
    return 0
  fi
  cutoff_sec=$((now_sec - days * 86400))
  if [[ "$cutoff_sec" -le 0 ]]; then
    printf '19700101T000000Z\n'
    return 0
  fi
  out="$(date -u -r "$cutoff_sec" '+%Y%m%dT%H%M%SZ' 2>/dev/null || true)"
  if [[ -z "$out" ]]; then
    out="$(date -u -d "@$cutoff_sec" '+%Y%m%dT%H%M%SZ' 2>/dev/null || true)"
  fi
  if [[ -z "$out" ]] && command -v perl >/dev/null 2>&1; then
    out="$(perl -MPOSIX=strftime -e 'print strftime("%Y%m%dT%H%M%SZ", gmtime($ARGV[0]))' "$cutoff_sec" 2>/dev/null || true)"
  fi
  if [[ -z "$out" ]] && command -v python3 >/dev/null 2>&1; then
    out="$(python3 -c 'import datetime,sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ"))' "$cutoff_sec" 2>/dev/null || true)"
  fi
  if [[ "$out" =~ ^[0-9]{8}T[0-9]{6}Z$ ]]; then
    printf '%s\n' "$out"
  fi
}

extract_log_metadata() {
  EXTRACTED_SESSION=""
  EXTRACTED_WORKDIR=""
  EXTRACTED_MODEL=""
  EXTRACTED_EFFORT=""
  EXTRACTED_SANDBOX=""
  TOKENS_USED=""
  TOKENS_USED_INT=""

  if [[ "$LOG_READY" -eq 1 && -f "$LOG_FILE" ]]; then
    local parsed line key val
    parsed="$(awk '
      {
        sub(/\r$/, "")
        if (sess == "" && $0 ~ /^session id:[[:space:]]*/) {
          v = $0; sub(/^session id:[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v); sess = v
        }
        if (wd == "" && $0 ~ /^workdir:[[:space:]]*/) {
          v = $0; sub(/^workdir:[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v); wd = v
        }
        if (mod == "" && $0 ~ /^model:[[:space:]]*/) {
          v = $0; sub(/^model:[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v); mod = v
        }
        if (eff == "" && $0 ~ /^reasoning effort:[[:space:]]*/) {
          v = $0; sub(/^reasoning effort:[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v); eff = v
        }
        if (sb == "" && $0 ~ /^sandbox:[[:space:]]*/) {
          v = $0; sub(/^sandbox:[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v); sb = v
        }
        if (prev == "tokens used" && $0 ~ /^[[:space:]]*[0-9][0-9,]*[[:space:]]*$/) {
          v = $0; gsub(/[[:space:]]/, "", v); tok = v
        }
        prev = $0
      }
      END {
        if (sess != "") printf "session=%s\n", sess
        if (wd != "") printf "workdir=%s\n", wd
        if (mod != "") printf "model=%s\n", mod
        if (eff != "") printf "effort=%s\n", eff
        if (sb != "") printf "sandbox=%s\n", sb
        if (tok != "") printf "tokens=%s\n", tok
      }
    ' "$LOG_FILE" 2>/dev/null || true)"
    while IFS= read -r line; do
      key="${line%%=*}"
      val="${line#*=}"
      case "$key" in
        session) EXTRACTED_SESSION="$val" ;;
        workdir) EXTRACTED_WORKDIR="$val" ;;
        model) EXTRACTED_MODEL="$val" ;;
        effort) EXTRACTED_EFFORT="$val" ;;
        sandbox) EXTRACTED_SANDBOX="$val" ;;
        tokens) TOKENS_USED="$val" ;;
      esac
    done <<< "$parsed"
  fi

  if [[ -n "$TOKENS_USED" ]]; then
    TOKENS_USED_INT="${TOKENS_USED//,/}"
  fi

  EFFECTIVE_MODEL="${EXTRACTED_MODEL:-$MODEL}"
  EFFECTIVE_EFFORT="${EXTRACTED_EFFORT:-$EFFORT}"
  if [[ "$MODE" == "review" ]]; then
    EFFECTIVE_SANDBOX="read-only"
  elif [[ "$MODE" == "resume" && "$SANDBOX_SET" -eq 0 ]]; then
    EFFECTIVE_SANDBOX="${EXTRACTED_SANDBOX:-}"
  else
    EFFECTIVE_SANDBOX="${EXTRACTED_SANDBOX:-$SANDBOX}"
  fi
}

make_prompt_preview() {
  local file="$1"
  if [[ ! -f "$file" || ! -s "$file" ]]; then
    return 0
  fi
  LC_ALL=C awk '
    BEGIN {
      for (i = 0; i < 256; i++) ord[sprintf("%c", i)] = i
      buf = ""
      chars = 0
      truncated = 0
      prev_space = 1
    }
    {
      if (NR > 1 && !prev_space && chars < 161) {
        buf = buf " "
        chars++
        prev_space = 1
      }
      n = length($0)
      i = 1
      while (i <= n && chars < 161) {
        b = ord[substr($0, i, 1)]
        if (b < 128) step = 1
        else if (b < 224) step = 2
        else if (b < 240) step = 3
        else step = 4
        if (i + step - 1 > n) break
        tok = substr($0, i, step)
        i += step
        if (step == 1 && (tok == " " || tok == "\t" || tok == "\r" || tok == "\n")) {
          if (!prev_space) {
            buf = buf " "
            chars++
            prev_space = 1
          }
        } else {
          buf = buf tok
          chars++
          prev_space = 0
        }
      }
      if (chars >= 161) {
        truncated = 1
        exit
      }
    }
    END {
      sub(/ +$/, "", buf)
      # Recount UTF-8 codepoints and truncate cleanly to 157 chars + "..." if > 160.
      n = length(buf)
      i = 1; c = 0; cut = ""
      while (i <= n) {
        b = ord[substr(buf, i, 1)]
        if (b < 128) step = 1
        else if (b < 224) step = 2
        else if (b < 240) step = 3
        else step = 4
        if (i + step - 1 > n) break
        c++
        if (c <= 157) cut = cut substr(buf, i, step)
        i += step
      }
      if (truncated || c > 160) printf "%s...", cut
      else printf "%s", buf
    }
  ' "$file" 2>/dev/null || true
}

count_file_chars() {
  local file="$1"
  local cnt=""
  if [[ ! -f "$file" || ! -s "$file" ]]; then
    printf '0\n'
    return 0
  fi
  cnt="$(wc -m <"$file" 2>/dev/null | tr -d '[:space:]' || true)"
  if [[ -z "$cnt" || "$cnt" == *[!0-9]* ]]; then
    cnt="$(wc -c <"$file" 2>/dev/null | tr -d '[:space:]' || true)"
  fi
  printf '%s\n' "${cnt:-0}"
}

prune_expired_runs() {
  local runs_root="$1"
  local days="$2"
  local cutoff runs_real month_dir run_dir run_real base stamp
  if [[ "$days" -le 0 || ! -d "$runs_root" || -L "$runs_root" ]]; then
    return 0
  fi
  runs_real="$(resolve_existing_dir "$runs_root" 2>/dev/null || true)"
  [[ -n "$runs_real" && "$runs_real" != "/" ]] || return 0
  cutoff="$(format_cutoff_stamp "$days")"
  [[ "$cutoff" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || return 0
  for month_dir in "$runs_real"/*; do
    [[ -d "$month_dir" && ! -L "$month_dir" ]] || continue
    for run_dir in "$month_dir"/*; do
      [[ -d "$run_dir" && ! -L "$run_dir" ]] || continue
      base="$(basename -- "$run_dir")"
      stamp="${base%%_*}"
      if [[ "$stamp" =~ ^[0-9]{8}T[0-9]{6}Z$ && "$stamp" < "$cutoff" ]]; then
        run_real="$(resolve_existing_dir "$run_dir" 2>/dev/null || true)"
        if [[ -n "$run_real" && "$run_real" == "${runs_real%/}/"* ]]; then
          rm -rf -- "$run_real" 2>/dev/null || true
        fi
      fi
    done
    rmdir -- "$month_dir" 2>/dev/null || true
  done
}

record_audit() {
  local norm_status="$1"
  local exit_code="$2"

  REPORT_OUT_FILE="$OUT_FILE"
  REPORT_LOG_FILE="$LOG_FILE"

  if [[ "$AUDIT_MODE" == "off" ]]; then
    return 0
  fi
  if [[ -z "$AUDIT_DIR" ]]; then
    echo "warning: codex-worker audit directory could not be resolved; skipping audit record" >&2
    return 0
  fi

  local old_umask audit_ok=1
  old_umask="$(umask)"
  umask 077

  local month_part="${STARTED_AT:0:7}"
  [[ -n "$month_part" ]] || month_part="unknown"

  local run_dir="" saved_prompt="" saved_out="" saved_log=""
  local save_raw_log=0
  if [[ "$AUDIT_RAW_LOG" == "always" ]] || [[ "$AUDIT_RAW_LOG" == "on-error" && "$exit_code" -ne 0 ]]; then
    save_raw_log=1
  fi

  local audit_dir_existed=0
  [[ -d "$AUDIT_DIR" ]] && audit_dir_existed=1
  if ! mkdir -p -- "$AUDIT_DIR" 2>/dev/null; then
    audit_ok=0
  elif [[ "$audit_dir_existed" -eq 0 ]]; then
    chmod 700 -- "$AUDIT_DIR" 2>/dev/null || true
  fi

  if [[ "$audit_ok" -eq 1 && "$AUDIT_MODE" == "full" ]]; then
    local runs_base="${AUDIT_DIR%/}/runs"
    local month_base="${runs_base}/${month_part}"
    run_dir="${month_base}/${RUN_ID}"
    if [[ -L "$runs_base" || -L "$month_base" ]]; then
      audit_ok=0
      run_dir=""
    elif ! mkdir -p -- "$run_dir" 2>/dev/null; then
      audit_ok=0
      run_dir=""
    else
      chmod 700 -- "$run_dir" 2>/dev/null || true
      if [[ "${HAS_PROMPT:-0}" -eq 1 && -f "${PROMPT_FILE:-}" && -s "${PROMPT_FILE:-}" ]]; then
        if cp -- "$PROMPT_FILE" "$run_dir/prompt.txt" 2>/dev/null; then
          chmod 600 -- "$run_dir/prompt.txt" 2>/dev/null || true
          saved_prompt="$run_dir/prompt.txt"
        else
          audit_ok=0
        fi
      fi
      if [[ -n "${RUN_OUT_FILE:-}" && -f "$RUN_OUT_FILE" && -s "$RUN_OUT_FILE" ]]; then
        if cp -- "$RUN_OUT_FILE" "$run_dir/output.md" 2>/dev/null; then
          chmod 600 -- "$run_dir/output.md" 2>/dev/null || true
          saved_out="$run_dir/output.md"
        else
          audit_ok=0
        fi
      fi
      if [[ "$save_raw_log" -eq 1 && "$LOG_READY" -eq 1 && -f "$LOG_FILE" ]]; then
        if cp -- "$LOG_FILE" "$run_dir/raw.log" 2>/dev/null; then
          chmod 600 -- "$run_dir/raw.log" 2>/dev/null || true
          saved_log="$run_dir/raw.log"
        else
          audit_ok=0
        fi
      fi
    fi
  fi

  local caller=""
  caller="$(detect_caller)"
  # If the start-time lookup did not yet observe an official annotations.title
  # (e.g. first turn of a brand-new conversation), retry once before persisting.
  if [[ "$norm_status" != "interrupted" && "$AGY_CONV_TITLE_FINAL" -eq 0 ]]; then
    refresh_antigravity_conversation_title
  fi
  if [[ "$norm_status" != "interrupted" ]]; then
    refresh_claude_session_title
  fi

  local caller_cwd="$CWD"
  if [[ "$MODE" == "resume" && "$CWD_SET" -eq 0 ]]; then
    caller_cwd=""
  fi
  local effective_cwd="${EXTRACTED_WORKDIR:-$caller_cwd}"

  local git_probe_dir="$caller_cwd"
  if [[ -z "$git_probe_dir" && -n "$effective_cwd" && -d "$effective_cwd" ]]; then
    git_probe_dir="$effective_cwd"
  fi
  local repo_root="" git_branch="" git_head=""
  if [[ -n "$git_probe_dir" && -d "$git_probe_dir" ]] && command -v git >/dev/null 2>&1; then
    repo_root="$(git -C "$git_probe_dir" rev-parse --show-toplevel 2>/dev/null || true)"
    if [[ -n "$repo_root" && -d "$repo_root" ]]; then
      repo_root="$(resolve_existing_dir "$repo_root" 2>/dev/null || printf '%s' "$repo_root")"
    fi
    git_branch="$(git -C "$git_probe_dir" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    git_head="$(git -C "$git_probe_dir" rev-parse --short HEAD 2>/dev/null || true)"
  fi

  local review_flag_str=""
  if [[ ${#REVIEW_SELECTOR[@]} -gt 0 ]]; then
    review_flag_str="${REVIEW_SELECTOR[*]}"
  fi

  local record_session="$EXTRACTED_SESSION"
  local resumed_session=""
  if [[ "$MODE" == "resume" ]]; then
    resumed_session="$SESSION_ID"
    [[ -n "$record_session" ]] || record_session="$SESSION_ID"
  fi

  local prompt_chars=0 output_chars=0 prompt_preview=""
  if [[ "${HAS_PROMPT:-0}" -eq 1 && -f "${PROMPT_FILE:-}" ]]; then
    prompt_chars="$(count_file_chars "$PROMPT_FILE")"
    prompt_preview="$(make_prompt_preview "$PROMPT_FILE")"
  fi
  if [[ -n "${RUN_OUT_FILE:-}" && -f "$RUN_OUT_FILE" ]]; then
    output_chars="$(count_file_chars "$RUN_OUT_FILE")"
  fi

  local record_out_file="$saved_out"
  local record_log_file="$saved_log"
  if [[ "$AUDIT_MODE" == "index" ]]; then
    [[ "$OUT_USER_SET" -eq 1 && "$OUT_WRITTEN" -eq 1 ]] && record_out_file="$OUT_FILE"
    [[ "$LOG_USER_SET" -eq 1 && "$LOG_READY" -eq 1 ]] && record_log_file="$LOG_FILE"
  fi

  local worktree_bool="false"
  [[ "$WORKTREE" -eq 1 ]] && worktree_bool="true"
  local tokens_json="null"
  if [[ -n "$TOKENS_USED_INT" && "$TOKENS_USED_INT" =~ ^[0-9]+$ ]]; then
    tokens_json="$TOKENS_USED_INT"
  fi

  if [[ "$audit_ok" -eq 1 ]]; then
    local json_line=""
    json_line="$(
      LC_ALL=C \
      A_RUN_ID="$RUN_ID" \
      A_STARTED_AT="$STARTED_AT" \
      A_FINISHED_AT="$FINISHED_AT" \
      A_DURATION_MS="$DURATION_MS" \
      A_CALLER="$caller" \
      A_AGY_CONV="${ANTIGRAVITY_CONVERSATION_ID:-}" \
      A_AGY_CONV_TITLE="$AGY_CONV_TITLE" \
      A_AGY_TRAJ="${ANTIGRAVITY_TRAJECTORY_ID:-}" \
      A_AGY_PROJ="${ANTIGRAVITY_PROJECT_ID:-}" \
      A_CC_SESSION="${CLAUDE_CODE_SESSION_ID:-}" \
      A_CC_TITLE="$CC_SESSION_TITLE" \
      A_CC_ENTRY="${CLAUDE_CODE_ENTRYPOINT:-}" \
      A_MODE="$MODE" \
      A_SCENE="$SCENE" \
      A_LABEL="$LABEL" \
      A_REQ_MODEL="$MODEL" \
      A_EFF_MODEL="$EFFECTIVE_MODEL" \
      A_REQ_EFFORT="$EFFORT" \
      A_EFF_EFFORT="$EFFECTIVE_EFFORT" \
      A_SANDBOX="$EFFECTIVE_SANDBOX" \
      A_WORKTREE="$worktree_bool" \
      A_REVIEW_FLAG="$review_flag_str" \
      A_REPO_ROOT="$repo_root" \
      A_CWD="$caller_cwd" \
      A_EFF_CWD="$effective_cwd" \
      A_GIT_BRANCH="$git_branch" \
      A_GIT_HEAD="$git_head" \
      A_SESSION_ID="$record_session" \
      A_RESUMED_SESSION_ID="$resumed_session" \
      A_STATUS="$norm_status" \
      A_EXIT_CODE="$exit_code" \
      A_TOKENS_JSON="$tokens_json" \
      A_PROMPT_CHARS="$prompt_chars" \
      A_OUTPUT_CHARS="$output_chars" \
      A_PROMPT_PREVIEW="$prompt_preview" \
      A_RUN_DIR="$run_dir" \
      A_PROMPT_FILE="$saved_prompt" \
      A_OUT_FILE="$record_out_file" \
      A_LOG_FILE="$record_log_file" \
      awk '
        function jstr(s,    i, n, c, out) {
          out = "\""
          n = length(s)
          for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (c == "\\") out = out "\\\\"
            else if (c == "\"") out = out "\\\""
            else if (c in ctrl) out = out ctrl[c]
            else out = out c
          }
          return out "\""
        }
        BEGIN {
          for (i = 0; i < 32; i++) ctrl[sprintf("%c", i)] = sprintf("\\u%04x", i)
          ctrl["\b"] = "\\b"; ctrl["\f"] = "\\f"; ctrl["\n"] = "\\n"; ctrl["\r"] = "\\r"; ctrl["\t"] = "\\t"
          printf "{\"schema_version\":1"
          printf ",\"run_id\":%s", jstr(ENVIRON["A_RUN_ID"])
          printf ",\"started_at\":%s", jstr(ENVIRON["A_STARTED_AT"])
          printf ",\"finished_at\":%s", jstr(ENVIRON["A_FINISHED_AT"])
          printf ",\"duration_ms\":%s", ENVIRON["A_DURATION_MS"]
          printf ",\"caller\":%s", jstr(ENVIRON["A_CALLER"])
          printf ",\"antigravity_conversation_id\":%s", jstr(ENVIRON["A_AGY_CONV"])
          printf ",\"antigravity_conversation_title\":%s", jstr(ENVIRON["A_AGY_CONV_TITLE"])
          printf ",\"antigravity_trajectory_id\":%s", jstr(ENVIRON["A_AGY_TRAJ"])
          printf ",\"antigravity_project_id\":%s", jstr(ENVIRON["A_AGY_PROJ"])
          printf ",\"claude_session_id\":%s", jstr(ENVIRON["A_CC_SESSION"])
          printf ",\"claude_session_title\":%s", jstr(ENVIRON["A_CC_TITLE"])
          printf ",\"claude_entrypoint\":%s", jstr(ENVIRON["A_CC_ENTRY"])
          printf ",\"mode\":%s", jstr(ENVIRON["A_MODE"])
          printf ",\"scene\":%s", jstr(ENVIRON["A_SCENE"])
          printf ",\"label\":%s", jstr(ENVIRON["A_LABEL"])
          printf ",\"requested_model\":%s", jstr(ENVIRON["A_REQ_MODEL"])
          printf ",\"effective_model\":%s", jstr(ENVIRON["A_EFF_MODEL"])
          printf ",\"requested_effort\":%s", jstr(ENVIRON["A_REQ_EFFORT"])
          printf ",\"effective_effort\":%s", jstr(ENVIRON["A_EFF_EFFORT"])
          printf ",\"sandbox\":%s", jstr(ENVIRON["A_SANDBOX"])
          printf ",\"worktree\":%s", ENVIRON["A_WORKTREE"]
          printf ",\"review_flag\":%s", jstr(ENVIRON["A_REVIEW_FLAG"])
          printf ",\"repo_root\":%s", jstr(ENVIRON["A_REPO_ROOT"])
          printf ",\"cwd\":%s", jstr(ENVIRON["A_CWD"])
          printf ",\"effective_cwd\":%s", jstr(ENVIRON["A_EFF_CWD"])
          printf ",\"git_branch\":%s", jstr(ENVIRON["A_GIT_BRANCH"])
          printf ",\"git_head\":%s", jstr(ENVIRON["A_GIT_HEAD"])
          printf ",\"session_id\":%s", jstr(ENVIRON["A_SESSION_ID"])
          printf ",\"resumed_session_id\":%s", jstr(ENVIRON["A_RESUMED_SESSION_ID"])
          printf ",\"status\":%s", jstr(ENVIRON["A_STATUS"])
          printf ",\"exit_code\":%s", ENVIRON["A_EXIT_CODE"]
          printf ",\"tokens_used\":%s", ENVIRON["A_TOKENS_JSON"]
          printf ",\"prompt_chars\":%s", ENVIRON["A_PROMPT_CHARS"]
          printf ",\"output_chars\":%s", ENVIRON["A_OUTPUT_CHARS"]
          printf ",\"prompt_preview\":%s", jstr(ENVIRON["A_PROMPT_PREVIEW"])
          printf ",\"run_dir\":%s", jstr(ENVIRON["A_RUN_DIR"])
          printf ",\"prompt_file\":%s", jstr(ENVIRON["A_PROMPT_FILE"])
          printf ",\"out_file\":%s", jstr(ENVIRON["A_OUT_FILE"])
          printf ",\"log_file\":%s", jstr(ENVIRON["A_LOG_FILE"])
          printf "}\n"
        }
      ' 2>/dev/null || true)"

    if [[ -z "$json_line" ]]; then
      audit_ok=0
    else
      local audit_file="${AUDIT_DIR%/}/audit.jsonl"
      local lock_dir="${AUDIT_DIR%/}/.audit.lock"
      local got_lock=0 tries=0
      while [[ "$tries" -lt 100 ]]; do
        if mkdir -- "$lock_dir" 2>/dev/null; then
          got_lock=1
          AUDIT_LOCK_HELD="$lock_dir"
          break
        fi
        sleep 0.02 2>/dev/null || true
        tries=$((tries + 1))
      done
      if [[ "$got_lock" -eq 1 ]]; then
        if printf '%s\n' "$json_line" >>"$audit_file" 2>/dev/null; then
          chmod 600 -- "$audit_file" 2>/dev/null || true
        else
          audit_ok=0
        fi
        rmdir -- "$lock_dir" 2>/dev/null || true
        AUDIT_LOCK_HELD=""
      else
        audit_ok=0
      fi
    fi
  fi

  if [[ "$audit_ok" -eq 1 && "$AUDIT_MODE" == "full" ]]; then
    if [[ "$OUT_USER_SET" -eq 0 ]]; then
      CLEANUP_FILES+=("$OUT_FILE")
      REPORT_OUT_FILE="$saved_out"
    fi
    if [[ "$LOG_USER_SET" -eq 0 ]]; then
      CLEANUP_FILES+=("$LOG_FILE")
      REPORT_LOG_FILE="$saved_log"
    fi
    if [[ "$AUDIT_RETENTION_DAYS" -gt 0 ]]; then
      prune_expired_runs "${AUDIT_DIR%/}/runs" "$AUDIT_RETENTION_DAYS" || true
    fi
  elif [[ "$audit_ok" -eq 0 ]]; then
    echo "warning: codex-worker failed to write audit record to $AUDIT_DIR; continuing" >&2
  fi

  umask "$old_umask"
  return 0
}

emit_report() {
  local status_label="$1"
  local exit_code="$2"
  local report_cwd="${CWD:-$(pwd -P)}"
  local git_dirty=""

  if [[ -n "$EXTRACTED_WORKDIR" ]]; then
    report_cwd="$EXTRACTED_WORKDIR"
  elif [[ "$MODE" == "resume" && "$CWD_SET" -eq 0 ]]; then
    report_cwd="(session default)"
  fi

  echo "status: $status_label (exit $exit_code)"
  echo "mode: $MODE"
  [[ -n "$SCENE" ]] && echo "scene: $SCENE"
  [[ -n "$LABEL" ]] && echo "label: $LABEL"
  [[ -n "$RUN_ID" ]] && echo "run_id: $RUN_ID"
  [[ -n "$EFFECTIVE_MODEL" ]] && echo "model: $EFFECTIVE_MODEL"
  [[ -n "$EFFECTIVE_EFFORT" ]] && echo "effort: $EFFECTIVE_EFFORT"
  echo "duration_ms: $DURATION_MS"
  echo "cwd: $report_cwd"
  [[ -n "$EXTRACTED_SESSION" ]] && echo "session_id: $EXTRACTED_SESSION"
  [[ -n "$TOKENS_USED" ]] && echo "tokens_used: $TOKENS_USED"
  [[ -n "$REPORT_LOG_FILE" ]] && echo "log_file: $REPORT_LOG_FILE"
  [[ -n "$REPORT_OUT_FILE" ]] && echo "out_file: $REPORT_OUT_FILE"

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

finalize_run() {
  local status_label="$1"
  local norm_status="$2"
  local exit_code="$3"
  [[ "$FINALIZED" -eq 1 ]] && return 0
  # Defer termination signals once finalization starts so audit + report always finish atomically.
  trap '' TERM INT
  FINALIZED=1
  FINISHED_AT="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  if [[ -z "$STARTED_AT" ]]; then
    STARTED_AT="$FINISHED_AT"
  fi
  if [[ -z "$RUN_ID" ]]; then
    RUN_ID="$(generate_run_id "$STARTED_AT")"
  fi
  local finished_ms
  finished_ms="$(now_ms)"
  if [[ -n "$STARTED_MS" && -n "$finished_ms" ]]; then
    DURATION_MS=$((finished_ms - STARTED_MS))
    [[ "$DURATION_MS" -lt 0 ]] && DURATION_MS=0
  fi
  extract_log_metadata
  record_audit "$norm_status" "$exit_code"
  # Remove active marker only after audit.jsonl has been appended to avoid a flicker gap in the UI.
  clear_active_run
  emit_report "$status_label" "$exit_code"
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
  finalize_run "interrupted (SIG$sig)" "interrupted" "$exit_code"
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
  --label <text>                Optional short task label for audit records and monitor panels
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
    --label)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "error: missing value for --label" >&2
        exit 2
      fi
      LABEL="$2"
      shift 2
      ;;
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

if [[ -n "$LABEL" ]]; then
  LABEL="$(sanitize_single_line "$LABEL" 120)"
fi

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
CFG_AUDIT_MODE=""
CFG_AUDIT_RAW_LOG=""
CFG_AUDIT_RETENTION_DAYS=""
CFG_AUDIT_DIR=""
if [[ -n "$CONFIG_FILE" && -f "$CONFIG_FILE" ]]; then
  CFG_DEFAULT_MODEL="$(read_config_value "$CONFIG_FILE" "default" "model")"
  CFG_DEFAULT_EFFORT="$(read_config_value "$CONFIG_FILE" "default" "effort")"
  CFG_AUDIT_MODE="$(read_config_value "$CONFIG_FILE" "audit" "mode")"
  CFG_AUDIT_RAW_LOG="$(read_config_value "$CONFIG_FILE" "audit" "raw_log")"
  CFG_AUDIT_RETENTION_DAYS="$(read_config_value "$CONFIG_FILE" "audit" "retention_days")"
  CFG_AUDIT_DIR="$(read_config_value "$CONFIG_FILE" "audit" "dir")"
  if [[ -n "$SCENE" ]]; then
    CFG_SCENE_MODEL="$(read_config_value "$CONFIG_FILE" "$SCENE" "model")"
    CFG_SCENE_EFFORT="$(read_config_value "$CONFIG_FILE" "$SCENE" "effort")"
  fi
fi

if [[ -n "${CODEX_WORKER_AUDIT:-}" ]]; then
  AUDIT_MODE="$CODEX_WORKER_AUDIT"
elif [[ -n "$CFG_AUDIT_MODE" ]]; then
  AUDIT_MODE="$CFG_AUDIT_MODE"
fi
case "$AUDIT_MODE" in
  off|index|full) ;;
  *)
    echo "error: unsupported audit mode '$AUDIT_MODE' (expected off|index|full)" >&2
    exit 2
    ;;
esac

if [[ -n "${CODEX_WORKER_AUDIT_RAW_LOG:-}" ]]; then
  AUDIT_RAW_LOG="$CODEX_WORKER_AUDIT_RAW_LOG"
elif [[ -n "$CFG_AUDIT_RAW_LOG" ]]; then
  AUDIT_RAW_LOG="$CFG_AUDIT_RAW_LOG"
fi
case "$AUDIT_RAW_LOG" in
  always|on-error|never) ;;
  *)
    echo "error: unsupported audit raw_log '$AUDIT_RAW_LOG' (expected always|on-error|never)" >&2
    exit 2
    ;;
esac

if [[ -n "${CODEX_WORKER_AUDIT_RETENTION_DAYS:-}" ]]; then
  AUDIT_RETENTION_DAYS="$CODEX_WORKER_AUDIT_RETENTION_DAYS"
elif [[ -n "$CFG_AUDIT_RETENTION_DAYS" ]]; then
  AUDIT_RETENTION_DAYS="$CFG_AUDIT_RETENTION_DAYS"
fi
AUDIT_RETENTION_DAYS="${AUDIT_RETENTION_DAYS#"${AUDIT_RETENTION_DAYS%%[!0]*}"}"
AUDIT_RETENTION_DAYS="${AUDIT_RETENTION_DAYS:-0}"
if [[ "$AUDIT_RETENTION_DAYS" == *[!0123456789]* || "${#AUDIT_RETENTION_DAYS}" -gt 6 ]]; then
  echo "error: audit retention_days must be a non-negative integer" >&2
  exit 2
fi

if [[ -n "${CODEX_WORKER_AUDIT_DIR:-}" ]]; then
  AUDIT_DIR="$CODEX_WORKER_AUDIT_DIR"
elif [[ -n "$CFG_AUDIT_DIR" ]]; then
  AUDIT_DIR="$CFG_AUDIT_DIR"
elif [[ -n "${HOME:-}" ]]; then
  AUDIT_DIR="${HOME%/}/.codex-worker"
fi
if [[ "$AUDIT_MODE" != "off" && -n "$AUDIT_DIR" ]]; then
  AUDIT_DIR="$(expand_tilde_path "$AUDIT_DIR")"
  if [[ -d "$AUDIT_DIR" ]]; then
    if ! AUDIT_DIR="$(resolve_existing_dir "$AUDIT_DIR")" || [[ -z "$AUDIT_DIR" ]]; then
      AUDIT_DIR=""
    fi
  else
    if ! AUDIT_DIR="$(resolve_abs_path "$AUDIT_DIR")" || [[ -z "$AUDIT_DIR" ]]; then
      AUDIT_DIR=""
    fi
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
STARTED_AT="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
STARTED_MS="$(now_ms)"
RUN_ID="$(generate_run_id "$STARTED_AT")"
prepare_active_files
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
write_active_record
if wait "$CHILD_PID"; then
  EXIT_CODE=0
else
  EXIT_CODE=$?
fi
CHILD_PID=""

if [[ "$OUT_USER_SET" -eq 1 && $EXIT_CODE -eq 0 && -s "$RUN_OUT_FILE" ]]; then
  cp -- "$RUN_OUT_FILE" "$OUT_FILE"
  OUT_WRITTEN=1
fi

if [[ $EXIT_CODE -eq 0 ]]; then
  finalize_run "ok" "ok" "$EXIT_CODE"
else
  finalize_run "failed" "failed" "$EXIT_CODE"
fi

if [[ $EXIT_CODE -ne 0 ]]; then
  exit "$EXIT_CODE"
fi
