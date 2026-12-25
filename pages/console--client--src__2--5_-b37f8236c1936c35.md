<!-- openwiki:v1 {"module":"console/client/src (2/5)","sourcesHash":"e91fddfa09659843046c060c069751b44c519098b032426edda4ffaef0ef2856","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["console/client/src/App.tsx"]} -->
# console/client/src (2/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `console/client/src/App.tsx` provides shared display primitives and several secondary views for the console client, plus the root `App` component that switches between the task list, task detail, and creation forms.

## Interface

- `App` is the only exported name in this portion. It holds selection, focus, palette, shortcuts, focus-mode, view-request, uplift-request, toast, and `ViewPrefs` state, and renders one of `TaskDetail`, `NewTaskForm`, `CommissionForm`, or `TaskList`, with `CommandPalette`, `ShortcutsOverlay`, and `ToastStack` overlaid conditionally. Its external caller is not shown in this portion.
- Internal shared components: `SceneGlyph`/`SceneState`, `SkeletonBlock`/`TaskListSkeleton`/`FleetSkeleton`/`TaskDetailSkeleton`/`BoardSkeleton`, `CopyButton`/`CopyReceiptButton`, `CodeBlock`/`DiffBlock`/`RichBody`, `HoverCard` with `TaskHoverContent`/`EntryHoverContent`, `Sparkline`/`SparklinePair`, `CollapsibleGroup`/`CallTreeView`, `ToastCard`/`ToastStack`, `DisplaySettings`, and `ShortcutsOverlay`.
- Internal views: `ApprovalsView`, `DigestView` with `VoiceBriefingPanel`, `TransportStatusBlock`/`TransportStatusDetails`, `IdeView` with `TerminalPanel` and `IdeTreeNodes`, `CommandsView` with `VendoredPinsPanel`, and `UpliftView` with `UpliftGraphSvg`.
- Internal helpers include `entryKindLabel`, `entryReceiptText`, `tokenizeCodeLine`, `parseBodySegments` and its diff helpers, `parseWaveBoundary`/`buildCallGroups`, `buildIdeTree`, `fileLang`, `formatBytes`, `terminalStatusStyle`, `vendoredPinFor`, `upliftStatusColor`, `layoutUpliftGraph`, and `truncateLabel`.

## Contracts

- `SceneState` renders its action button only when both `actionLabel` and `onAction` are present; `danger` switches the container role from `status` to `alert` and the glyph and border colour.
- `RichBody` renders a single prose segment as a plain paragraph. Fenced code becomes a `CodeBlock` only when a closing fence exists. A diff region needs a recognised header plus at least 3 lines with at least 1 addition and 1 removal, or a standalone run of at least 4 tight `+`/`-` lines with at least 2 of each; otherwise the text stays prose.
- `tokenizeCodeLine` recognises `//` comments in all languages, `/* ... */` spans, `#` comments only when `lang` is in `HASH_COMMENT_LANGS`, quoted strings with backslash escapes, numbers, and words in `CODE_KEYWORDS`. Output is React spans.
- `entryReceiptText` takes the first non-empty body line, truncates it to 160 characters plus an ellipsis when longer, and appends `hash ...` only when `entry.entryHash` is set. Both copy buttons set `Copied ✓` for 1600 ms on clipboard success and reset it silently on failure.
- `buildCallGroups` walks entries in order, moves the current group on `status` entries matching `parseWaveBoundary`, and collects only `tool_call` entries, grouped by wave key then by `sessionId` or `__unattributed`. `CallTreeView` renders an empty message when the total call count is zero.
- `HoverCard` opens on mouse-enter or focus and closes on mouse-leave or blur outside the wrapper. While shown or hovered it installs a capturing `keydown` listener that stops propagation on Escape and dismisses the card.
- `ToastCard` auto-dismisses after 8000 ms, disarms the timer on mouse-enter or focus, and re-arms on mouse-leave or blur. `pushToast` in `App` keeps at most four toasts via `slice(-3)`.
- `App` keyboard handling toggles the palette on Ctrl/Cmd+K before any typing check; Escape unwinds shortcuts, palette, focus mode, selected task, then the new/commission forms in that order; a `g` chord arms for 900 ms and resolves the next key through `G_JUMPS`; `?` opens shortcuts. `changeViewPrefs` updates state and attempts a `localStorage` write under `VIEW_PREFS_KEY`, swallowing write errors.
- `ApprovalsView` separates `pending` and `resolved`; stored pending items resolve via buttons disabled while the mutation is pending or `a.id` is null, sending a trimmed `note` only when non-empty, while derived items render no resolve controls. `DigestView` rejects a non-positive or non-finite task id before calling `recordDigest`. `TerminalPanel` rejects an empty command locally before queueing.

## Connections

- Data comes through `api` methods called with React Query: `listApprovals`, `resolveApproval`, `getFleetDigest`, `listTasks`, `recordDigest`, `getVoiceBriefingScript`, `getTransportStatus`, `listTerminalRequests`, `requestTerminalCommand`, `getRepoTree`, `getRepoFile`, `getVendoredRegistries`, `getSlashLibrary`, `listUpliftSessions`, and `getUpliftGraph`, with `getSparklines` referenced only as a response type.
- Several queries poll at `POLL_INTERVAL_MS`; `ApprovalsView` and `DigestView` invalidate `approvals`/`tasks` query keys after mutations, and `TerminalPanel` invalidates `terminal-requests`.
- Rendering depends on CSS variables such as `--accent`, `--danger`, `--border`, `--surface`, `--dim`, and `--text`, and on theme classes including `ath-skeleton`, `ath-collapse`, `ath-hover-card`, `ath-toast`, `ath-view-enter`, and `ath-data`.
- Clipboard access uses `navigator.clipboard.writeText`. Types consumed include `Entry`, `TaskSummary`, `Wave`, `ViewPrefs`, `FontSize`, `ListView`, `DigestPeriod`, and the various `ApiResponse`-derived item types.

## Review notes

- Check tokenizer changes against unterminated strings, escaped quotes at line end, and `#` handling per language, since the scanner is hand-rolled and per-line.
- Check diff-detection changes against Markdown lists, signed numbers, and header-like prose, because the thresholds in `tryDiffRegion` decide what leaves prose rendering.
- Check `HoverCard` and `App` Escape handling together: the capturing card listener can stop the App-level unwind, and effect dependencies control when it is installed.
- Check `layoutUpliftGraph` for cycles and disconnected nodes; layering is bounded by node count and edges to unknown or identical endpoints are dropped.
- Check query-key and invalidation changes in `ApprovalsView`, `DigestView`, and `TerminalPanel`, and the `slice(-3)` toast cap and 8000 ms timer in `ToastCard`.
- Check the `App` global key handler's dependency list and the 900 ms `g` chord timer when changing palette, shortcuts, focus-mode, or selection state.

<!-- openwiki:generated -->

## Files

- `console/client/src/App.tsx`
