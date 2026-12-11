#!/usr/bin/env bash
set -euo pipefail

# Installer and updater for `codex-worker`:
# - Default: Antigravity plugin (~/.gemini/config/plugins/codex-worker), bundling the skill and local MCP audit UI.
# - Skill-only (--skill-only or custom --target): standalone Agent Skill for Claude Code, Cursor, OpenCode, or
#   zero-Node setups without touching ~/.agents.
# Supports remote one-liner install (`curl ... | bash`) as well as local repo install/link.
# Compatible with macOS system /bin/bash 3.2 and Linux GNU Bash 5+.

DEFAULT_REPO="Castor6/codex-worker"
DEFAULT_REF="main"
DEFAULT_PLUGIN_TARGET="${HOME}/.gemini/config/plugins/codex-worker"
DEFAULT_SKILL_TARGET="${HOME}/.gemini/config/skills/codex-worker"
MARKER_FILE=".codex-worker-install.json"
# Keep this value unchanged across the repo rename: existing installs are recognized by it.
MARKER_MANAGED_BY="antigravity-codex-workflow-installer"

REPO="${ACW_REPO:-$DEFAULT_REPO}"
REPO_SET=0
REF="${ACW_REF:-$DEFAULT_REF}"
REF_SET=0
TARGET="${ACW_TARGET:-}"
TARGET_SET=0
if [[ -n "$TARGET" ]]; then TARGET_SET=1; fi
SOURCE_DIR="${ACW_SOURCE:-}"
ARCHIVE_FILE="${ACW_ARCHIVE:-}"
PLUGIN_MODE=0
SKILL_ONLY=0
LINK_MODE=0
SKIP_TESTS=0
FORCE=0
UNINSTALL=0

if [[ "${ACW_PLUGIN:-0}" == "1" ]]; then PLUGIN_MODE=1; fi
if [[ "${ACW_SKILL_ONLY:-0}" == "1" ]]; then SKILL_ONLY=1; fi
if [[ "${ACW_LINK:-0}" == "1" ]]; then LINK_MODE=1; fi
if [[ "${ACW_SKIP_TESTS:-0}" == "1" ]]; then SKIP_TESTS=1; fi
if [[ "${ACW_FORCE:-0}" == "1" ]]; then FORCE=1; fi
if [[ "${ACW_UNINSTALL:-0}" == "1" ]]; then UNINSTALL=1; fi

TMP_WORK_DIR=""
STAGING_DIR=""
BACKUP_DIR=""

usage() {
  cat <<'EOF'
Usage: install.sh [OPTIONS]

Install, update, or uninstall `codex-worker`.
By default, installs the full Antigravity plugin (skill + local MCP audit UI) into
~/.gemini/config/plugins/codex-worker without touching ~/.agents.
Pass --skill-only (or a custom --target <dir>) to install only the standalone skill
with zero Node.js dependency.

Options:
  --plugin           Install as an Antigravity plugin (default when --target is omitted)
  --skill-only       Install only the standalone skill (default target: ~/.gemini/config/skills/codex-worker)
  --target <dir>     Install directory (implies --skill-only unless --plugin is also passed)
  --ref <git-ref>    Git branch, tag, or commit SHA to download (default: main)
  --repo <owner/repo>
                     GitHub repository (default: Castor6/codex-worker)
  --source <dir>     Install from an existing local repository checkout
  --archive <file>   Install from a local .tar.gz archive instead of downloading
  --link             Symlink target to local checkout (local source only)
  --skip-tests       Skip running the offline self-test before installing
  --force            Overwrite or uninstall an existing non-managed target
  --uninstall        Remove the installed plugin/skill (keeps ~/.codex-worker/config.toml)
  -h, --help         Show this help

Examples:
  # Install or update the Antigravity plugin directly from GitHub (no git clone required)
  curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash

  # Install only the standalone skill (e.g. without Node.js, or into another client)
  curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash -s -- --skill-only
  curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash -s -- --target ~/.claude/skills/codex-worker

  # Pin a specific tag or branch
  curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash -s -- --ref v1.0.0

  # Symlink from a local clone for development
  ./install.sh --link

  # Uninstall
  curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash -s -- --uninstall
EOF
}

