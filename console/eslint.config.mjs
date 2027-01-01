// ESLint 9 flat config for console/ — ADR-3 §3 (Console React Restructure).
//
// Rule-set scoping, recorded per the ADR's own method (a gate that cannot
// pass as written is scoped to its evident purpose, with the scoping on the
// record):
//  - The full type-checked set with the eventstream error family
//    (no-explicit-any, no-unsafe-*, no-floating-promises as errors) applies
//    to the ADR-2 modular layout (lib/, services/, state/, hooks/,
//    components/, features/, app/) and to the repo-owned server modules
//    (logic.ts, plane.ts, redact.ts). New code lands there and is held to
//    the full set from the foundation wave onward.
//  - The inherited monolith files (client/src/App.tsx, server/src/actions.ts,
//    server/src/schema.ts and the current root files) carry the
//    syntax-level recommended set for now: they were written direct-to-Space
//    with no lint at all, and the type-checked unsafe family against them is
//    a per-tranche shrinking baseline (same mechanism as the ADR-5 size
//    register), not a foundation-wave gate. Each tranche that extracts code
//    moves it into the full-set directories above.
//  - Boundary rules (ADR-2 layer matrix) and the size law (ADR-5) apply
//    everywhere from day one: transport (the api client) is services-only;
//    no cross-feature deep imports (a feature is imported through its
//    index); lib/ is framework-free; files cap at ~500 lines with the
//    registered exceptions in size-exceptions.md capped at their registered
//    counts so they can only shrink.
import js from "@eslint/js";
import tseslint from "typescript-eslint";
import reactHooks from "eslint-plugin-react-hooks";

const TRANSPORT = {
  group: ["**/api"],
  message:
    "Transport is services-only (ADR-2): only client/src/services/ may import the api client.",
};
const FEATURE_DEEP = {
  group: ["**/features/*/**"],
  message:
    "No cross-feature deep imports (ADR-2): import a feature through its index.",
};
const FRAMEWORK = {
  group: [
    "react",
    "react-dom",
    "@hatch/space-sdk",
    "@hatch/space-sdk/*",
    "@tanstack/*",
  ],
  message: "lib/ is framework-free (ADR-2).",
};

export default tseslint.config(
  {
    ignores: [
      "**/node_modules/**",
      ".bun-cache/**",
      "**/dist/**",
      "**/dist-cvm/**",
      "vendor/**",
      ".space-build/**",
    ],
  },

  // Baseline set — the inherited tree.
  {
    files: [
      "client/src/**/*.{ts,tsx}",
      "server/src/**/*.ts",
      "client/*.mjs",
      "*.ts",
    ],
    extends: [js.configs.recommended, ...tseslint.configs.recommended],
    rules: {
      // Underscore-prefixed bindings are deliberate (the codebase's own
      // convention for intentionally-unused destructures).
      "@typescript-eslint/no-unused-vars": [
        "error",
        { argsIgnorePattern: "^_", varsIgnorePattern: "^_" },
      ],
    },
  },

  // React hooks rules: the live code already carries disable comments
  // naming react-hooks/exhaustive-deps, so the
  // plugin is part of the toolchain. rules-of-hooks is an error everywhere;
  // exhaustive-deps is a warning on the inherited monolith (visible baseline,
  // per-tranche shrinking) and an error in the modular layout (next block
  // but one).
  {
    files: ["client/src/**/*.{ts,tsx}"],
    plugins: { "react-hooks": reactHooks },
    rules: {
      "react-hooks/rules-of-hooks": "error",
      "react-hooks/exhaustive-deps": "warn",
    },
  },

  // Full type-checked set — the modular layout + repo-owned server modules.
  {
    files: [
      "client/src/lib/**/*.{ts,tsx}",
      "client/src/services/**/*.{ts,tsx}",
      "client/src/state/**/*.{ts,tsx}",
      "client/src/hooks/**/*.{ts,tsx}",
      "client/src/components/**/*.{ts,tsx}",
      "client/src/features/**/*.{ts,tsx}",
      "client/src/app/**/*.{ts,tsx}",
      "server/src/logic.ts",
      "server/src/plane.ts",
      "server/src/redact.ts",
    ],
    extends: [...tseslint.configs.recommendedTypeChecked],
    languageOptions: {
      parserOptions: {
        projectService: true,
        tsconfigRootDir: import.meta.dirname,
      },
    },
    rules: {
      "@typescript-eslint/no-explicit-any": "error",
      "@typescript-eslint/no-unsafe-assignment": "error",
      "@typescript-eslint/no-unsafe-call": "error",
      "@typescript-eslint/no-unsafe-member-access": "error",
      "@typescript-eslint/no-unsafe-return": "error",
      "@typescript-eslint/no-unsafe-argument": "error",
      "@typescript-eslint/no-floating-promises": "error",
    },
  },

  // Boundary rules (ADR-2).
  {
    files: [
      "client/src/*.ts",
      "client/src/*.tsx",
      "client/src/services/**/*.{ts,tsx}",
    ],
    rules: {
      "no-restricted-imports": ["error", { patterns: [FEATURE_DEEP] }],
    },
  },
  {
    files: [
      "client/src/components/**/*.{ts,tsx}",
      "client/src/features/**/*.{ts,tsx}",
      "client/src/app/**/*.{ts,tsx}",
      "client/src/hooks/**/*.{ts,tsx}",
      "client/src/state/**/*.{ts,tsx}",
    ],
    rules: {
      "no-restricted-imports": [
        "error",
        { patterns: [TRANSPORT, FEATURE_DEEP] },
      ],
    },
  },
  {
    files: ["client/src/lib/**/*.{ts,tsx}"],
    rules: {
      "no-restricted-imports": [
        "error",
        { patterns: [TRANSPORT, FEATURE_DEEP, FRAMEWORK] },
      ],
    },
  },

  // Frozen server (ADR-2): the two no-useless-assignment findings in
  // actions.ts (durationMinutes, chosenOptionIndex — dead stores) are
  // recorded in the W3 Unit 2 PR and left for Server A to clear when the
  // file unfreezes; the toolchain does not edit the frozen import.
  {
    files: ["server/src/actions.ts", "server/src/schema.ts"],
    rules: { "no-useless-assignment": "off" },
  },

  // Size law (ADR-5): ~500-line cap; registered exceptions capped at their
  // registered counts (size-exceptions.md) so they can only shrink.
  {
    files: ["client/src/**/*.{ts,tsx}", "server/src/**/*.ts"],
    rules: { "max-lines": ["error", { max: 500 }] },
  },
  {
    files: ["client/src/App.tsx"],
    rules: { "max-lines": ["error", { max: 31643 }] },
  },
  {
    files: ["server/src/actions.ts"],
    rules: { "max-lines": ["error", { max: 26790 }] },
  },
  {
    files: ["server/src/schema.ts"],
    rules: { "max-lines": ["error", { max: 1663 }] },
  },
  {
    // Temporary format-adoption exception (see size-exceptions.md): the
    // Prettier pass pushed this test file over the cap; it is split under
    // the cap when FU-1 discharges, and the exception expires there.
    files: ["server/src/logic.test.ts"],
    rules: { "max-lines": ["error", { max: 566 }] },
  },
);
