#!/usr/bin/env bash
set -euo pipefail

# Offline test suite for install.sh.
# Compatible with macOS system /bin/bash 3.2, Linux GNU Bash 5+, and Git Bash.

ROOT_DIR="$(CDPATH= cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
INSTALLER="$ROOT_DIR/install.sh"

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
[[ -z "$TMP_BASE" ]] && TMP_BASE="/"
TMP_ROOT="$(mktemp -d "${TMP_BASE}/acw-install-test.XXXXXX")"
TMP_ROOT="$(CDPATH= cd -P -- "$TMP_ROOT" && pwd -P)"
trap 'rm -rf -- "$TMP_ROOT"' EXIT

FAKE_HOME="$TMP_ROOT/home"
mkdir -p -- "$FAKE_HOME/.codex-worker"
printf '[default]\nmodel = "user-pinned"\n' >"$FAKE_HOME/.codex-worker/config.toml"
printf '{"run_id":"existing"}\n' >"$FAKE_HOME/.codex-worker/audit.jsonl"

PASS=0
FAIL=0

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

assert_path_exists() {
  local p="$1"
  local label="$2"
  if [[ -e "$p" || -L "$p" ]]; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: $label (expected path to exist: $p)" >&2
    FAIL=$((FAIL + 1))
  fi
}

assert_path_missing() {
  local p="$1"
  local label="$2"
  if [[ ! -e "$p" && ! -L "$p" ]]; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: $label (expected path not to exist: $p)" >&2
    FAIL=$((FAIL + 1))
  fi
}

run_installer() {
  HOME="$FAKE_HOME" TMPDIR="$TMP_ROOT" \
    ACW_REPO="" ACW_REF="" ACW_TARGET="" ACW_SOURCE="" ACW_ARCHIVE="" \
    ACW_PLUGIN="" ACW_SKILL_ONLY="" ACW_LINK="" ACW_SKIP_TESTS="" ACW_FORCE="" ACW_UNINSTALL="" \
    ANTIGRAVITY_CSRF_TOKEN="" ANTIGRAVITY_LS_ADDRESS="" \
    "${BASH:-bash}" "$INSTALLER" "$@"
}

# Build a GitHub-style tarball containing the Antigravity plugin files, skill, and a fast self-test probe.
ARCHIVE_STAGE="$TMP_ROOT/archive-stage/codex-worker-main"
mkdir -p -- \
  "$ARCHIVE_STAGE/.antigravity-plugin" \
  "$ARCHIVE_STAGE/.claude-plugin" \
  "$ARCHIVE_STAGE/assets" \
  "$ARCHIVE_STAGE/scripts" \
  "$ARCHIVE_STAGE/skills" \
  "$ARCHIVE_STAGE/tests"
cp -- "$ROOT_DIR/.antigravity-plugin/plugin.json" "$ARCHIVE_STAGE/.antigravity-plugin/plugin.json"
cp -- "$ROOT_DIR/.claude-plugin/plugin.json" "$ARCHIVE_STAGE/.claude-plugin/plugin.json"
cp -- "$ROOT_DIR/mcp_config.json" "$ARCHIVE_STAGE/mcp_config.json"
cp -- "$ROOT_DIR/README.md" "$ARCHIVE_STAGE/README.md"
cp -- "$ROOT_DIR/assets/logo.svg" "$ARCHIVE_STAGE/assets/logo.svg"
cp -- "$ROOT_DIR/scripts/mcp-server.mjs" "$ARCHIVE_STAGE/scripts/mcp-server.mjs"
cp -- "$ROOT_DIR/scripts/audit-app.html" "$ARCHIVE_STAGE/scripts/audit-app.html"
cp -R -- "$ROOT_DIR/skills/codex-worker" "$ARCHIVE_STAGE/skills/codex-worker"
cat >"$ARCHIVE_STAGE/tests/run_codex.test.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
ROOT="$(CDPATH= cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
[[ -f "$ROOT/skills/codex-worker/SKILL.md" ]]
[[ -x "$ROOT/skills/codex-worker/scripts/run_codex.sh" ]]
echo "ARCHIVE_SELF_TEST_OK"
EOF
chmod +x "$ARCHIVE_STAGE/tests/run_codex.test.sh"
ARCHIVE_V1="$TMP_ROOT/repo-v1.tar.gz"
tar -czf "$ARCHIVE_V1" -C "$TMP_ROOT/archive-stage" "codex-worker-main"

