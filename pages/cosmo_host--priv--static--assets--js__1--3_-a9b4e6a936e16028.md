<!-- openwiki:v1 {"module":"cosmo_host/priv/static/assets/js (1/3)","sourcesHash":"f25e9079bc3164861f80a688a35f42a21187c7599961102c4271fb1b4c2d2c04","sourceSha":"e323a82c87f2057231ddf03c45e334c12a2d0b61","sources":["cosmo_host/priv/static/assets/js/app.js","cosmo_host/priv/static/assets/js/chat.js","cosmo_host/priv/static/assets/js/phoenix.js"]} -->
# cosmo_host/priv/static/assets/js (1/3)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory contains the browser-side JavaScript for the LiveView console, including its page hooks and the Phoenix channel transport.

## Interface

- `cosmo_host/priv/static/assets/js/app.js` exports nothing; on load it adds click-to-hide handlers to `[role=alert][data-flash]` elements, reads the `meta[name='csrf-token']` value, constructs `LiveView.LiveSocket("/live", Phoenix.Socket, {longPollFallbackMs: 2500, params: {_csrf_token: [redacted], hooks: window.CosmoHooks || {}})`, calls `liveSocket.connect()`, and assigns `window.liveSocket`.
- `cosmo_host/priv/static/assets/js/chat.js` is an immediately invoked strict-mode function that assigns `window.CosmoHooks = {CcShell, CcScroll, CcComposer, CcTool}`. `CcShell` handles shell chrome, `CcScroll` transcript following, `CcComposer` the message input, and `CcTool` tool-card opening; each implements `mounted` and `destroyed`, and all except `CcTool` also use `updated` where shown. It also registers a capturing document click handler for `[data-confirm]`.
- `cosmo_host/priv/static/assets/js/phoenix.js` defines the global `Phoenix` with exported names `Channel`, `LongPoll`, `Presence`, `Serializer`, and `Socket`. `Socket` is the name passed by `app.js` to `LiveSocket`; `Channel`, `Push`, `Timer`, `Ajax`, `LongPoll`, `Presence`, and the serializer also interact internally.

## Contracts

- `chat.js` wraps `localStorage` reads and writes in `try`/`catch`: reads return `null` on failure and writes silently do nothing. Persisted sidebar state is only `"collapsed"` or absent; persisted theme is only `"light"`, `"dark"`, or absent.
- Sidebar toggling persists only outside the `(max-width: 800px)` media query; in the narrow case `"open"` is transient and closing restores the saved wide-screen value. Theme cycles absent → `"light"` → `"dark"` → absent. `syncSidebarToggles` rewrites `aria-expanded` on `[data-cc-toggle-sidebar]` buttons and is re-run from `updated`.
- `CcScroll` starts `pinned = true` and recomputes it on scroll as `scrollHeight - scrollTop - clientHeight <​= 80`. `follow()` scrolls to the bottom only while pinned, and resets `pinned` when `location.pathname` changes. It observes subtree mutations and resizes and disconnects both observers on `destroyed`.
- `CcComposer` derives an `@​` mention from text before the caret with `/(?:^|\s)@​([^\s@​]*)$/`, debounces `pushEvent("mention", {query})` by 120 ms, and ignores stale results whose query no longer matches `currentMention()`. Slash-menu acceptance additionally requires `matchesDraft`: the whole draft must match `/^\/\S*$/` and contain the item token case-insensitively. While either menu has items, Enter is prevented from submitting; otherwise Enter submits unless Shift is held, or unless a coarse-pointer device has a send button and no Ctrl/Cmd modifier. Escape dismisses the open menu, or blurs when no menu is open. `showMention` builds buttons with `textContent`, not HTML strings, and skips non-string or empty paths.
- `copyCode` strips characters matched by `/[^\P{Cc}\t\n]|\p{Bidi_Control}/gu` before `navigator.clipboard.writeText`, and reports `"Copy failed"` on rejection.
- `CcTool.maybeOpen` only opens: it sets `open = true` when `dataset.ccAutoopen === "true"` and the element is not already open, on both `mounted` and `updated`.
- In `phoenix.js`, `Channel.join` throws if called twice on one instance, and `Channel.push` throws before any join. Pushes made while disconnected or not joined are buffered and sent after the join `ok` reply. `Channel.trigger` throws if an `onMessage` override returns a falsy payload for a non-empty payload.
- The serializer throws when a binary field exceeds 255 bytes. `LongPoll.poll` handles statuses 200, 204, 410, 403, 0, and 500 and throws on any other status; batches are capped at `MAX_LONGPOLL_BATCH_SIZE = 100`.
- `Socket` drops sends from a non-current or non-open connection, and drops non-leave pushes whose `join_ref` no longer matches the channel or whose channel is closed. Heartbeat timeout closes the transport with code 1000 and schedules reconnection when the socket still uses that connection.

## Connections

- `app.js` depends on the globals `Phoenix`, `LiveView`, `window.CosmoHooks`, and a `meta[name='csrf-token']` element in the document.
- `chat.js` depends on server-rendered DOM hooks (`.cc-sidebar`, `.cc-code`, `.cc-composer-wrap`, `.cc-main`, `#cc-input`, `#cc-slash`, `#cc-mention`, `#cc-search`), on `pushEvent` events `lv:clear-flash` and `mention`, and on handled events `composer:reset`, `composer:set`, and `mention:results`. It uses `localStorage`, `matchMedia`, `MutationObserver`, `ResizeObserver`, and `navigator.clipboard`.
- `phoenix.js` depends on `WebSocket` or its `LongPoll` fallback (XHR/fetch via `Ajax`), `sessionStorage` for the fallback marker, and browser timers; `app.js` sets `longPollFallbackMs: 2500`.

## Review notes

- Check load order: if `chat.js` has not run before `app.js`, the `|| {}` fallback silently starts the socket with no hooks.
- Check cleanup symmetry in each hook's `destroyed` (listeners, observers, and `mentionTimer`) and that `updated` restores client-only state (`aria-expanded`, composer height/`hidden`, scroll pinning) after server patches.
- Check any change to menu keyboard handling against both menus being open, IME composition (`event.isComposing` / keyCode 229), and modifier shortcuts, which `CcComposer` explicitly leaves alone.
- Treat `phoenix.js` changes as transport-wide: re-verify `connectWithFallback`, `Connection.isCurrent` gating of stale transports, heartbeat/reconnect timers, and `leaveOpenTopic` duplicate-topic behaviour, since `app.js` relies on this file's `Socket` for every LiveView page.

<!-- openwiki:generated -->

## Files

- `cosmo_host/priv/static/assets/js/app.js`
- `cosmo_host/priv/static/assets/js/chat.js`
- `cosmo_host/priv/static/assets/js/phoenix.js`
