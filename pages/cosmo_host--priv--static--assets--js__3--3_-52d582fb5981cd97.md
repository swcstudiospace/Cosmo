<!-- openwiki:v1 {"module":"cosmo_host/priv/static/assets/js (3/3)","sourcesHash":"3b3db71eae3a8bfc8f261eab84998d57aaaca7cbcae5705ed8af411745c7e6d8","sourceSha":"f3e2d90d04f09a99af8fdf72049e2b94d5e1da3e","sources":["cosmo_host/priv/static/assets/js/phoenix_live_view.js"]} -->
# cosmo_host/priv/static/assets/js (3/3)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `cosmo_host/priv/static/assets/js/phoenix_live_view.js` implements the browser runtime for LiveView, including DOM commands, hooks, view synchronisation, navigation, form handling, and uploads.

## Interface

The member list of `phoenix_live_view_exports`, returned at the end of the visible code, is not shown in this part. Internally visible interfaces include:

- `JS` as `js_default`: `show`, `hide`, `toggle`, `toggleClasses`, `toggleAttr`, `addOrRemoveClasses`, `setOrRemoveAttrs`, `hasAllClasses`, `isToggledOut`, `filterToEls`, `defaultDisplay`, and `transitionClasses`, together with additional members defined outside the visible fragment.
- `js_commands_default(liveSocket, eventType)`: returns `exec`, `show`, `hide`, `toggle`, `addClass`, `removeClass`, `toggleClass`, `transition`, `setAttribute`, `removeAttribute`, `toggleAttribute`, `push`, `navigate`, `patch`, and `ignoreAttributes`.
- `ViewHook`: provides `js`, `pushEvent`, `pushEventTo`, `handleEvent`, `removeHandleEvent`, `upload`, and `uploadTo`, plus lifecycle methods `mounted`, `beforeUpdate`, `updated`, `destroyed`, `disconnected`, and `reconnected`.
- `View`: manages one view element through methods including `join`, `update`, `applyDiff`, `performPatch`, `pushEvent`, `pushInput`, `pushFormSubmit`, `uploadFiles`, `destroy`, and hook-management methods.
- `LiveSocket`: visible public methods include `version`, `connect`, `disconnect`, `replaceTransport`, `execJS`, and `js`, plus debug, profiling, and latency-simulation controls.
- `TransitionSet`, `createHook`, and `getFileURLForUpload` are also defined.

`LiveSocket` creates `View` instances, binds browser events, and routes channel messages. `View` invokes hooks, `DOMPatch`, upload handling, and `JS.exec`. `ViewHook.js()` and `LiveSocket.js()` both expose command objects created by `js_commands_default`.

## Contracts

- `View` throws `Cannot bind multiple views to the same DOM element.` when its element already has a non-dead bound view.
- Accessing an unattached hook’s `liveSocket` getter, or its internal view accessor, throws an error containing the element’s `outerHTML`.
- Show, hide, and toggle operations dispatch `phx:show-start`, `phx:show-end`, `phx:hide-start`, or `phx:hide-end`. For a non-`remove` toggle path, visibility and classes determine the branch; a `remove` event returns without showing a hidden element.
- Class and attribute mutations are recorded through `dom_default.putSticky` and `getSticky`, merging new additions and removals with previously recorded sticky state.
- Blocking transitions delegate timing to `view.transition`; non-blocking transitions call the start callback immediately and schedule completion with `setTimeout`.
- `pushWithReply` resolves with an error object when disconnected, on channel error, or on timeout. `pushHookEvent` rejects when disconnected and converts an error result into a thrown `Error`.
- Stale pending diffs whose `joinCount` differs from the current count are discarded during `applyPendingUpdates`.
- Form submits are withheld while uploads have entry errors or remain in progress or awaiting preflight; failed preflight or upload completion routes to the blocked path instead of the completion path.
- `navigate` and `patch` call `ensureSameOrigin` before changing location state.
- History patch and redirect completion is ignored when the supplied `linkRef` no longer matches `LiveSocket.linkRef`.

## Connections

The code depends on `dom_default` for DOM lookup, private and sticky element state, event dispatch, and attribute handling. `View` depends on `Rendered`, `DOMPatch`, `ElementRef`, `LiveUploader`, channel push/receive callbacks, and `LiveSocket` services. `LiveSocket` depends on the supplied Phoenix socket constructor, `browser_default` for history, cookies, storage, and redirects, `hooks_default` for internal hooks, `TransitionSet` for deferred DOM work, and browser globals including `window`, `document`, `history`, `CustomEvent`, `FormData`, and `URLSearchParams`.

## Review notes

Check changes to sticky class and attribute merging, transition start/end ordering, and `requestAnimationFrame` sequencing. Verify hook creation, replacement, destruction, and listener cleanup, especially protected-property handling. Review join, pending-diff, child-view, and reconnect ordering, since several paths defer work through `pendingJoinOps`. Also check upload preflight grouping, blocked-submit handling, history `linkRef` checks, origin checks, and error paths for disconnected sockets, missing targets, unknown hooks, and missing component targets.

<!-- openwiki:generated -->

## Files

- `cosmo_host/priv/static/assets/js/phoenix_live_view.js`
