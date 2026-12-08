# AGENTS.md

- Use focused branches and PRs targeting `main` for all changes, including documentation.
- Use Conventional Commits (`feat:`, `fix:`, `docs:`, `chore:`, etc.) for commits and PR titles so `release-please` can manage releases and changelog entries. Do not manually edit `.release-please-manifest.json`, `CHANGELOG.md`, `.claude-plugin/plugin.json` `version`, or `skills/codex-worker/SKILL.md` `metadata.version`—only the generated `release-please` PR updates them.
