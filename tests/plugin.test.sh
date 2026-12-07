#!/usr/bin/env bash
set -euo pipefail

# Offline checks for the Claude Code plugin and marketplace manifests.
# Compatible with macOS system /bin/bash 3.2 and Linux GNU Bash 5+.

ROOT_DIR="$(CDPATH= cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
PLUGIN_JSON="$ROOT_DIR/.claude-plugin/plugin.json"
MARKET_JSON="$ROOT_DIR/.claude-plugin/marketplace.json"
SKILL_FILE="$ROOT_DIR/skills/codex-worker/SKILL.md"

PASS=0
FAIL=0

assert_eq() {
  local actual="$1" expected="$2" label="$3"
  if [[ "$actual" == "$expected" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $label" >&2
    echo "  expected: $expected" >&2
    echo "  actual:   $actual" >&2
  fi
}

assert_missing() {
  local path="$1" label="$2"
  if [[ ! -e "$ROOT_DIR/$path" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $label ($path exists)" >&2
  fi
}

# Print one manifest field per line using whichever JSON runtime is available.
read_manifest_fields() {
  if command -v python3 >/dev/null 2>&1; then
    python3 -I - "$PLUGIN_JSON" "$MARKET_JSON" <<'EOF'
import json, sys
plugin = json.load(open(sys.argv[1], encoding="utf-8"))
market = json.load(open(sys.argv[2], encoding="utf-8"))
entries = [p for p in market.get("plugins", []) if p.get("name") == plugin.get("name")]
entry = entries[0] if entries else {}
print(plugin.get("name", ""))
print(plugin.get("version", ""))
print(plugin.get("repository", ""))
print(market.get("name", ""))
print(len(entries))
print(entry.get("source", ""))
EOF
  elif command -v node >/dev/null 2>&1; then
    node -e '
const fs = require("fs");
const plugin = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
const market = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
const entries = (market.plugins || []).filter((p) => p.name === plugin.name);
const entry = entries[0] || {};
console.log([plugin.name || "", plugin.version || "", plugin.repository || "", market.name || "", entries.length, entry.source || ""].join("\n"));
' "$PLUGIN_JSON" "$MARKET_JSON"
  else
    echo "error: python3 or node is required to parse plugin manifests" >&2
    exit 1
  fi
}

echo "Running offline tests for the Claude Code plugin manifests..."

# 1. Manifests parse and agree with each other.
FIELDS="$(read_manifest_fields)"
P_NAME="$(sed -n 1p <<<"$FIELDS")"
P_VERSION="$(sed -n 2p <<<"$FIELDS")"
P_REPO="$(sed -n 3p <<<"$FIELDS")"
M_NAME="$(sed -n 4p <<<"$FIELDS")"
M_ENTRIES="$(sed -n 5p <<<"$FIELDS")"
M_SOURCE="$(sed -n 6p <<<"$FIELDS")"

assert_eq "$P_NAME" "codex-worker" "plugin.json name is codex-worker"
if [[ "$P_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: plugin.json version '$P_VERSION' is not MAJOR.MINOR.PATCH" >&2; fi
assert_eq "$M_NAME" "castor6" "marketplace.json name is castor6"
assert_eq "$M_ENTRIES" "1" "marketplace lists the plugin exactly once"
assert_eq "$M_SOURCE" "./" "marketplace entry points at the repository root"

# 2. The plugin repository URL matches the installers' default GitHub repo.
DEFAULT_REPO="$(sed -n 's/^DEFAULT_REPO="\(.*\)"$/\1/p' "$ROOT_DIR/install.sh")"
DEFAULT_REPO_PS="$(sed -n "s/^\$DefaultRepo = '\(.*\)'.*$/\1/p" "$ROOT_DIR/install.ps1" | tr -d '\r')"
assert_eq "$P_REPO" "https://github.com/$DEFAULT_REPO" "plugin.json repository matches install.sh DEFAULT_REPO"
assert_eq "$DEFAULT_REPO_PS" "$DEFAULT_REPO" "install.ps1 and install.sh share the default repo"

# 3. The skill sits where Claude Code auto-discovers plugin skills.
SKILL_NAME="$(awk 'NR == 1 && $0 != "---" { exit } NR > 1 && $0 == "---" { exit } /^name:[[:space:]]*/ { sub(/^name:[[:space:]]*/, ""); print; exit }' "$SKILL_FILE" | tr -d '\r')"
assert_eq "$SKILL_NAME" "codex-worker" "skills/codex-worker/SKILL.md frontmatter name"

# 4. On-demand only: the plugin ships no hooks, MCP servers, commands, or agents.
assert_missing "hooks" "plugin ships no hooks"
assert_missing ".mcp.json" "plugin ships no MCP servers"
assert_missing "commands" "plugin ships no slash commands"
assert_missing "agents" "plugin ships no subagents"

# 5. Wrapper scripts stay executable in git so plugin installs can run them directly.
if command -v git >/dev/null 2>&1 && git -C "$ROOT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  for script in skills/codex-worker/scripts/run_codex.sh skills/codex-worker/scripts/audit_codex.sh; do
    MODE="$(git -C "$ROOT_DIR" ls-files -s -- "$script" | awk '{ print $1 }')"
    assert_eq "$MODE" "100755" "$script is tracked as executable"
  done
fi

echo "Passed: $PASS, Failed: $FAIL"
[[ "$FAIL" -eq 0 ]]
