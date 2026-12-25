<!-- openwiki:v1 {"module":"console/server/src (1/6)","sourcesHash":"8cf539af96ac1420309789447af56da57c67eb29f8317bcb25789f2bc8fb0ff4","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["console/server/src/actions.ts"]} -->
# console/server/src (1/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `console/server/src/actions.ts` defines the shared schemas, status and health derivations, audit-chain, event-bus, and SQL-aggregate helpers for agent tasks, waves, and thread entries.

## Interface

No `export` declarations or `defineAction` handlers appear in this portion; all names are module-local to `console/server/src/actions.ts`.

- Schemas and types: `waveStatus`, `taskStatus`, `entryKind`, `taskSummary`, `waveOut`, `entryOut`, `entryWithEvidence`, `evidenceOut`, `trackerSync`, `liveness`, `currentActivity`, plus snapshot schemas for transport, tool, slash-library, vendored-registry, swarm, substrate, lane, uplift, CI, repo-tree/file, terminal, planner, and issue-tree data.
- Task derivation: `deriveStatus`, `blockReasonForWave` (with `mentionsTitleExact`), `computeCurrentActivity`, `computeLastActivity`, `computeLiveness`, `normalizeTrackerSync`.
- Output mappers: `toEntryOut`, `toEvidenceOut` (with `isHttpUrlString`), `toUpliftGraphOut`, `toCiSnapshotOut`, `toTerminalRequestOut`, `toIssueTreeOut` (with `sanitizeIssueTreeNodes`), `toBusEventOut`, `toDeadLetterOut`, `toConsumerOut`, `toConsumerRuleOut`.
- Persistence helpers called by other helpers in this portion: `touchTask`, `invalidateTask`, `appendBusEvent`, `emitEvent`, `ensureSeededConsumers`, `computeBusHealth`, `withChainLock`, `appendEntry`, `resealFromEntry`, `appendRuleNote`, `computeVerification`.
- Read/aggregate helpers: `fetchEntryAggregates`, `fetchWaveAggregates`, `fetchRunningCallsByTask`, `computeToolCallStats`, `computeTaskTelemetry`, `computeFleetTotals`, `buildFleetHealthRow`, and their aggregate variants.

## Contracts

- Without a `statusOverride`, `deriveStatus` returns `done` only when `total > 0 && done === total`; otherwise `blocked` takes precedence over `running`, and `waiting` is the fallback. With an override, `status` is the override value, while `statusLine` still includes the tick count unless all waves are done.
- `httpUrl` accepts only strings that parse as `http:` or `https:` URLs, length 1–2000 after trimming. `toEvidenceOut` and `sanitizeIssueTreeNodes` re-check stored URLs at read time and replace non-conforming values with `null`, `""`, or absent `notionUrl`.
- `normalizeTrackerSync` returns `null` for `null`/`undefined`, unparseable strings, and schema failures.
- `VENDORED_REGISTRIES` is built by `vendoredRegistry.parse` on every row of the imported index, so malformed rows throw at module load.
- Issue-tree input is bounded by `issueTreeIssues`: top-level array max 200, depth max 12, total nodes max 500. Other collections enforce caps, e.g. slash-library entries max 2000 per source and sources max 16, swarm lanes max 2000 and tasks max 5000.
- `appendBusEvent` computes `globalSeq` and `taskSeq` inside the INSERT via `COALESCE(MAX(...),0)+1`, retries up to 4 attempts only on unique-constraint or SQLite busy/locked errors, then rethrows. `emitEvent` catches that failure, inserts a `deadLetters` row with `attempts: 1`, swallows a failure of that insert itself, and always invalidates `[["bus"]]`.
- `requireOwnerPrincipal` throws unless `ctx.viewer.isOwner === true`; `assertTaskExists` throws `"That task no longer exists."` when no task row matches.
- The audit chain hashes entries with SHA-256 over fields joined by `\u001f` and checkpoints joined by `\u001e`. `computeVerification` returns `ok: false` with reasons including `no-chain`, `checkpoint-mismatch`, `pre-chain-entry-hashed`, `unchained-entry`, `prev-hash-mismatch`, `entry-hash-mismatch`, and `head-mismatch`; it does not write. `appendEntryLocked` throws when the chain head cannot be advanced consistently after repair.
- `appendRuleNote` returns `null` when the rule cursor has moved or the task is gone, and throws after 5 attempts without writing the note.
- Telemetry sets `gateScore` and `tokenSpend` to `null` in both row-based and aggregate paths. Durations `<​= 0` or `null` are excluded from duration sums, averages, and maxima.
- Aggregate fetchers coerce counts, sums, timestamps, and positions through `Number(...)` before constructing `EntryAggregate`/`WaveAggregate` values.

## Connections

- `@​hatch/space-sdk` for `defineAction`, `z`, `ActionsModule`, and `Ctx` (only `z` and `Ctx` are used in this portion).
- `drizzle-orm` operators and `sql`, plus `BatchItem` for batched SQLite statements.
- `console/server/src/schema.ts` for all table definitions and `BUS_EVENT_TYPES`; `console/server/src/logic.ts` for `deriveStatusFromWaveAggregate`, `parseWaveTransition`, `waveTransitionMatches`, `flattenNoteText`, `sanitizeStructuredText`, aggregate builders, and related types.
- `console/server/src/redact.ts` (`redactSecrets`) and `console/server/src/plane.ts` (`planeGetShellPrefs`, `planeSaveShellPrefs`) are imported in this portion but not called in the code shown.
- `console/registries/index.json` is imported as `vendoredRegistriesIndex` and parsed into `VENDORED_REGISTRIES`.

## Review notes

- Check any change to `deriveStatus`, `blockReasonForWave`, or the aggregate equivalents against exact wave matching: `parseWaveTransition`/`waveTransitionMatches` or the `Wave ${position} —` token, whole-phrase title matching, and exclusion of bodies starting with `Planner:`.
- Check URL-handling changes at both boundaries: `httpUrl` on input and `isHttpUrlString` in `toEvidenceOut`/`sanitizeIssueTreeNodes` on output.
- Check chain changes under `withChainLock`, the conditional head update in `appendEntryLocked`, and the pre-chain reseal path in `resealFromEntryLocked`; verify `computeVerification` reasons still match the stored head, genesis, and checkpoint.
- Check bus changes for the retry predicate in `appendBusEvent`, the non-throwing contract of `emitEvent`, seeded-consumer insertion with `onConflictDoNothing`, and per-rule cursors in `runConsumers`-related helpers.
- Check fleet/telemetry changes preserve the SQL aggregation and `Number(...)` coercion in `fetchEntryAggregates`/`fetchWaveAggregates`, and that health penalties in `buildFleetHealthRow` still apply only as coded: blocked 40, stalled 25, feed-dark 10, error-rate scaled by 20, tracker conflict 10, clamped 0–100.

<!-- openwiki:generated -->

## Used by

- `console/client/src/App.tsx`
- `console/client/src/api.ts`
- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/actions.ts`
