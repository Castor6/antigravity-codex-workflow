// esbuild bundles `.toml` imports as plain text (see mcp/build.mjs).
declare module '*.toml' {
  const text: string;
  export default text;
}
