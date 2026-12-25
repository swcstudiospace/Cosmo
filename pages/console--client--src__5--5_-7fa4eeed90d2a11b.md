<!-- openwiki:v1 {"module":"console/client/src (5/5)","sourcesHash":"9596e3b32fc7c40c4bb307a1861bc497412198852ff6451890da8fef05c0e554","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["console/client/src/App.tsx","console/client/src/api.ts","console/client/src/globals.d.ts","console/client/src/main.tsx"]} -->
# console/client/src (5/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This portion of `console/client/src` implements the task-detail, planner, post-mortem, patterns, bridges, subscriptions, thread-entry, and composer views shown in `console/client/src/App.tsx` part 5 of 5, plus the RPC client and application bootstrap.

## Interface

- `console/client/src/api.ts` exports `api`, created by `createActionClient<​typeof Actions>()`, and re-exports the `ApiRequest` and `ApiResponse` types. Components in the shown `App.tsx` portion call it as `api.<​action>({ ... })`.
- `console/client/src/main.tsx` exports nothing; it finds `[data-generated-space-root]`, throws if absent, and renders `<​App />` inside `StrictMode`, `QueryClientProvider` with `spaceQueryClient`, and a `div.hatch-space-root[data-hatch-space-root]`.
- `console/client/src/globals.d.ts` declares module `*.css`.
- Internal components in the shown portion: `PostmortemPanel({taskId, taskStatus, onRecorded})`, `PatternsView({onOpen})`, `StatusPagePanel({taskId})`, `BridgesView()`, `SubscriptionFeed({subscriptionId})`, `SubscriptionsView()`, `RecentEditsStrip({entries})`, `IssueTreeNodes({nodes, depth})`, `IssuesPanel({taskId})`, `PlannerWaveRow({taskId, wave, waves, onDone, onNotify})`, `PlannerPanel({taskId, waves, onDone, onNotify})`, `TaskDetail({...})`, `AddWaveForm({taskId, onAdded})`, `HashTag({entry})`, `EntryMeta({label, time, accent, entry})`, `CompleteCallForm({entryId, onComplete})`, `EvidenceBar({entry, onAttached})`, `ThreadEntry({entry, onCompleteCall})`, and `Composer({taskId, hasUplift, onSent})`. `TaskDetail` renders the panels, `PlannerPanel`, `Composer`, `ThreadEntry`, and `EvidenceBar`; `PlannerPanel` renders `PlannerWaveRow` and `AddWaveForm`.

## Contracts

- Evidence URLs become `<​a target="_blank" rel="noreferrer">` only when `safeHttpHref(ev.url)` returns a value; otherwise a present URL renders as plain text.
- Forms reject empty required input before mutating: split requires a title, owner-switch requires a question and at least one option, subscription requires a programme, a subscriber label, and at least one event class, rename and add-wave require a title, evidence requires a label and a URL or text value, composer requires a body and, in tool mode, a tool name, and SLA requires a positive integer.
- `TaskDetail` consumes each `focusEntryId` and `focusPanel` once via `handledEntryFocusRef`/`handledPanelFocusRef`, resetting the ref when the focus value clears; a panel-focus timer is cleared only on unmount or when replaced.
- Thread memory validates stored values in `loadThreadMemory` (finite numeric id, positive `windowSize`, positive `scrollY`) and truncates persisted entries to the last 40 in `saveThreadMemory`; both wrap `localStorage` access in `try/catch` and fall back to the in-memory `threadMemory` map.
- Mutations surface failures distinctly: some set local error state (`PostmortemPanel`, `SubscriptionsView` subscribe, rename, SLA, evidence, composer, receipt export), some call `onNotify(..., "block")` (`PlannerWaveRow` status change, `completeCall`, `setTaskStatus`), `unsubscribe` and `startChain`/`runVerify` use empty `onError`, and several use `onSettled` to invalidate queries regardless of outcome.
- `TaskDetail` selects `"done"` only through a confirmation step; other status values mutate immediately. The completion banner auto-dismisses after 7000 ms in an effect keyed only on `celebrate`.

## Connections

- Server actions via `api`: `generatePostmortem`, `recordPostmortem`, `minePatterns`, `getStatusPage`, `getBridgeStatus`, `getSubscriptionFeed`, `listSubscriptions`, `listTasks`, `subscribe`, `unsubscribe`, `getIssueTree`, `setWaveStatus`, `recordPlannerAction`, `getTask`, `getTelemetry`, `completeToolCall`, `setTaskStatus`, `setSlaLimit`, `initChain`, `verifyChain`, `exportReceipt`, `deleteTask`, `renameTask`, `addWave`, `attachEvidence`, `postReply`, `logToolCall`, `logUpdate`, and `setUpliftedPrompt`. `api.ts` imports the `Actions` type from `console/server/src/actions` (as given: `../../server/src/actions`) type-only, and `createActionClient` from `@​hatch/space-sdk/client`.
- React Query (`useQuery`, `useMutation`, `useQueryClient`) for fetching, mutation pending/error state, and invalidation of `["task", taskId]`, `["tasks"]`, `["telemetry", taskId]`, `["telemetry-fleet"]`, and `["subscriptions"]`.
- Helpers and types used but not defined in the shown portion include `formatTime`, `formatClock`, `statusColor`, `safeHttpHref`, `livenessLabel`, `livenessColor`, `EVIDENCE_KINDS`, `EVIDENCE_KIND_LABELS`, `WAVE_STATUSES`, `FIELDS`, `fieldClass`, `useLiveUpdates`, `useNow`, and the referenced child panels.

## Review notes

- Check that any new evidence or issue-tree URL rendering keeps the gated-anchor/plain-text branching, and that new entry kinds are handled in `ThreadEntry` before the default agent branch.
- Verify focus, windowing (`THREAD_WINDOW_STEP = 60`), and scroll-restore changes against a refresh while scrolled up, a pinned-to-bottom reader, and a stale `focusEntryId`.
- Confirm new mutations choose an explicit error surface and the correct `onSettled`/`onSuccess` invalidation set; do not copy the silent `onError: () => {}` pattern without checking the caller can observe failure.
- Keep `main.tsx` provider nesting and both root class/attribute intact when editing bootstrap, and keep `api.ts` action typing sourced from the server `Actions` type.

<!-- openwiki:generated -->

## Files

- `console/client/src/App.tsx`
- `console/client/src/api.ts`
- `console/client/src/globals.d.ts`
- `console/client/src/main.tsx`
