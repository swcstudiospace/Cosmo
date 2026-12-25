<!-- openwiki:v1 {"module":"cosmo_host/priv/static/assets/js (2/3)","sourcesHash":"f56dac7a82dcf7c746fcb311e8c0f9c4159d9b242f8e097a5ac92f61670ab151","sourceSha":"f3e2d90d04f09a99af8fdf72049e2b94d5e1da3e","sources":["cosmo_host/priv/static/assets/js/phoenix_live_view.js"]} -->
# cosmo_host/priv/static/assets/js (2/3)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `cosmo_host/priv/static/assets/js/phoenix_live_view.js` implements the browser-side rendering, DOM patching, upload, and JS-command machinery for Phoenix LiveView.

## Interface

The bundle exports `LiveSocket`, `RenderingBuffer`, `ReportingBuffer`, `ViewHook`, `createHook`, `getFileURLForUpload`, and `isUsedInput` from `cosmo_host/priv/static/assets/js/phoenix_live_view.js`. In the provided part, `RenderingBuffer` and `ReportingBuffer` are defined in full; the other exports are referenced in the export table but their definitions are not in this part. Internally, `Rendered` constructs buffers through a `bufferClass` callback that defaults to `RenderingBuffer` and is re-read on every merge and render. `DOMPatch` is constructed with a view, container, HTML, streams, and optional target component id and performs patching via `perform()`. `LiveUploader` and `UploadEntry` manage file-entry state, `EntryUploader` pushes chunks over a channel, and the `JS` object dispatches client commands such as `push`, `navigate`, `patch`, `focus`, `dispatch`, and class/attribute toggles. Built-in hooks in this part are `LiveFileUpload`, `LiveImgPreview`, `FocusWrap`, and `InfiniteScroll`.

## Contracts

`ensureSameOrigin` throws on an invalid URL or a cross-origin destination. `DOM.getComponent` throws when no element matches the view id and component id. `Rendered.recursiveCIDToString` logs `render.missing-component` and throws when a component id is absent. `modifyRoot` throws on malformed HTML. `DOMPatch.teleport` throws when the portal target is missing or the teleported root has no id. `UploadEntry.fail` and `EntryUploader.error` are guarded so repeated failures return early; `fail` with `notifyServer` false does not push an error progress event. `EntryUploader.pushChunk` returns without pushing when its channel is not joined. `DOMPatch` skips locked, ignored, sticky, portal, stream, and pending-remove elements according to explicit attribute and private-state checks. `RenderingBuffer.beginRoot`/`endRoot` bracket a root element and rewrite its start tag through `modifyRoot`; `ReportingBuffer` tracks diff cursors separately for dynamics and keyed entries.

## Connections

This part depends on browser globals including `window`, `document`, `history`, `localStorage`, `FileReader`, `URL`, `CustomEvent`, `customElements`, and `structuredClone` when available. It uses morphdom, bundled in the same file, for DOM diffing. It interacts with a live socket through channel creation for uploads, latency simulation, debug checks, event silencing, view destruction, and history navigation. It also reads and writes `data-phx-*` attributes, `phxPrivate` element state, and dispatch events such as `phx:update` and `phx:live-file:updated`.

## Review notes

Check changes to attribute constants and `PHX_PENDING_ATTRS`, since patching, locking, and loading cleanup compare against them. Review `DOMPatch.onBeforeElUpdated` ordering, because focused inputs, locked elements, sticky elements, portals, and ignored elements each return early through different paths. Verify stream handling keeps `streamInserts`, `streamComponentRestore`, limits, resets, and delete ids consistent. Exercise upload failure, cancellation, and preflight paths, including auto-upload versus manual clearing. For `Rendered`, check keyed comprehension merging, component statics sharing, magic-id pruning, and `PHX_SKIP` behaviour. For `JS`, confirm command argument defaults and focus-stack cleanup still match caller expectations.

<!-- openwiki:generated -->

## Files

- `cosmo_host/priv/static/assets/js/phoenix_live_view.js`