cleanup() {
  if [[ -n "$STAGING_DIR" && -e "$STAGING_DIR" ]]; then
    rm -rf -- "$STAGING_DIR" 2>/dev/null || true
  fi
  if [[ -n "$BACKUP_DIR" && -e "$BACKUP_DIR" ]]; then
    rm -rf -- "$BACKUP_DIR" 2>/dev/null || true
  fi
  if [[ -n "$TMP_WORK_DIR" && -d "$TMP_WORK_DIR" ]]; then
    rm -rf -- "$TMP_WORK_DIR" 2>/dev/null || true
  fi
}
trap cleanup EXIT

fail() {
  echo "error: $1" >&2
  exit "${2:-1}"
}

require_value() {
  local flag="$1"
  local remaining="$2"
  if [[ "$remaining" -lt 2 ]]; then
    fail "missing value for $flag" 2
  fi
}

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf '%s' "$s"
}

expand_tilde() {
  local p="$1"
  case "$p" in
    "~")
      printf '%s\n' "$HOME"
      ;;
    "~/"*)
      printf '%s/%s\n' "$HOME" "${p#~/}"
      ;;
    *)
      printf '%s\n' "$p"
      ;;
  esac
}

normalize_path() {
  local p="$1"
  while [[ "$p" != "/" && "$p" == */ ]]; do
    p="${p%/}"
  done
  printf '%s\n' "$p"
}

resolve_dir_physical() {
  local d="$1"
  if [[ -d "$d" ]]; then
    (CDPATH= cd -P -- "$d" && pwd -P)
  else
    printf '%s\n' ""
  fi
}

is_managed_dir() {
  local dir="$1"
  local marker="$dir/$MARKER_FILE"
  if [[ -f "$marker" ]] && grep -Fq "\"managed_by\": \"$MARKER_MANAGED_BY\"" "$marker"; then
    return 0
  fi
  return 1
}

is_codex_worker_symlink() {
  local link_path="$1"
  if [[ ! -L "$link_path" ]]; then
    return 1
  fi
  if [[ -f "$link_path/SKILL.md" ]] && grep -Eq '^[[:space:]]*name:[[:space:]]*codex-worker[[:space:]]*$' "$link_path/SKILL.md"; then
    return 0
  fi
  if [[ -f "$link_path/.antigravity-plugin/plugin.json" && -f "$link_path/skills/codex-worker/SKILL.md" ]] && \
     grep -Eq '^[[:space:]]*name:[[:space:]]*codex-worker[[:space:]]*$' "$link_path/skills/codex-worker/SKILL.md"; then
    return 0
  fi
  return 1
}

validate_target_path() {
  local raw="$1"
  local norm home_norm
  [[ -n "$raw" ]] || fail "--target must not be empty" 2
  norm="$(normalize_path "$raw")"
  home_norm="$(normalize_path "$HOME")"
  case "$norm" in
    "/"|"."|".."|"$home_norm"|"$home_norm/.gemini"|"$home_norm/.gemini/config"|"$home_norm/.gemini/config/skills"|"$home_norm/.gemini/config/plugins"|"$home_norm/.claude"|"$home_norm/.claude/skills")
      fail "refusing unsafe --target path: $norm" 2
      ;;
  esac
}

