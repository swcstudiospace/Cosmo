// Omega Prime console client (Wave 6).
//
// This tree was generated --no-assets: there is no bundler. The
// Phoenix and LiveView client builds are vendored beside this file
// (phoenix.js and phoenix_live_view.js, copied verbatim from the
// deps' priv/static builds — the arrangement the Phoenix
// generator's own stub prescribes), and this file wires the
// LiveSocket to them.

// Handle flash close
document.querySelectorAll("[role=alert][data-flash]").forEach((el) => {
  el.addEventListener("click", () => {
    el.setAttribute("hidden", "");
  });
});

// LiveView: the console pages are LiveViews over the host's live
// surfaces; steering forms and probes travel this socket and are
// executed by the harness server-side — the client holds no state
// and no authority of its own.
const csrfToken = document
  .querySelector("meta[name='csrf-token']")
  .getAttribute("content");

const liveSocket = new LiveView.LiveSocket("/live", Phoenix.Socket, {
  longPollFallbackMs: 2500,
  params: { _csrf_token: csrfToken },
  hooks: window.CosmoHooks || {},
});

liveSocket.connect();
window.liveSocket = liveSocket;
