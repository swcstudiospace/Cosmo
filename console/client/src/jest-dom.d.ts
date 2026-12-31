// Makes the jest-dom matcher types visible to the client tsconfig program
// (vitest.setup.ts lives outside the client project, so its import of the
// augmentation would otherwise not be seen by `bun run typecheck`).
import "@testing-library/jest-dom/vitest";