# Build a second archive with a distinguishable marker file to test updates.
printf 'v2-marker\n' >"$ARCHIVE_STAGE/skills/codex-worker/VERSION.txt"
ARCHIVE_V2="$TMP_ROOT/repo-v2.tar.gz"
tar -czf "$ARCHIVE_V2" -C "$TMP_ROOT/archive-stage" "codex-worker-main"

# Build a minimal mock source repo with a failing offline self-test.
FAIL_SRC="$TMP_ROOT/fail-src"
mkdir -p -- "$FAIL_SRC/skills/codex-worker/scripts" "$FAIL_SRC/tests"
printf -- '---\nname: codex-worker\n---\n' >"$FAIL_SRC/skills/codex-worker/SKILL.md"
cat >"$FAIL_SRC/tests/run_codex.test.sh" <<'EOF'
#!/usr/bin/env bash
echo "simulated test failure" >&2
exit 1
EOF
chmod +x "$FAIL_SRC/tests/run_codex.test.sh"

# 1. --help exits 0 and prints usage
out="$(run_installer --help 2>&1)"
assert_contains "$out" "Usage: install.sh [OPTIONS]" "help prints usage"

# 2. Fresh archive install defaults to the Antigravity plugin target (with offline self-test enabled)
DEFAULT_TARGET="$FAKE_HOME/.gemini/config/plugins/codex-worker"
out="$(run_installer --archive "$ARCHIVE_V1" 2>&1)"
assert_contains "$out" "Running offline self-test..." "fresh install runs offline self-test"
assert_contains "$out" "ARCHIVE_SELF_TEST_OK" "archive self-test executed and passed"
assert_contains "$out" "Installed: $DEFAULT_TARGET" "fresh install targets ~/.gemini/config/plugins/codex-worker"
assert_path_exists "$DEFAULT_TARGET/.antigravity-plugin/plugin.json" "Antigravity plugin.json installed"
assert_path_exists "$DEFAULT_TARGET/mcp_config.json" "mcp_config.json installed"
assert_path_exists "$DEFAULT_TARGET/README.md" "README.md installed"
assert_path_exists "$DEFAULT_TARGET/assets/logo.svg" "logo.svg installed"
assert_path_exists "$DEFAULT_TARGET/scripts/mcp-server.mjs" "mcp-server.mjs installed"
assert_path_exists "$DEFAULT_TARGET/scripts/audit-app.html" "audit-app.html installed"
assert_path_exists "$DEFAULT_TARGET/skills/codex-worker/SKILL.md" "plugin SKILL.md installed"
assert_path_exists "$DEFAULT_TARGET/skills/codex-worker/scripts/run_codex.sh" "plugin run_codex.sh installed"
assert_path_exists "$DEFAULT_TARGET/skills/codex-worker/scripts/audit_codex.sh" "plugin audit_codex.sh installed"
assert_eq "$([[ -x "$DEFAULT_TARGET/skills/codex-worker/scripts/audit_codex.sh" ]] && echo yes || echo no)" "yes" "plugin audit_codex.sh is executable"
assert_path_exists "$DEFAULT_TARGET/.codex-worker-install.json" "install metadata written"
assert_contains "$(cat "$DEFAULT_TARGET/.codex-worker-install.json")" '"mode": "plugin"' "plugin marker records plugin mode"
assert_path_missing "$DEFAULT_TARGET/.claude-plugin" "plugin install excludes .claude-plugin"
assert_path_missing "$DEFAULT_TARGET/tests" "plugin install excludes tests"
assert_path_missing "$FAKE_HOME/.agents" "never creates ~/.agents"

