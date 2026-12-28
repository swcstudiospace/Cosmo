<!-- openwiki:v1 {"module":"console/server/src (1/6)","sourcesHash":"f139a6488d38634226dddf0890b9319517e3299c186a58a8e138f213bcad6ea8","sourceSha":"d07b16251246089e8074fd8cd4f1ab02886ee927","sources":["console/server/src/actions.ts"]} -->
# console/server/src (1/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `console/server/src/actions.ts` defines the validation schemas, derived-status and health calculations, event-bus and audit-chain machinery, and SQL-aggregate read helpers for agent tasks, waves, thread entries, and recorded external snapshots.

## Interface

No `defineAction` calls or module exports are visible in this part; the surface consists of internal helpers and Zod output schemas consumed elsewhere in the same file. Key helpers are `deriveStatus`, `computeCurrentActivity`, `computeLastActivity`, and `computeLiveness` for task summaries; `blockReasonForWave` for blocked-wave output; `toEntryOut`, `toEvidenceOut`, `toBusEventOut`, `toDeadLetterOut`, `toUpliftGraphOut`, `toCiSnapshotOut`, `toTerminalRequestOut`, and `toIssueTreeOut` for row-to-response conversion; `appendBusEvent` and `emitEvent` for the bus; `appendEntry`, `appendRuleNote`, and `resealFromEntry` for chained writes; `computeVerification` for chain checks; and `fetchEntryAggregates`, `fetchWaveAggregates`, and `fetchRunningCallsByTask` for fleet reads. Within this part, `emitEvent` calls `appendBusEvent`, `appendEntry` and `resealFromEntry` run under `withChainLock`, and `computeBusHealth` calls `ensureSeededConsumers`.

## Contracts

`deriveStatus` returns `done` from wave counts only when `total > 0 && done === total`; a `statusOverride` takes precedence for the status value, but the returned `statusLine` still includes the ticked count except when all waves are done. `httpUrl` accepts only non-empty strings up to 2000 characters parsing to `http:` or `https:`; `normalizeTrackerSync` returns `null` on absent, unparsable, or schema-invalid input. Read paths re-check stored URLs: `toEvidenceOut` nulls a non-http(s) evidence URL, and `sanitizeIssueTreeNodes` rewrites a bad node `url` to `""` and drops a bad `notionUrl`. `VENDORED_REGISTRIES` is built by parsing every imported index row with `vendoredRegistry.parse`, so malformed rows throw at module load. Issue-tree input is capped by `.max(200)` on the top-level array and a `superRefine` rejecting depth over 12 or more than 500 total nodes. Several snapshot inputs reject empty required strings and cap arrays, e.g. slash-library entries per source at 2000 and swarm lanes at 2000.

`appendBusEvent` computes `globalSeq` and per-task `taskSeq` inside the insert SQL, retries up to 4 attempts only on messages matching unique-constraint, `SQLITE_BUSY`, or locked-database patterns, and otherwise rethrows. `emitEvent` catches append failures, inserts a dead-letter row with `attempts: 1`, swallows failure of that insert itself, and always calls `ctx.invalidateQueries({ queryKeys: [["bus"]] })`. `requireOwnerPrincipal` throws unless `ctx.viewer.isOwner === true`, returning label `Ove`, `Ove (via Muse delegation)`, or `Ove (via Muse schedule)` based on `viewer.delegate`. `assertTaskExists` throws `That task no longer exists.` when no task row matches. `computeVerification` returns `ok: false` with reasons including `no-chain`, `head-mismatch`, `checkpoint-mismatch`, `pre-chain-entry-hashed`, `unchained-entry`, `prev-hash-mismatch`, and `entry-hash-mismatch` instead of repairing. `withChainLock` serialises per task via a process-local `Map<​number, Promise<​void>>`. Aggregate fetchers coerce SQL numeric results with `Number(...)` and timestamps via `new Date(Number(n))` before building `EntryAggregate`/`WaveAggregate` values.

## Connections

This part imports `defineAction`, `z`, `ActionsModule`, and `Ctx` from `@​hatch/space-sdk`; query operators and `BatchItem` from `drizzle-orm` and `drizzle-orm/batch`; all tables and `BUS_EVENT_TYPES` via `./schema`; `redactSecrets` from `./redact` and `planeGetShellPrefs`/`planeSaveShellPrefs` from `./plane` (neither is called in the visible code); the vendored index JSON from `../../registries/index.json`; and pure helpers including `deriveStatusFromWaveAggregate`, `parseWaveTransition`, `waveTransitionMatches`, `parseTaskStatusOverride`, `flattenNoteText`, and `sanitizeStructuredText` from `./logic`. Hashing uses the global `crypto.subtle.digest` with SHA-256. Persistence is accessed only through `ctx.db<​typeof schema>()`, and cache invalidation through `ctx.invalidateQueries`.

## Review notes

Check any change to `deriveStatus` against both the override and aggregate paths, since `deriveStatusFromWaveAggregate` in `./logic` must produce the same status lines. Review edits to the `appendBusEvent` retry regex, sequence SQL, and unique-index assumptions together, as concurrency behaviour depends on all three. Treat changes to `computeEntryHash`, `computeCheckpoint`, field separators, or field order as chain-breaking: existing stored hashes will no longer verify. Verify that new entry-writing paths go through `appendEntry`, `appendRuleNote`, or `resealFromEntry` rather than inserting thread rows directly, and that task-scoped writers call `assertTaskExists` and the owner check where sibling actions do. When changing caps or URL handling, check both the write-side Zod schema and the read-side re-check, since rows predating validation are handled only at read time.

<!-- openwiki:generated -->

## Used by

- `console/client/src/App.tsx`
- `console/client/src/api.ts`
- `console/scripts/plane-smoke.ts`

## Files

- `console/server/src/actions.ts`