validate_repo() {
  local r="$1"
  if [[ ! "$r" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
    fail "invalid --repo value '$r' (expected owner/repo)" 2
  fi
}

validate_ref() {
  local r="$1"
  if [[ -z "$r" || "$r" == -* || "$r" == /* || "$r" == *..* || ! "$r" =~ ^[A-Za-z0-9._/-]+$ ]]; then
    fail "invalid --ref value '$r'" 2
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --plugin)
      PLUGIN_MODE=1
      shift
      ;;
    --skill-only)
      SKILL_ONLY=1
      shift
      ;;
    --target)
      require_value "$1" "$#"
      TARGET="$2"
      TARGET_SET=1
      shift 2
      ;;
    --ref)
      require_value "$1" "$#"
      REF="$2"
      REF_SET=1
      shift 2
      ;;
    --repo)
      require_value "$1" "$#"
      REPO="$2"
      REPO_SET=1
      shift 2
      ;;
    --source)
      require_value "$1" "$#"
      SOURCE_DIR="$2"
      shift 2
      ;;
    --archive)
      require_value "$1" "$#"
      ARCHIVE_FILE="$2"
      shift 2
      ;;
    --link)
      LINK_MODE=1
      shift
      ;;
    --skip-tests)
      SKIP_TESTS=1
      shift
      ;;
    --force)
      FORCE=1
      shift
      ;;
    --uninstall)
      UNINSTALL=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      fail "unknown argument: $1 (use --help for usage)" 2
      ;;
  esac
done

if [[ "$PLUGIN_MODE" -eq 1 && "$SKILL_ONLY" -eq 1 ]]; then
  fail "--plugin and --skill-only are mutually exclusive" 2
fi

INSTALL_MODE="plugin"
if [[ "$SKILL_ONLY" -eq 1 ]]; then
  INSTALL_MODE="skill"
elif [[ "$TARGET_SET" -eq 1 && "$PLUGIN_MODE" -eq 0 ]]; then
  INSTALL_MODE="skill"
fi

if [[ -z "$TARGET" ]]; then
  if [[ "$TARGET_SET" -eq 1 ]]; then
    fail "--target must not be empty" 2
  fi
  if [[ "$INSTALL_MODE" == "plugin" ]]; then
    TARGET="$DEFAULT_PLUGIN_TARGET"
  else
    TARGET="$DEFAULT_SKILL_TARGET"
  fi
fi

TARGET="$(normalize_path "$(expand_tilde "$TARGET")")"
validate_target_path "$TARGET"

if [[ "$UNINSTALL" -eq 1 ]]; then
  if [[ ! -e "$TARGET" && ! -L "$TARGET" ]]; then
    echo "Nothing to uninstall: $TARGET does not exist."
    exit 0
  fi

  if [[ -L "$TARGET" ]]; then
    if is_codex_worker_symlink "$TARGET" || [[ "$FORCE" -eq 1 ]]; then
      rm -f -- "$TARGET"
      echo "Uninstalled symlink: $TARGET"
      echo "User config preserved (if any): ~/.codex-worker/config.toml"
      exit 0
    fi
    fail "target $TARGET is an unmanaged symlink; inspect it or re-run with --force" 1
  fi

  if [[ -d "$TARGET" ]]; then
    if is_managed_dir "$TARGET" || [[ "$FORCE" -eq 1 ]]; then
      rm -rf -- "$TARGET"
      echo "Uninstalled: $TARGET"
      echo "User config preserved (if any): ~/.codex-worker/config.toml"
      exit 0
    fi
    fail "target $TARGET is an existing non-managed directory; back it up or re-run with --force" 1
  fi

  if [[ "$FORCE" -eq 1 ]]; then
    rm -f -- "$TARGET"
    echo "Removed file: $TARGET"
    exit 0
  fi
  fail "target $TARGET exists and is not managed by this installer; re-run with --force to remove" 1
fi

if [[ -n "$SOURCE_DIR" && -n "$ARCHIVE_FILE" ]]; then
  fail "--source and --archive are mutually exclusive" 2
fi

# Auto-detect local repo checkout when running this script directly from disk,
# unless the caller explicitly requested a remote --ref/--repo or --archive.
INSTALL_SOURCE_KIND="remote"
LOCAL_REPO_ROOT=""

if [[ -n "$SOURCE_DIR" ]]; then
  SOURCE_DIR="$(expand_tilde "$SOURCE_DIR")"
  [[ -d "$SOURCE_DIR" ]] || fail "--source directory does not exist: $SOURCE_DIR" 2
  LOCAL_REPO_ROOT="$(resolve_dir_physical "$SOURCE_DIR")"
  INSTALL_SOURCE_KIND="local"
elif [[ -n "$ARCHIVE_FILE" ]]; then
  ARCHIVE_FILE="$(expand_tilde "$ARCHIVE_FILE")"
  [[ -f "$ARCHIVE_FILE" ]] || fail "--archive file does not exist: $ARCHIVE_FILE" 2
  INSTALL_SOURCE_KIND="archive"
elif [[ "$REF_SET" -eq 0 && "$REPO_SET" -eq 0 && -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
  SCRIPT_DIR="$(resolve_dir_physical "$(dirname -- "${BASH_SOURCE[0]}")")"
  if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/skills/codex-worker/SKILL.md" ]]; then
    LOCAL_REPO_ROOT="$SCRIPT_DIR"
    INSTALL_SOURCE_KIND="local"
  fi
fi

if [[ "$LINK_MODE" -eq 1 && "$INSTALL_SOURCE_KIND" != "local" ]]; then
  fail "--link requires a local repository checkout (run ./install.sh --link from a clone or pass --source <dir>)" 2
fi

if [[ "$INSTALL_SOURCE_KIND" == "remote" ]]; then
  validate_repo "$REPO"
  validate_ref "$REF"
fi

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
[[ -z "$TMP_BASE" ]] && TMP_BASE="/"

find_repo_root_in_dir() {
  local base="$1"
  local candidate
  if [[ -f "$base/skills/codex-worker/SKILL.md" ]]; then
    printf '%s\n' "$base"
    return 0
  fi
  for candidate in "$base"/*; do
    if [[ -d "$candidate" && -f "$candidate/skills/codex-worker/SKILL.md" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

REPO_ROOT=""
if [[ "$INSTALL_SOURCE_KIND" == "local" ]]; then
  REPO_ROOT="$LOCAL_REPO_ROOT"
  [[ -f "$REPO_ROOT/skills/codex-worker/SKILL.md" ]] || fail "local source missing skills/codex-worker/SKILL.md: $REPO_ROOT" 2
else
  command -v tar >/dev/null 2>&1 || fail "tar is required to extract the skill archive" 1
  TMP_WORK_DIR="$(mktemp -d "${TMP_BASE}/acw-install.XXXXXX")"
  EXTRACT_DIR="$TMP_WORK_DIR/extract"
  mkdir -p -- "$EXTRACT_DIR"

  TARBALL_PATH="$ARCHIVE_FILE"
  if [[ "$INSTALL_SOURCE_KIND" == "remote" ]]; then
    ARCHIVE_URL="https://github.com/${REPO}/archive/${REF}.tar.gz"
    TARBALL_PATH="$TMP_WORK_DIR/repo.tar.gz"
    echo "Downloading ${REPO}@${REF}..."
    if command -v curl >/dev/null 2>&1; then
      curl -fsSL "$ARCHIVE_URL" -o "$TARBALL_PATH" || fail "failed to download $ARCHIVE_URL" 1
    elif command -v wget >/dev/null 2>&1; then
      wget -qO "$TARBALL_PATH" "$ARCHIVE_URL" || fail "failed to download $ARCHIVE_URL" 1
    else
      fail "neither curl nor wget is installed" 1
    fi
  fi

  tar -xzf "$TARBALL_PATH" -C "$EXTRACT_DIR" || fail "failed to extract archive: $TARBALL_PATH" 1
  REPO_ROOT="$(find_repo_root_in_dir "$EXTRACT_DIR")" || fail "archive does not contain skills/codex-worker/SKILL.md" 1
fi

SRC_SKILL_DIR="$REPO_ROOT/skills/codex-worker"
for script_sh in "$SRC_SKILL_DIR/scripts/run_codex.sh" "$SRC_SKILL_DIR/scripts/audit_codex.sh"; do
  if [[ -f "$script_sh" ]]; then
    chmod +x "$script_sh" 2>/dev/null || true
  fi
done

if [[ "$INSTALL_MODE" == "plugin" ]]; then
  for req_file in \
    ".antigravity-plugin/plugin.json" \
    "mcp_config.json" \
    "scripts/mcp-server.mjs" \
    "scripts/audit-app.html"; do
    [[ -f "$REPO_ROOT/$req_file" ]] || fail "source is missing required Antigravity plugin file: $req_file" 1
  done
fi

# Prevent installing directly over the source directory itself.
SRC_ROOT_REAL="$(resolve_dir_physical "$REPO_ROOT")"
SRC_SKILL_REAL="$(resolve_dir_physical "$SRC_SKILL_DIR")"
SRC_LINK_REAL="$SRC_SKILL_REAL"
if [[ "$INSTALL_MODE" == "plugin" ]]; then
  SRC_LINK_REAL="$SRC_ROOT_REAL"
fi
if [[ -d "$TARGET" && ! -L "$TARGET" ]]; then
  TARGET_REAL="$(resolve_dir_physical "$TARGET")"
  if [[ -n "$TARGET_REAL" && ( "$TARGET_REAL" == "$SRC_SKILL_REAL" || "$TARGET_REAL" == "$SRC_ROOT_REAL" ) ]]; then
    fail "--target resolves to the source directory itself: $TARGET_REAL" 2
  fi
fi

# Run zero-token offline self-test before touching the target directory.
TEST_SCRIPT="$REPO_ROOT/tests/run_codex.test.sh"
AUDIT_TEST_SCRIPT="$REPO_ROOT/tests/audit_codex.test.sh"
if [[ "$SKIP_TESTS" -eq 0 && -f "$TEST_SCRIPT" ]]; then
  echo "Running offline self-test..."
  if ! "${BASH:-bash}" "$TEST_SCRIPT"; then
    fail "offline self-test failed; aborting install without modifying $TARGET" 1
  fi
  if [[ -f "$AUDIT_TEST_SCRIPT" ]]; then
    if ! "${BASH:-bash}" "$AUDIT_TEST_SCRIPT"; then
      fail "offline self-test failed; aborting install without modifying $TARGET" 1
    fi
  fi
elif [[ "$SKIP_TESTS" -eq 1 ]]; then
  echo "Skipping offline self-test (--skip-tests)."
fi

# Inspect existing target before making any changes.
ACTION="Installed"
EXISTING_KIND="none"
if [[ -L "$TARGET" ]]; then
  EXISTING_KIND="symlink"
  if [[ "$LINK_MODE" -eq 1 ]]; then
    EXISTING_REAL="$(resolve_dir_physical "$TARGET")"
    if [[ -n "$EXISTING_REAL" && "$EXISTING_REAL" == "$SRC_LINK_REAL" ]]; then
      echo "Already linked: $TARGET -> $SRC_LINK_REAL"
      exit 0
    fi
  fi
  if is_codex_worker_symlink "$TARGET"; then
    ACTION="Updated"
  elif [[ "$FORCE" -eq 1 ]]; then
    ACTION="Replaced"
  else
    fail "existing symlink at $TARGET does not point to a codex-worker skill; inspect it or re-run with --force" 1
  fi
elif [[ -d "$TARGET" ]]; then
  EXISTING_KIND="dir"
  if is_managed_dir "$TARGET"; then
    ACTION="Updated"
  elif [[ "$FORCE" -eq 1 ]]; then
    ACTION="Replaced"
  else
    fail "existing non-managed directory found at $TARGET; back it up or re-run with --force" 1
  fi
elif [[ -e "$TARGET" ]]; then
  EXISTING_KIND="file"
  if [[ "$FORCE" -eq 1 ]]; then
    ACTION="Replaced"
  else
    fail "existing file found at $TARGET; remove it or re-run with --force" 1
  fi
fi

TARGET_PARENT="$(dirname -- "$TARGET")"
mkdir -p -- "$TARGET_PARENT"

if [[ "$LINK_MODE" -eq 1 ]]; then
  if [[ "$EXISTING_KIND" == "symlink" || "$EXISTING_KIND" == "file" ]]; then
    rm -f -- "$TARGET"
  elif [[ "$EXISTING_KIND" == "dir" ]]; then
    rm -rf -- "$TARGET"
  fi
  ln -s "$SRC_LINK_REAL" "$TARGET"
  echo "${ACTION} (symlink): $TARGET -> $SRC_LINK_REAL"
else
  # Stage in the same parent directory so mv is atomic on the target filesystem.
  STAGING_DIR="$(mktemp -d "${TARGET_PARENT}/.codex-worker.staging.XXXXXX")"
  if [[ "$INSTALL_MODE" == "plugin" ]]; then
    mkdir -p -- "$STAGING_DIR/.antigravity-plugin" "$STAGING_DIR/scripts" "$STAGING_DIR/skills/codex-worker"
    cp -- "$REPO_ROOT/.antigravity-plugin/plugin.json" "$STAGING_DIR/.antigravity-plugin/plugin.json"
    cp -- "$REPO_ROOT/mcp_config.json" "$STAGING_DIR/mcp_config.json"
    cp -- "$REPO_ROOT/scripts/mcp-server.mjs" "$STAGING_DIR/scripts/mcp-server.mjs"
    cp -- "$REPO_ROOT/scripts/audit-app.html" "$STAGING_DIR/scripts/audit-app.html"
    if [[ -f "$REPO_ROOT/README.md" ]]; then
      cp -- "$REPO_ROOT/README.md" "$STAGING_DIR/README.md"
    fi
    if [[ -f "$REPO_ROOT/assets/logo.svg" ]]; then
      mkdir -p -- "$STAGING_DIR/assets"
      cp -- "$REPO_ROOT/assets/logo.svg" "$STAGING_DIR/assets/logo.svg"
    fi
    cp -R -- "$SRC_SKILL_DIR"/. "$STAGING_DIR/skills/codex-worker"/
    STAGED_SCRIPTS_DIR="$STAGING_DIR/skills/codex-worker/scripts"
  else
    cp -R -- "$SRC_SKILL_DIR"/. "$STAGING_DIR"/
    STAGED_SCRIPTS_DIR="$STAGING_DIR/scripts"
  fi
  for script_sh in "$STAGED_SCRIPTS_DIR/run_codex.sh" "$STAGED_SCRIPTS_DIR/audit_codex.sh"; do
    if [[ -f "$script_sh" ]]; then
      chmod +x "$script_sh"
    fi
  done

  INSTALLED_AT="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  META_REF="$REF"
  if [[ "$INSTALL_SOURCE_KIND" != "remote" ]]; then
    META_REF="$INSTALL_SOURCE_KIND"
  fi
  cat >"$STAGING_DIR/$MARKER_FILE" <<EOF
{
  "managed_by": "$(json_escape "$MARKER_MANAGED_BY")",
  "mode": "$(json_escape "$INSTALL_MODE")",
  "skill": "codex-worker",
  "repo": "$(json_escape "$REPO")",
  "ref": "$(json_escape "$META_REF")",
  "source": "$(json_escape "$INSTALL_SOURCE_KIND")",
  "installed_at": "$(json_escape "$INSTALLED_AT")"
}
EOF

  if [[ "$EXISTING_KIND" == "symlink" || "$EXISTING_KIND" == "file" ]]; then
    rm -f -- "$TARGET"
    mv -- "$STAGING_DIR" "$TARGET"
    STAGING_DIR=""
  elif [[ "$EXISTING_KIND" == "dir" ]]; then
    BACKUP_DIR="$(mktemp -d "${TARGET_PARENT}/.codex-worker.backup.XXXXXX")"
    mv -- "$TARGET" "$BACKUP_DIR/prev"
    if mv -- "$STAGING_DIR" "$TARGET"; then
      STAGING_DIR=""
      rm -rf -- "$BACKUP_DIR"
      BACKUP_DIR=""
    else
      # Roll back previous installation if swap fails.
      mv -- "$BACKUP_DIR/prev" "$TARGET" || true
      fail "failed to move staged install into $TARGET" 1
    fi
  else
    mv -- "$STAGING_DIR" "$TARGET"
    STAGING_DIR=""
  fi

  echo "${ACTION}: $TARGET"
fi

if [[ "$INSTALL_SOURCE_KIND" == "remote" ]]; then
  echo "Source: https://github.com/${REPO} (ref: ${REF})"
elif [[ "$INSTALL_SOURCE_KIND" == "archive" ]]; then
  echo "Source: $ARCHIVE_FILE"
else
  echo "Source: $SRC_LINK_REAL"
fi

if [[ "$INSTALL_MODE" == "plugin" ]]; then
  if ! command -v node >/dev/null 2>&1; then
    echo "Note: 'node' was not found on PATH. Install Node.js for the Antigravity MCP audit viewer, or re-run with --skill-only."
  fi
  if [[ "$ACTION" != "Installed" ]]; then
    REFRESHED_MCP=0
    if [[ -n "${ANTIGRAVITY_CSRF_TOKEN:-}" ]] && command -v curl >/dev/null 2>&1; then
      LS_ADDR="${ANTIGRAVITY_LS_ADDRESS:-localhost:5387}"
      if [[ "$LS_ADDR" =~ ^(localhost|127\.0\.0\.1):[0-9]{1,5}$ ]]; then
        if curl -sf --noproxy '*' --max-time 2 \
          -H "Content-Type: application/json" \
          -H "x-codeium-csrf-token: ${ANTIGRAVITY_CSRF_TOKEN}" \
          -d '{"serverName":"codex-worker_audit"}' \
          "http://${LS_ADDR}/exa.language_server_pb.LanguageServerService/RefreshMcpServers" >/dev/null 2>&1; then
          REFRESHED_MCP=1
          echo "Refreshed running Antigravity MCP server: codex-worker_audit"
        fi
      fi
    fi
    if [[ "$REFRESHED_MCP" -eq 0 ]]; then
      echo "Note: if Antigravity is already running, refresh 'codex-worker_audit' in MCP Servers settings to pick up server updates."
    fi
  fi
fi

if ! command -v codex >/dev/null 2>&1; then
  echo "Note: 'codex' CLI was not found on PATH. Install and sign in to OpenAI Codex CLI before using codex-worker."
fi
if [[ ! -f "${HOME}/.codex-worker/config.toml" ]]; then
  if [[ "$INSTALL_MODE" == "plugin" ]]; then
    EXAMPLE_CFG="${TARGET}/skills/codex-worker/config.example.toml"
  else
    EXAMPLE_CFG="${TARGET}/config.example.toml"
  fi
  echo "Optional config: copy ${EXAMPLE_CFG} to ~/.codex-worker/config.toml to customize per-scene models/effort."
fi
