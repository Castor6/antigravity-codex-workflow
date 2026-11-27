# Unified Raster Image Generation (`imagegen`)

When using this workflow's unified raster pipeline, Antigravity owns all visual direction (style, composition, aspect ratio, color palette, and typography negative space) and routes raster image generation and editing (single or batch) through Codex's built-in `imagegen` tool instead of mixing generators. Respect the user's explicit request if they ask for Antigravity's native generator, or fall back gracefully if their Codex account does not enable `imagegen`.

Centralizing raster creation in Codex keeps visual quality consistent across a project, lets you batch multiple assets in a single run, and places outputs straight into target project asset paths.

## When to Use (and When to Skip)

- **Use**: Real raster assets needed for UI/product deliverables — hero backgrounds, product shots, editorial illustrations, textures, characters, card thumbnails, avatars, mood boards.
- **Skip**: UI icons, simple geometric graphics, CSS gradients, technical diagrams, or charts that SVG or code renders crisply.

## Rules

1. **Batch all needed images into ONE `codex exec` call** whenever possible to minimize token/quota overhead.
2. Specify explicit aspect ratio (`16:9`, `1:1`, `3:4`, `9:16`), art style/lighting, negative space for UI text overlays, and `"no text, no watermark"` unless text is intentionally part of the artwork.
3. Have Codex save/copy outputs directly into the target project asset directory (e.g. `./public/images/<name>.png`).
4. Verify every generated asset with `file <path>` (check format & dimensions) and visually inspect it directly with `read_file` before referencing it in frontend code.

## Command Template

```bash
# Omit --model to inherit $CODEX_WORKER_MODEL or ~/.codex/config.toml (pass --model <name> only if needed)
<skill_dir>/scripts/run_codex.sh \
  --cwd /path/to/project \
  --effort medium \
  --sandbox workspace-write \
  --prompt "Use your image generation tool to create the following images. Copy each generated PNG into ./public/images/<name>.png and print its absolute path and dimensions:
1. hero-bg — <subject, style, lighting, composition, 16:9, negative space on left for headline, no text, no watermark>
2. <name> — <detailed prompt>"
```

*(Codex typically writes originals under `~/.codex/generated_images/<session>/` before copying them to your requested destination.)*