# 3. Managed plugin update without --force replaces files cleanly and leaves no staging/backup leftovers
out="$(run_installer --archive "$ARCHIVE_V2" --skip-tests 2>&1)"
assert_contains "$out" "Updated: $DEFAULT_TARGET" "second install reports update"
assert_contains "$out" "codex-worker_audit" "plugin update prints MCP refresh note"
assert_path_exists "$DEFAULT_TARGET/skills/codex-worker/VERSION.txt" "updated file present"
leftovers="$(find "$FAKE_HOME/.gemini/config/plugins" -maxdepth 1 -name '.codex-worker.*' | wc -l | tr -d ' ')"
assert_eq "$leftovers" "0" "no leftover staging or backup directories"

# 4. Uninstall managed plugin preserves ~/.codex-worker/config.toml
out="$(run_installer --uninstall 2>&1)"
assert_contains "$out" "Uninstalled: $DEFAULT_TARGET" "uninstall removes managed plugin dir"
assert_path_missing "$DEFAULT_TARGET" "target directory removed"
assert_path_exists "$FAKE_HOME/.codex-worker/config.toml" "user config.toml preserved on uninstall"
assert_path_exists "$FAKE_HOME/.codex-worker/audit.jsonl" "user audit.jsonl preserved on uninstall"

# 5. Uninstall when already absent is a clean no-op
out="$(run_installer --uninstall 2>&1)"
assert_contains "$out" "Nothing to uninstall" "idempotent uninstall succeeds"

# 5b. --skill-only installs standalone skill to ~/.gemini/config/skills/codex-worker
SKILL_DEFAULT_TARGET="$FAKE_HOME/.gemini/config/skills/codex-worker"
out="$(run_installer --skill-only --archive "$ARCHIVE_V1" --skip-tests 2>&1)"
assert_contains "$out" "Installed: $SKILL_DEFAULT_TARGET" "--skill-only targets ~/.gemini/config/skills/codex-worker"
assert_path_exists "$SKILL_DEFAULT_TARGET/SKILL.md" "standalone SKILL.md installed"
assert_path_missing "$SKILL_DEFAULT_TARGET/mcp_config.json" "standalone skill excludes mcp_config.json"
assert_contains "$(cat "$SKILL_DEFAULT_TARGET/.codex-worker-install.json")" '"mode": "skill"' "skill marker records skill mode"
out="$(run_installer --skill-only --uninstall 2>&1)"
assert_contains "$out" "Uninstalled: $SKILL_DEFAULT_TARGET" "--skill-only --uninstall removes standalone skill"
assert_path_missing "$SKILL_DEFAULT_TARGET" "standalone skill dir removed"

# 5c. --plugin with custom --target installs plugin layout there
CUSTOM_PLUGIN_TARGET="$TMP_ROOT/custom-plugin/codex-worker"
out="$(run_installer --plugin --target "$CUSTOM_PLUGIN_TARGET" --archive "$ARCHIVE_V1" --skip-tests 2>&1)"
assert_contains "$out" "Installed: $CUSTOM_PLUGIN_TARGET" "--plugin --target installs plugin into custom dir"
assert_path_exists "$CUSTOM_PLUGIN_TARGET/.antigravity-plugin/plugin.json" "custom plugin target has plugin.json"
assert_path_exists "$CUSTOM_PLUGIN_TARGET/skills/codex-worker/SKILL.md" "custom plugin target has SKILL.md"

# 6. Refuses to overwrite or uninstall an unmanaged directory without --force
UNMANAGED_TARGET="$TMP_ROOT/custom-target/codex-worker"
mkdir -p -- "$UNMANAGED_TARGET"
printf 'keep-me\n' >"$UNMANAGED_TARGET/custom.txt"

