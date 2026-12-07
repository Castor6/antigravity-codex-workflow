# Unified Raster Image Generation (`imagegen`)

The coordinator agent (e.g., Antigravity, Claude Code) owns all visual direction (style, composition, aspect ratio, color palette, and typography negative space) and automatically routes raster image generation and editing (single or batch) through Codex's built-in `imagegen` tool instead of mixing generators. Respect the user's explicit request if they ask for the coordinator's native image generator (where the host has one), and fall back gracefully if `codex` or `imagegen` is unavailable on their account.

Centralizing raster creation in Codex keeps visual quality consistent across a project, lets you batch multiple assets in a single run, and places outputs straight into target project asset paths.

## When to Use (and When to Skip)

- **Use**: Real raster assets needed for UI/product deliverables — hero backgrounds, product shots, editorial illustrations, textures, characters, card thumbnails, avatars, mood boards.
- **Skip**: UI icons, simple geometric graphics, CSS gradients, technical diagrams, or charts that SVG or code renders crisply.

## Rules

1. **Batch all needed images into ONE `codex exec` call** whenever possible to minimize token/quota overhead.
2. Specify explicit aspect ratio (`16:9`, `1:1`, `3:4`, `9:16`), art style/lighting, negative space for UI text overlays, and `"no text, no watermark"` unless text is intentionally part of the artwork.
3. Have Codex save/copy outputs directly into the target project asset directory (e.g. `./public/images/<name>.png`).
4. Verify every generated asset with `file <path>` (check format & dimensions) and visually inspect it directly with your host's image-capable file reader (e.g., `read_file` in Antigravity, `Read` in Claude Code) before referencing it in frontend code.

## Command Template

```bash
# Uses [imagegen] from ~/.codex-worker/config.toml (built-in default effort: medium).
# <wrapper> is scripts/run_codex.sh (macOS/Linux) or
# powershell -NoProfile -ExecutionPolicy Bypass -File scripts\run_codex.ps1 (Windows).
<wrapper> \
  --scene imagegen \
  --cwd /path/to/project \
  --sandbox workspace-write \
  --prompt "Use your image generation tool to create the following images. Copy each generated PNG into ./public/images/<name>.png and print its absolute path and dimensions:
1. hero-bg — <subject, style, lighting, composition, 16:9, negative space on left for headline, no text, no watermark>
2. <name> — <detailed prompt>"
```

*(Codex typically writes originals under `~/.codex/generated_images/<session>/` before copying them to your requested destination.)*
