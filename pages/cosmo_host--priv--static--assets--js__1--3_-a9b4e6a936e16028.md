<!-- openwiki:v1 {"module":"cosmo_host/priv/static/assets/js (1/3)","sourcesHash":"e3615559ae5562238191ee5aba58946e348f2c83cc61e94c241e4d2f36b2957e","sourceSha":"1b0e5c468fef95d0c5cc7edf0c0c96dc30ed26b3","sources":["cosmo_host/priv/static/assets/js/app.js","cosmo_host/priv/static/assets/js/chat.js","cosmo_host/priv/static/assets/js/phoenix.js"]} -->
# cosmo_host/priv/static/assets/js (1/3)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory holds the browser client JavaScript that wires the host's server-rendered pages to its LiveView socket and implements the chat page's client-side behaviour.

## Interface

- `cosmo_host/priv/static/assets/js/app.js` exports nothing; on load it adds click-to-hide handlers to `[role=alert][data-flash]` elements, reads the CSRF token from `meta[name='csrf-token']`, constructs `new LiveView.LiveSocket("/live", Phoenix.Socket, {longPollFallbackMs: 2500, params: {_csrf_token: [redacted], hooks: window.CosmoHooks || {}})`, calls `liveSocket.connect()`, and exposes it as `window.liveSocket`.
- `cosmo_host/priv/static/assets/js/chat.js` is an immediately-invoked function that sets `window.CosmoHooks = {CcShell, CcScroll, CcComposer}` for `app.js` to pass to the `LiveSocket`. Each hook implements `mounted()`, `updated()`, and `destroyed()`; `CcScroll` adds `follow()`, and `CcComposer` adds `input()`, `menuItems()`, `menuKey()`, `matchesDraft()`, `paintMenu()`, `accept()`, `replace()`, and `resize()`. It also registers one top-level capture-phase `document` click listener for `[data-confirm]`.
- `cosmo_host/priv/static/assets/js/phoenix.js` assigns the `Phoenix` global from an IIFE whose exports are `Channel`, `LongPoll`, `Presence`, `Serializer`, and `Socket`. Within the shown sources only `Phoenix.Socket` is called directly, by `app.js`; `Push`, `Timer`, `Ajax`, and `Connection` are internal to the bundle.

## Contracts

- In `chat.js`, `CcShell.mounted()` restores `data-cc-sidebar` and `data-theme` on `document.documentElement` from `localStorage`; only `"collapsed"` sidebar and `"light"`/`"dark"` theme values are applied, anything else removes the attribute. Wide-screen sidebar toggles persist, narrow-screen (`(max-width: 800px)`) `"open"` state does not.
- `CcComposer.menuKey()` accepts a slash-menu item on `Enter`/`Tab` only when `matchesDraft()` confirms the item's `data-cc-command` token still matches the current `/`-prefixed textarea value; `Escape` sets `dismissed` until the next `input` event. Key handling returns early during IME composition and for modifier shortcuts other than Ctrl/Cmd+Enter.
- `CcScroll` keeps `this.pinned` true while the element is within `PIN_DISTANCE` (80) pixels of the bottom and resets `pinned` to true when `location.pathname` changes.
- `copyCode` in `chat.js` writes code text to the clipboard after removing characters matched by `UNSAFE_TO_PASTE` (control characters other than tab/newline, plus Unicode bidi controls); a rejected clipboard write changes the button label to `"Copy failed"` instead of propagating.
- In `phoenix.js`, `Channel.join()` throws if called twice on one instance and `Channel.push()` throws before `join()`; `Channel.trigger()` throws if an `onMessage` override returns a falsy payload. Pushes made while the socket cannot push are buffered and sent when the join push receives `"ok"`. The binary serializer throws when a `join_ref`, `ref`, `topic`, or `event` field exceeds 255 bytes. `LongPoll.poll()` throws on any poll status other than 200, 204, 410, 403, 0, or 500.

## Connections

- `app.js` depends on the globals `LiveView` and `Phoenix`, on `window.CosmoHooks` being set before it runs, and on a `meta[name='csrf-token']` element existing; it dereferences the query result without a null check, so a missing element throws before the socket is created.
- `chat.js` depends on `localStorage`, `window.matchMedia`, `window.confirm`, `navigator.clipboard`, `MutationObserver`, and `ResizeObserver`, and on server-rendered markup using the selectors `.cc-code`, `.cc-sidebar`, `.cc-main`, `.cc-composer-wrap`, `#cc-input`, `#cc-slash`, and the `data-cc-*` attributes. It pushes `lv:clear-flash` events to the server for `info`/`error` flash keys and handles `composer:reset` and `composer:set` server events via `handleEvent`.
- All `localStorage` access in `chat.js` is wrapped in `try`/`catch`: reads return `null` and writes are silently dropped on failure, so preferences revert on the next page load.
- `phoenix.js` depends on `WebSocket` or its `LongPoll` fallback (XHR/fetch via its internal `Ajax`), `sessionStorage` for fallback memorisation, and `location` for endpoint construction.

## Review notes

- Check any change to hook names in `window.CosmoHooks`, to the DOM selectors and `data-cc-*` attributes in `chat.js`, or to the `composer:reset`/`composer:set` event names against the server-rendered markup and event senders, which are not in the shown sources.
- Verify `destroyed()` removes every listener and observer added in `mounted()` for each hook; `CcShell`, `CcScroll`, and `CcComposer` each register several, including document-level and observer-based ones.
- Treat `phoenix.js` as a single bundled unit: internal classes reach the exports through the IIFE's export table, so renaming or removing an internal binding can break `Socket`, `Channel`, or `Serializer` without any other shown file changing.
- Re-check `app.js` load order and the `longPollFallbackMs` and CSRF params whenever script tags or the socket endpoint change, since `app.js` reads both the token and `window.CosmoHooks` exactly once at load.

<!-- openwiki:generated -->

## Files

- `cosmo_host/priv/static/assets/js/app.js`
- `cosmo_host/priv/static/assets/js/chat.js`
- `cosmo_host/priv/static/assets/js/phoenix.js`