status=0
out="$(run_installer --archive "$ARCHIVE_V1" --target "$UNMANAGED_TARGET" --skip-tests 2>&1)" || status=$?
assert_eq "$status" "1" "refuses overwriting unmanaged dir without --force"
assert_contains "$out" "non-managed directory" "explains non-managed directory error"
assert_path_exists "$UNMANAGED_TARGET/custom.txt" "unmanaged files left untouched"

status=0
out="$(run_installer --uninstall --target "$UNMANAGED_TARGET" 2>&1)" || status=$?
assert_eq "$status" "1" "refuses uninstalling unmanaged dir without --force"
assert_path_exists "$UNMANAGED_TARGET/custom.txt" "unmanaged files preserved on rejected uninstall"

out="$(run_installer --archive "$ARCHIVE_V1" --target "$UNMANAGED_TARGET" --skip-tests --force 2>&1)"
assert_contains "$out" "Replaced: $UNMANAGED_TARGET" "--force replaces unmanaged dir"
assert_path_exists "$UNMANAGED_TARGET/SKILL.md" "SKILL.md installed after --force"
assert_path_missing "$UNMANAGED_TARGET/custom.txt" "old unmanaged file replaced"

# 7. Failing offline self-test aborts before touching target
FAIL_TARGET="$TMP_ROOT/fail-target/codex-worker"
status=0
out="$(run_installer --source "$FAIL_SRC" --target "$FAIL_TARGET" 2>&1)" || status=$?
assert_eq "$status" "1" "failing self-test aborts install"
assert_contains "$out" "offline self-test failed" "prints self-test failure message"
assert_path_missing "$FAIL_TARGET" "target untouched when self-test fails"

# 8. --link mode from local source (no marker in source repo; uninstall removes link only)
LOCAL_SRC="$TMP_ROOT/local-repo"
mkdir -p -- "$LOCAL_SRC/.antigravity-plugin" "$LOCAL_SRC/scripts" "$LOCAL_SRC/skills"
cp -- "$ROOT_DIR/.antigravity-plugin/plugin.json" "$LOCAL_SRC/.antigravity-plugin/plugin.json"
cp -- "$ROOT_DIR/mcp_config.json" "$LOCAL_SRC/mcp_config.json"
cp -- "$ROOT_DIR/scripts/mcp-server.mjs" "$LOCAL_SRC/scripts/mcp-server.mjs"
cp -- "$ROOT_DIR/scripts/audit-app.html" "$LOCAL_SRC/scripts/audit-app.html"
cp -R -- "$ROOT_DIR/skills/codex-worker" "$LOCAL_SRC/skills/codex-worker"
LINK_TARGET="$TMP_ROOT/link-target/codex-worker"
PLUGIN_LINK_TARGET="$TMP_ROOT/plugin-link-target/codex-worker"

if ln -s "$LOCAL_SRC/skills/codex-worker" "$TMP_ROOT/probe-link" 2>/dev/null && [[ -L "$TMP_ROOT/probe-link" ]]; then
  rm -f -- "$TMP_ROOT/probe-link"
  out="$(run_installer --source "$LOCAL_SRC" --target "$LINK_TARGET" --link --skip-tests 2>&1)"
  assert_contains "$out" "Installed (symlink): $LINK_TARGET" "skill link mode creates symlink"
  assert_path_missing "$LOCAL_SRC/skills/codex-worker/.codex-worker-install.json" "link mode does not dirty source repo"

  out="$(run_installer --source "$LOCAL_SRC" --target "$LINK_TARGET" --link --skip-tests 2>&1)"
  assert_contains "$out" "Already linked: $LINK_TARGET" "repeated link mode is idempotent"

  out="$(run_installer --uninstall --target "$LINK_TARGET" 2>&1)"
  assert_contains "$out" "Uninstalled symlink: $LINK_TARGET" "uninstall removes symlink"
  assert_path_missing "$LINK_TARGET" "symlink removed"
  assert_path_exists "$LOCAL_SRC/skills/codex-worker/SKILL.md" "uninstalling symlink keeps source repo intact"

  out="$(run_installer --plugin --source "$LOCAL_SRC" --target "$PLUGIN_LINK_TARGET" --link --skip-tests 2>&1)"
  assert_contains "$out" "Installed (symlink): $PLUGIN_LINK_TARGET" "plugin link mode creates symlink"
  out="$(run_installer --uninstall --plugin --target "$PLUGIN_LINK_TARGET" 2>&1)"
  assert_contains "$out" "Uninstalled symlink: $PLUGIN_LINK_TARGET" "uninstall removes plugin symlink"
  assert_path_exists "$LOCAL_SRC/.antigravity-plugin/plugin.json" "uninstalling plugin symlink keeps source repo intact"
