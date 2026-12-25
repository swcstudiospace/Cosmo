<!-- openwiki:v1 {"module":"cosmo_host/priv/static/assets/js (1/3)","sourcesHash":"0df1d7b32f2c6e3adbe7b983e1ebef5c4c5ca3f35f34eece4626627f6c696f58","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["cosmo_host/priv/static/assets/js/app.js","cosmo_host/priv/static/assets/js/phoenix.js"]} -->
# cosmo_host/priv/static/assets/js (1/3)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module provides the browser-side socket, channel, and presence protocol used to connect console pages to the server, plus the small page wiring that starts that connection.

## Interface

- `cosmo_host/priv/static/assets/js/app.js` exports nothing as a module; it attaches click handlers to every `[role=alert][data-flash]` element, reads the `meta[name='csrf-token']` content value, constructs `new LiveView.LiveSocket("/live", Phoenix.Socket, {longPollFallbackMs: 2500, params: {_csrf_token: [redacted], calls `liveSocket.connect()`, and assigns the instance to `window.liveSocket`.
- `cosmo_host/priv/static/assets/js/phoenix.js` defines the global `Phoenix` from an IIFE and exports `Channel`, `LongPoll`, `Presence`, `Serializer`, and `Socket`. `Push`, `Timer`, `Ajax`, and `Connection` are internal to that file and are not in the export map.
- `Socket` is called with an endpoint and options including `timeout`, `transport`, `params`, `encode`/`decode`, `vsn`, `heartbeatIntervalMs`, `rejoinAfterMs`, `reconnectAfterMs`, `longPollFallbackMs`, `longpollerTimeout`, `sessionStorage`, `authToken`, `logger`, and `debug`; it exposes `connect`, `disconnect`, `channel`, `push`, `ping`, `onOpen`/`onClose`/`onError`/`onMessage`, `off`, `connectionState`, and `isConnected`.
- `Channel` exposes `join`, `push`, `leave`, `on`, `off`, `onClose`, `onError`, and `onMessage`. `Presence` binds to a channel and exposes `onJoin`, `onLeave`, `onSync`, and `list`, plus static `syncState`, `syncDiff`, and `list`.

## Contracts

- `Channel.join()` throws if called more than once on the same instance, and `Channel.push()` throws if called before `join()`. `Channel.trigger()` throws when an `onMessage` override returns a falsy value for a truthy payload.
- A `Push` records at most one received response; `receive(status, callback)` invokes the callback immediately if that status was already received, otherwise it queues the hook. Sending starts a timeout timer that triggers a `timeout` response through the channel reply event.
- Channel state is one of `closed`, `errored`, `joined`, `joining`, or `leaving`. On join `ok`, buffered pushes are sent and cleared; on join `error`, join `timeout`, or channel `phx_error`, state becomes `errored` and a rejoin is scheduled only while the socket is connected. Rejoin does nothing while `leaving`, and `Socket.leaveOpenTopic()` leaves an existing joined or joining channel with the same topic before a rejoin.
- `Serializer.encode` emits JSON `[join_ref, ref, topic, event, payload]` unless `payload` is an `ArrayBuffer`, in which case it emits the binary form and throws if any of `join_ref`, `ref`, `topic`, or `event` exceeds 255 bytes. `decode` reverses both forms, mapping binary replies to event `phx_reply` with payload `{status, response}`.
- `Ajax.request` throws `No suitable XMLHttpRequest implementation found` when none of `XDomainRequest`, `XMLHttpRequest`, or `fetch` with `AbortController` is available; JSON parsing returns `null` for empty input and for parse failures. `LongPoll.poll()` throws on any response status other than `200`, `204`, `410`, `403`, `0`, or `500`, closes with code `1008` on `403`, and retries through `closeAndRetry` on `410` with an existing token, timeout, `0`, or `500`.
- `Socket` buffers pushes while disconnected and flushes them on open, dropping a buffered or encoded push when its `join_ref` no longer matches the channel's current join ref or the channel is closed. `Connection` forwards transport events to the socket only while it is still the socket's current connection, and forwards `onclose` at most once.

## Connections

- `cosmo_host/priv/static/assets/js/app.js` depends on the DOM for flash elements and the CSRF meta tag, and on the globals `LiveView.LiveSocket` and `Phoenix.Socket` being present before it runs.
- `cosmo_host/priv/static/assets/js/phoenix.js` depends on browser globals including `window`, `document`, `location`, `WebSocket`, `XMLHttpRequest` or `fetch`/`AbortController`, `sessionStorage`, `TextEncoder`/`TextDecoder`, `btoa`/`atob`, and optionally `XDomainRequest` and `CloseEvent`.
- `Socket` derives its URL by appending `/websocket` to the endpoint, then socket params and `vsn` (default `2.0.0`), choosing `wss` when `location.protocol` starts with `https` and `ws` otherwise. `LongPoll` rewrites `ws:​//`/`wss:​//` to `http:​//`/`https:​//` and `/websocket` to `/longpoll`, and sends batched pushes as `application/x-ndjson` in batches of at most 100.

## Review notes

- Check any change to the export map in `cosmo_host/priv/static/assets/js/phoenix.js` against the `Phoenix.Socket` use in `cosmo_host/priv/static/assets/js/app.js`, and check changes to event names (`phx_join`, `phx_reply`, `phx_leave`, `phx_close`, `phx_error`), the default version, timeouts, or serializer layout against the server side that consumes them.
- Check changes to `longPollFallbackMs`, the `phx:fallback:<​transport>` session-storage key, heartbeat timing (default 30000 ms), rejoin delays (default 1000/2000/5000 ms, then 10000 ms), and reconnect delays (default 10–2000 ms steps, then 5000 ms), since these alter when the client gives up on WebSocket, retries channels, or declares the connection dead.
- Check changes to `Presence` key handling: state objects are built with `Object.create(null)` and cloned through `JSON.parse(JSON.stringify(...))`, so non-JSON values in presence metadata and keys colliding with `Object.prototype` names are the sensitive cases.
- In `cosmo_host/priv/static/assets/js/app.js`, check the flash handler and CSRF lookup together with the pages that render them: the handler only sets the `hidden` attribute, and the socket is constructed from the meta tag value at script evaluation time.

<!-- openwiki:generated -->

## Files

- `cosmo_host/priv/static/assets/js/app.js`
- `cosmo_host/priv/static/assets/js/phoenix.js`
