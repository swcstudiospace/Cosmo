import { defineConfig } from "vitest/config";

// Client test harness (ADR-3 §2): Vitest + Testing Library + jsdom for the
// client only. The server keeps `bun test` (see package.json "test").
export default defineConfig({
  esbuild: { jsx: "automatic" },
  test: {
    environment: "jsdom",
    setupFiles: ["./vitest.setup.ts"],
    include: ["client/src/**/*.test.{ts,tsx}"],
    // The vendored SDK's dist uses extensionless relative imports, which
    // Bun's resolver (the platform build) accepts but Node ESM does not.
    // Inlining the SDK lets Vite's resolver apply extension resolution.
    server: { deps: { inline: [/@hatch\/space-sdk/] } },
  },
});