fi

# 9. Pipe execution (`cat install.sh | bash -s -- ...`) works identically to `curl | bash`
PIPE_TARGET="$TMP_ROOT/pipe-target/codex-worker"
out="$(HOME="$FAKE_HOME" TMPDIR="$TMP_ROOT" ANTIGRAVITY_CSRF_TOKEN="" ANTIGRAVITY_LS_ADDRESS="" "${BASH:-bash}" -s -- --archive "$ARCHIVE_V1" --target "$PIPE_TARGET" --skip-tests <"$INSTALLER" 2>&1)"
assert_contains "$out" "Installed: $PIPE_TARGET" "piped execution installs cleanly"
assert_path_exists "$PIPE_TARGET/SKILL.md" "piped execution installed SKILL.md"

# 10. Invalid flags and unsafe targets rejected with exit code 2
status=0
out="$(run_installer --plugin --skill-only --archive "$ARCHIVE_V1" --skip-tests 2>&1)" || status=$?
assert_eq "$status" "2" "--plugin and --skill-only rejected"

status=0
out="$(run_installer --archive "$ARCHIVE_V1" --link --skip-tests 2>&1)" || status=$?
assert_eq "$status" "2" "--link with --archive rejected"

status=0
out="$(run_installer --target "$FAKE_HOME" --archive "$ARCHIVE_V1" --skip-tests 2>&1)" || status=$?
assert_eq "$status" "2" "unsafe target HOME rejected"

status=0
out="$(run_installer --target "$FAKE_HOME/.gemini/config/plugins" --archive "$ARCHIVE_V1" --skip-tests 2>&1)" || status=$?
assert_eq "$status" "2" "unsafe target plugins root rejected"

status=0
out="$(run_installer --target "$FAKE_HOME/.gemini/config/skills" --archive "$ARCHIVE_V1" --skip-tests 2>&1)" || status=$?
assert_eq "$status" "2" "unsafe target skills root rejected"

status=0
out="$(run_installer --target "$FAKE_HOME/.claude/skills" --archive "$ARCHIVE_V1" --skip-tests 2>&1)" || status=$?
assert_eq "$status" "2" "unsafe target Claude Code skills root rejected"

status=0
out="$(run_installer --target "$LOCAL_SRC/skills/codex-worker" --source "$LOCAL_SRC" --skip-tests 2>&1)" || status=$?
assert_eq "$status" "2" "target equal to source skill dir rejected"

status=0
out="$(run_installer --plugin --target "$LOCAL_SRC" --source "$LOCAL_SRC" --skip-tests 2>&1)" || status=$?
assert_eq "$status" "2" "target equal to source repo dir rejected"

status=0
out="$(run_installer --repo "bad repo!" --ref "main" --skip-tests 2>&1)" || status=$?
assert_eq "$status" "2" "invalid --repo rejected"

status=0
out="$(run_installer --ref "../bad" --skip-tests 2>&1)" || status=$?
assert_eq "$status" "2" "invalid --ref rejected"

echo "PASS: $PASS, FAIL: $FAIL"
[[ "$FAIL" -eq 0 ]]
