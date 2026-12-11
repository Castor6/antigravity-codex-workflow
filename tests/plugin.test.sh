#!/usr/bin/env bash
set -euo pipefail

# Offline checks for the Claude Code and Antigravity plugin manifests.
# Compatible with macOS system /bin/bash 3.2 and Linux GNU Bash 5+.

ROOT_DIR="$(CDPATH= cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
PLUGIN_JSON="$ROOT_DIR/.claude-plugin/plugin.json"
MARKET_JSON="$ROOT_DIR/.claude-plugin/marketplace.json"
AG_PLUGIN_JSON="$ROOT_DIR/.antigravity-plugin/plugin.json"
AG_MCP_JSON="$ROOT_DIR/mcp_config.json"
SKILL_FILE="$ROOT_DIR/skills/codex-worker/SKILL.md"
RP_MANIFEST="$ROOT_DIR/.release-please-manifest.json"
RP_CONFIG="$ROOT_DIR/release-please-config.json"
RULESET_JSON="$ROOT_DIR/.github/rulesets/main.json"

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

assert_exists() {
  local path="$1" label="$2"
  if [[ -e "$ROOT_DIR/$path" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $label ($path missing)" >&2
  fi
}

# Print one manifest field per line using whichever JSON runtime is available.
read_manifest_fields() {
  if command -v python3 >/dev/null 2>&1; then
    python3 -I - "$PLUGIN_JSON" "$MARKET_JSON" "$RP_MANIFEST" "$RP_CONFIG" "$RULESET_JSON" "$AG_PLUGIN_JSON" "$AG_MCP_JSON" <<'EOF'
import json, sys
plugin = json.load(open(sys.argv[1], encoding="utf-8"))
market = json.load(open(sys.argv[2], encoding="utf-8"))
manifest = json.load(open(sys.argv[3], encoding="utf-8"))
rp_cfg = json.load(open(sys.argv[4], encoding="utf-8"))
ruleset = json.load(open(sys.argv[5], encoding="utf-8"))
ag_plugin = json.load(open(sys.argv[6], encoding="utf-8"))
ag_mcp = json.load(open(sys.argv[7], encoding="utf-8"))
entries = [p for p in market.get("plugins", []) if p.get("name") == plugin.get("name")]
entry = entries[0] if entries else {}
pkg = rp_cfg.get("packages", {}).get(".", {})
extra = pkg.get("extra-files", [])
has_plugin_extra = any(
    isinstance(item, dict)
    and item.get("type") == "json"
    and item.get("path") == ".claude-plugin/plugin.json"
    and item.get("jsonpath") == "$.version"
    for item in extra
)
has_ag_plugin_extra = any(
    isinstance(item, dict)
    and item.get("type") == "json"
    and item.get("path") == ".antigravity-plugin/plugin.json"
    and item.get("jsonpath") == "$.version"
    for item in extra
)
has_skill_extra = any(
    (isinstance(item, dict) and item.get("path") == "skills/codex-worker/SKILL.md")
    or item == "skills/codex-worker/SKILL.md"
    for item in extra
)
checks = []
for rule in ruleset.get("rules", []):
    if rule.get("type") == "required_status_checks":
        checks = [c.get("context") for c in rule.get("parameters", {}).get("required_status_checks", [])]
audit_srv = ag_mcp.get("mcpServers", {}).get("audit", {})
audit_args = audit_srv.get("args", [])
print(plugin.get("name", ""))
print(plugin.get("version", ""))
print(plugin.get("repository", ""))
print(market.get("name", ""))
print(len(entries))
print(entry.get("source", ""))
print(manifest.get(".", ""))
print(pkg.get("release-type", ""))
print("true" if rp_cfg.get("include-component-in-tag") is False else "false")
print("true" if has_plugin_extra else "false")
print("true" if has_skill_extra else "false")
print("true" if "validate" in checks else "false")
print("true" if "pr-title" in checks else "false")
print(ag_plugin.get("name", ""))
print(ag_plugin.get("version", ""))
print(ag_plugin.get("repository", ""))
print(ag_plugin.get("logo", ""))
print(len(ag_plugin.get("suggestedPrompts", [])))
print("true" if has_ag_plugin_extra else "false")
print(audit_srv.get("command", ""))
print(audit_args[0] if audit_args else "")
EOF
  elif command -v node >/dev/null 2>&1; then
    node -e '
const fs = require("fs");
const plugin = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
const market = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
const manifest = JSON.parse(fs.readFileSync(process.argv[3], "utf8"));
const rpCfg = JSON.parse(fs.readFileSync(process.argv[4], "utf8"));
const ruleset = JSON.parse(fs.readFileSync(process.argv[5], "utf8"));
const agPlugin = JSON.parse(fs.readFileSync(process.argv[6], "utf8"));
const agMcp = JSON.parse(fs.readFileSync(process.argv[7], "utf8"));
const entries = (market.plugins || []).filter((p) => p.name === plugin.name);
const entry = entries[0] || {};
const pkg = (rpCfg.packages && rpCfg.packages["."]) || {};
const extra = pkg["extra-files"] || [];
const hasPluginExtra = extra.some(
  (item) => item && typeof item === "object" && item.type === "json" && item.path === ".claude-plugin/plugin.json" && item.jsonpath === "$.version"
);
const hasAgPluginExtra = extra.some(
  (item) => item && typeof item === "object" && item.type === "json" && item.path === ".antigravity-plugin/plugin.json" && item.jsonpath === "$.version"
);
const hasSkillExtra = extra.some(
  (item) => item === "skills/codex-worker/SKILL.md" || (item && typeof item === "object" && item.path === "skills/codex-worker/SKILL.md")
);
const statusRule = (ruleset.rules || []).find((r) => r.type === "required_status_checks");
const checks = ((statusRule && statusRule.parameters && statusRule.parameters.required_status_checks) || []).map((c) => c.context);
const auditSrv = (agMcp.mcpServers && agMcp.mcpServers.audit) || {};
const auditArgs = Array.isArray(auditSrv.args) ? auditSrv.args : [];
console.log([
  plugin.name || "",
  plugin.version || "",
  plugin.repository || "",
  market.name || "",
  entries.length,
  entry.source || "",
  manifest["."] || "",
  pkg["release-type"] || "",
  rpCfg["include-component-in-tag"] === false ? "true" : "false",
  hasPluginExtra ? "true" : "false",
  hasSkillExtra ? "true" : "false",
  checks.includes("validate") ? "true" : "false",
  checks.includes("pr-title") ? "true" : "false",
  agPlugin.name || "",
  agPlugin.version || "",
  agPlugin.repository || "",
  agPlugin.logo || "",
  Array.isArray(agPlugin.suggestedPrompts) ? agPlugin.suggestedPrompts.length : 0,
  hasAgPluginExtra ? "true" : "false",
  auditSrv.command || "",
  auditArgs[0] || "",
].join("\n"));
' "$PLUGIN_JSON" "$MARKET_JSON" "$RP_MANIFEST" "$RP_CONFIG" "$RULESET_JSON" "$AG_PLUGIN_JSON" "$AG_MCP_JSON"
  else
    echo "error: python3 or node is required to parse plugin manifests" >&2
    exit 1
  fi
}

echo "Running offline tests for the Claude Code and Antigravity plugin manifests..."

# 1. Manifests parse and agree with each other.
FIELDS="$(read_manifest_fields)"
P_NAME="$(sed -n 1p <<<"$FIELDS")"
P_VERSION="$(sed -n 2p <<<"$FIELDS")"
P_REPO="$(sed -n 3p <<<"$FIELDS")"
M_NAME="$(sed -n 4p <<<"$FIELDS")"
M_ENTRIES="$(sed -n 5p <<<"$FIELDS")"
M_SOURCE="$(sed -n 6p <<<"$FIELDS")"
RP_VERSION="$(sed -n 7p <<<"$FIELDS")"
RP_TYPE="$(sed -n 8p <<<"$FIELDS")"
RP_NO_COMP="$(sed -n 9p <<<"$FIELDS")"
RP_HAS_PLUGIN="$(sed -n 10p <<<"$FIELDS")"
RP_HAS_SKILL="$(sed -n 11p <<<"$FIELDS")"
RULESET_HAS_VALIDATE="$(sed -n 12p <<<"$FIELDS")"
RULESET_HAS_PR_TITLE="$(sed -n 13p <<<"$FIELDS")"
AG_NAME="$(sed -n 14p <<<"$FIELDS")"
AG_VERSION="$(sed -n 15p <<<"$FIELDS")"
AG_REPO="$(sed -n 16p <<<"$FIELDS")"
AG_LOGO="$(sed -n 17p <<<"$FIELDS")"
AG_PROMPTS="$(sed -n 18p <<<"$FIELDS")"
RP_HAS_AG_PLUGIN="$(sed -n 19p <<<"$FIELDS")"
AG_MCP_CMD="$(sed -n 20p <<<"$FIELDS")"
AG_MCP_ARG0="$(sed -n 21p <<<"$FIELDS")"

assert_eq "$P_NAME" "codex-worker" "plugin.json name is codex-worker"
if [[ "$P_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: plugin.json version '$P_VERSION' is not MAJOR.MINOR.PATCH" >&2; fi
assert_eq "$M_NAME" "castor6" "marketplace.json name is castor6"
assert_eq "$M_ENTRIES" "1" "marketplace lists the plugin exactly once"
assert_eq "$M_SOURCE" "./" "marketplace entry points at the repository root"
assert_eq "$RP_VERSION" "$P_VERSION" ".release-please-manifest.json matches plugin.json version"
assert_eq "$RP_TYPE" "simple" "release-please uses simple release-type"
assert_eq "$RP_NO_COMP" "true" "release-please omits component prefix from tags"
assert_eq "$RP_HAS_PLUGIN" "true" "release-please updates .claude-plugin/plugin.json version"
assert_eq "$RP_HAS_AG_PLUGIN" "true" "release-please updates .antigravity-plugin/plugin.json version"
assert_eq "$RP_HAS_SKILL" "true" "release-please updates skills/codex-worker/SKILL.md version"
assert_eq "$RULESET_HAS_VALIDATE" "true" "main branch ruleset requires validate check"
assert_eq "$RULESET_HAS_PR_TITLE" "true" "main branch ruleset requires pr-title check"

assert_eq "$AG_NAME" "codex-worker" "Antigravity plugin.json name is codex-worker"
assert_eq "$AG_VERSION" "$P_VERSION" "Antigravity plugin.json version matches release version"
assert_eq "$AG_LOGO" "assets/logo.svg" "Antigravity plugin.json logo path"
assert_exists "$AG_LOGO" "Antigravity logo asset exists"
if [[ "$AG_PROMPTS" -ge 1 && "$AG_PROMPTS" -le 3 ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: Antigravity suggestedPrompts count '$AG_PROMPTS' must be 1..3" >&2; fi
assert_eq "$AG_MCP_CMD" "node" "Antigravity mcp_config.json uses node"
assert_eq "$AG_MCP_ARG0" '${PLUGIN_ROOT}/scripts/mcp-server.mjs' "Antigravity mcp_config.json points at bundled mcp-server.mjs"
assert_exists "scripts/mcp-server.mjs" "bundled Antigravity MCP server exists"
assert_exists "scripts/audit-app.html" "bundled Antigravity Audit UI HTML exists"

# 2. The plugin repository URLs match the installers' default GitHub repo.
DEFAULT_REPO="$(sed -n 's/^DEFAULT_REPO="\(.*\)"$/\1/p' "$ROOT_DIR/install.sh")"
DEFAULT_REPO_PS="$(sed -n "s/^\$DefaultRepo = '\(.*\)'.*$/\1/p" "$ROOT_DIR/install.ps1" | tr -d '\r')"
assert_eq "$P_REPO" "https://github.com/$DEFAULT_REPO" "plugin.json repository matches install.sh DEFAULT_REPO"
assert_eq "$AG_REPO" "https://github.com/$DEFAULT_REPO" "Antigravity plugin.json repository matches install.sh DEFAULT_REPO"
assert_eq "$DEFAULT_REPO_PS" "$DEFAULT_REPO" "install.ps1 and install.sh share the default repo"

# 3. The skill sits where Claude Code auto-discovers plugin skills and stays version-synced.
SKILL_NAME="$(awk '{ sub(/\r$/, "") } NR == 1 && $0 != "---" { exit } NR > 1 && $0 == "---" { exit } /^name:[[:space:]]*/ { sub(/^name:[[:space:]]*/, ""); print; exit }' "$SKILL_FILE")"
assert_eq "$SKILL_NAME" "codex-worker" "skills/codex-worker/SKILL.md frontmatter name"
SKILL_META_LINE="$(awk '
  { sub(/\r$/, "") }
  NR == 1 && $0 != "---" { exit }
  NR > 1 && $0 == "---" { exit }
  /^metadata:[[:space:]]*$/ { in_meta = 1; next }
  in_meta && /^[^[:space:]]/ { in_meta = 0 }
  in_meta && /^[[:space:]]+version:[[:space:]]*/ { print; exit }
' "$SKILL_FILE")"
SKILL_VERSION="$(printf '%s\n' "$SKILL_META_LINE" | sed -E 's/^[[:space:]]*version:[[:space:]]*"?([0-9]+\.[0-9]+\.[0-9]+)"?.*/\1/')"
assert_eq "$SKILL_VERSION" "$P_VERSION" "skills/codex-worker/SKILL.md metadata.version matches plugin.json version"
if grep -Fq "x-release-please-version" <<<"$SKILL_META_LINE"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: skills/codex-worker/SKILL.md metadata.version line is missing x-release-please-version marker" >&2
fi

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
