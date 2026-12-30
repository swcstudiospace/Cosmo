// Cosmo Chat LiveView hooks. A plain script (no bundler): loaded with `defer`
// before app.js, which hands window.CosmoHooks to the LiveSocket.
(() => {
  "use strict";

  const SIDEBAR_KEY = "cc:sidebar";
  const THEME_KEY = "cc:theme";
  const NARROW = "(max-width: 800px)";
  const PIN_DISTANCE = 80;

  const root = document.documentElement;

  // phoenix_html.js is not loaded, so `data-confirm` is handled here. LiveView
  // listens on window in the bubble phase; capturing on document runs first.
  document.addEventListener(
    "click",
    (event) => {
      const source = event.target.closest("[data-confirm]");
      if (source && !window.confirm(source.getAttribute("data-confirm"))) {
        event.preventDefault();
        event.stopImmediatePropagation();
      }
    },
    true,
  );

  // Storage can be unavailable (privacy mode); preferences then last one page.
  const load = (key) => {
    try {
      return localStorage.getItem(key);
    } catch {
      return null;
    }
  };

  const save = (key, value) => {
    try {
      if (value === null) localStorage.removeItem(key);
      else localStorage.setItem(key, value);
    } catch {
      // not persisted
    }
  };

  const setAttr = (name, value) => {
    if (value === null) root.removeAttribute(name);
    else root.setAttribute(name, value);
  };

  const savedSidebar = () => (load(SIDEBAR_KEY) === "collapsed" ? "collapsed" : null);

  const toggleSidebar = () => {
    const current = root.getAttribute("data-cc-sidebar");
    if (window.matchMedia(NARROW).matches) {
      // The overlay is transient: only the wide-screen choice is persisted.
      setAttr("data-cc-sidebar", current === "open" ? savedSidebar() : "open");
    } else {
      const next = current === "collapsed" ? null : "collapsed";
      setAttr("data-cc-sidebar", next);
      save(SIDEBAR_KEY, next);
    }
  };

  const syncSidebarToggles = () => {
    const state = root.getAttribute("data-cc-sidebar");
    const expanded = window.matchMedia(NARROW).matches ? state === "open" : state !== "collapsed";
    document.querySelectorAll("[data-cc-toggle-sidebar]").forEach((button) => {
      button.setAttribute("aria-expanded", String(expanded));
    });
  };

  const closeMenus = (keep) => {
    document.querySelectorAll("details.cc-menu[open]").forEach((menu) => {
      if (menu !== keep) menu.open = false;
    });
  };

  const cycleTheme = () => {
    const current = root.getAttribute("data-theme");
    const next = current === null ? "light" : current === "light" ? "dark" : null;
    setAttr("data-theme", next);
    save(THEME_KEY, next);
  };

  // Terminal controls and bidi overrides are hard to see on screen, yet pasted
  // into a shell they can end bracketed paste and run a command.
  const UNSAFE_TO_PASTE = /[^\P{Cc}\t\n]|\p{Bidi_Control}/gu;

  const copyCode = async (button) => {
    const code = button.closest(".cc-code")?.querySelector("code");
    if (!code) return;
    let label = "Copied";
    try {
      await navigator.clipboard.writeText(code.textContent.replace(UNSAFE_TO_PASTE, ""));
    } catch {
      // no clipboard outside secure contexts, or permission denied
      label = "Copy failed";
    }
    button.textContent = label;
    setTimeout(() => {
      button.textContent = "Copy";
    }, 1500);
  };

  const CcShell = {
    mounted() {
      setAttr("data-cc-sidebar", savedSidebar());
      const theme = load(THEME_KEY);
      setAttr("data-theme", theme === "light" || theme === "dark" ? theme : null);

      this.onClick = (event) => {
        const target = event.target;
        // Any click closes the row menus, except the one opening or closing one.
        closeMenus(target.closest("summary")?.closest("details.cc-menu"));

        const flash = target.closest("[data-flash]");
        if (flash) {
          const key = flash.id.replace("flash-", "");
          if (key === "info" || key === "error") this.pushEvent("lv:clear-flash", { key });
          else flash.hidden = true;
          return;
        }

        if (target.closest("[data-cc-toggle-sidebar]")) {
          toggleSidebar();
          return syncSidebarToggles();
        }
        if (target.closest("[data-cc-theme]")) return cycleTheme();
        const copy = target.closest("[data-cc-copy]");
        if (copy) return copyCode(copy);

        // Narrow screens: a tap outside the overlay, or following a link in it, closes it.
        if (
          root.getAttribute("data-cc-sidebar") === "open" &&
          (!target.closest(".cc-sidebar") || target.closest("a.cc-chat-link, a.cc-nav-item"))
        ) {
          setAttr("data-cc-sidebar", savedSidebar());
          syncSidebarToggles();
        }
      };

      this.onKeyDown = (event) => {
        const mod = event.metaKey || event.ctrlKey;
        if (mod && !event.shiftKey && !event.altKey) {
          const key = event.key.toLowerCase();
          if (key === "n") {
            const newChat = document.querySelector("[data-cc-new-chat]");
            if (newChat) {
              event.preventDefault();
              newChat.click();
              return;
            }
          }
          if (key === "k") {
            const search = document.querySelector('#cc-search input[name="q"]');
            if (search) {
              event.preventDefault();
              search.focus();
              search.select();
              return;
            }
          }
        }
        // The composer marks an Escape it used to hide a menu.
        if (event.key !== "Escape" || event.defaultPrevented) return;
        const menu = document.querySelector("details.cc-menu[open]");
        if (menu) {
          if (menu.contains(document.activeElement)) menu.querySelector("summary").focus();
          closeMenus();
        } else if (root.getAttribute("data-cc-sidebar") === "open") {
          setAttr("data-cc-sidebar", savedSidebar());
          syncSidebarToggles();
        }
      };

      // A menu on a bottom row would be clipped by the scrolling chat list.
      // `toggle` does not bubble, hence the capture phase.
      this.onToggle = (event) => {
        if (event.target.matches("details.cc-menu[open]")) {
          event.target.querySelector(".cc-menu-list").scrollIntoView({ block: "nearest" });
        }
      };

      this.narrow = window.matchMedia(NARROW);
      this.narrow.addEventListener("change", syncSidebarToggles);
      this.el.addEventListener("click", this.onClick);
      this.el.addEventListener("toggle", this.onToggle, true);
      document.addEventListener("keydown", this.onKeyDown);
      syncSidebarToggles();
    },

    // A patch drops the client-side aria-expanded.
    updated() {
      syncSidebarToggles();
    },

    destroyed() {
      this.narrow.removeEventListener("change", syncSidebarToggles);
      this.el.removeEventListener("click", this.onClick);
      this.el.removeEventListener("toggle", this.onToggle, true);
      document.removeEventListener("keydown", this.onKeyDown);
    },
  };

  const CcScroll = {
    mounted() {
      this.pinned = true;
      this.path = location.pathname;

      this.onScroll = () => {
        const { scrollHeight, scrollTop, clientHeight } = this.el;
        this.pinned = scrollHeight - scrollTop - clientHeight <= PIN_DISTANCE;
      };
      this.el.addEventListener("scroll", this.onScroll, { passive: true });

      // Stream inserts and streamed text change descendants, not the hooked
      // element itself, so follow the subtree.
      this.observer = new MutationObserver(() => this.follow());
      this.observer.observe(this.el, { childList: true, characterData: true, subtree: true });
      // A growing composer or an opening keyboard shrinks the transcript
      // without mutating it.
      this.resizer = new ResizeObserver(() => this.follow());
      this.resizer.observe(this.el);
      this.follow();
    },

    updated() {
      this.follow();
    },

    destroyed() {
      this.resizer.disconnect();
      this.observer.disconnect();
      this.el.removeEventListener("scroll", this.onScroll);
    },

    follow() {
      // A patch to another chat reuses this element: start at its latest message.
      if (this.path !== location.pathname) {
        this.path = location.pathname;
        this.pinned = true;
      }
      if (this.pinned) this.el.scrollTop = this.el.scrollHeight;
    },
  };

  const CcComposer = {
    mounted() {
      this.selected = 0;
      this.dismissed = false;
      this.mention = null;
      this.mentionQuery = null;
      this.mentionSelected = 0;
      this.mentionDismissed = false;
      this.mentionTimer = null;
      const wrap = this.el.closest(".cc-composer-wrap") || this.el;

      this.onInput = (event) => {
        if (event.target !== this.input()) return;
        this.selected = 0;
        this.dismissed = false;
        this.resize();
        this.checkMention();
        this.paintMenu();
      };

      this.onKeyDown = (event) => {
        if (event.target !== this.input() || event.isComposing || event.keyCode === 229) return;
        // Leave browser and OS shortcuts alone; Ctrl/Cmd+Enter still sends.
        if ((event.ctrlKey || event.metaKey || event.altKey) && event.key !== "Enter") return;

        const mentionItems = this.mentionOptions();
        const items = this.menuItems();
        const activeItems = mentionItems.length > 0 ? mentionItems : items;

        if (activeItems.length > 0) {
          const kind = mentionItems.length > 0 ? "mention" : "slash";
          if (this.menuKey(event, activeItems, kind)) {
            event.preventDefault();
            return;
          }
          // While either menu is open, Enter must not submit the form.
          if (event.key === "Enter" && !event.shiftKey) {
            event.preventDefault();
            return;
          }
        }

        const menuOpen = mentionItems.length > 0 || items.length > 0;

        if (event.key === "Enter" && !event.shiftKey) {
          // Touch keyboards have no Shift+Enter: Enter is a newline and the
          // send button sends.
          if (
            !(event.ctrlKey || event.metaKey) &&
            window.matchMedia("(pointer: coarse)").matches &&
            this.el.querySelector("button.cc-send[type=submit]")
          ) {
            return;
          }
          event.preventDefault();
          if (!this.el.querySelector("button.cc-send[type=submit]:disabled")) {
            this.el.requestSubmit();
          }
        } else if (event.key === "Tab" && event.shiftKey && !menuOpen) {
          const toggle = wrap.querySelector("[data-cc-mode-toggle]");
          if (toggle) {
            event.preventDefault();
            toggle.click();
          }
        } else if (event.key === "Escape" && !menuOpen) {
          event.target.blur();
        }
      };

      // Slash items live in the form, suggestion pills outside the composer
      // wrap, so delegate on the main column.
      this.onClick = (event) => {
        const mention = event.target.closest("[data-cc-path]");
        if (mention && this.el.contains(mention)) {
          this.acceptMention(mention.getAttribute("data-cc-path"));
          return;
        }
        const focusTarget = event.target.closest("[data-cc-focus-composer]");
        if (focusTarget) {
          const input = this.input();
          if (input && !input.disabled) input.focus();
        }
        const source = event.target.closest("[data-cc-command]");
        if (source) this.accept(source.getAttribute("data-cc-command"));
      };

      this.el.addEventListener("input", this.onInput);
      this.el.addEventListener("keydown", this.onKeyDown);
      this.scope = this.el.closest(".cc-main") || wrap;
      this.scope.addEventListener("click", this.onClick);

      this.handleEvent("composer:reset", () => this.replace(""));
      this.handleEvent("composer:set", ({ content }) => this.replace(content));
      this.handleEvent("mention:results", ({ query, items }) => this.showMention(query, items));

      this.resize();
      this.paintMenu();
    },

    // A patch drops the client-side height, `hidden` and selection: restore them.
    updated() {
      this.resize();
      this.paintMenu();
    },

    destroyed() {
      window.clearTimeout(this.mentionTimer);
      this.el.removeEventListener("input", this.onInput);
      this.el.removeEventListener("keydown", this.onKeyDown);
      this.scope.removeEventListener("click", this.onClick);
    },

    input() {
      return this.el.querySelector("#cc-input");
    },

    // The options of the open slash menu; empty when closed or dismissed.
    menuItems() {
      if (this.dismissed) return [];
      return Array.from(this.el.querySelectorAll("#cc-slash [data-cc-command]"));
    },

    // The options of the open @ mention menu; empty when closed or dismissed.
    mentionOptions() {
      const menu = this.el.querySelector("#cc-mention");
      if (!menu || menu.hidden || this.mentionDismissed) return [];
      return Array.from(menu.querySelectorAll("[data-cc-path]"));
    },

    menuKey(event, items, kind) {
      const isMention = kind === "mention";
      const selected = isMention ? this.mentionSelected : this.selected;
      const current = Math.min(selected, items.length - 1);
      switch (event.key) {
        case "ArrowDown":
        case "ArrowUp": {
          const step = event.key === "ArrowDown" ? 1 : items.length - 1;
          const next = (current + step) % items.length;
          if (isMention) this.mentionSelected = next;
          else this.selected = next;
          this.paintMenu();
          items[next].scrollIntoView({ block: "nearest" });
          return true;
        }
        case "Enter":
        case "Tab":
          if (event.shiftKey) return false;
          if (isMention) {
            this.acceptMention(items[current].getAttribute("data-cc-path"));
            return true;
          }
          if (!this.matchesDraft(items[current])) return false;
          this.accept(items[current].getAttribute("data-cc-command"));
          return true;
        case "Escape":
          if (isMention) {
            this.hideMention();
            this.mention = null;
            this.mentionQuery = null;
          } else {
            this.dismissed = true;
          }
          this.paintMenu();
          return true;
        default:
          return false;
      }
    },

    // The menu is server-rendered and can lag behind the typing: only accept an
    // option that still matches what is in the textarea.
    matchesDraft(item) {
      const draft = this.input().value;
      if (!/^\/\S*$/.test(draft)) return false;
      const token = item.getAttribute("data-cc-command").slice(1).toLowerCase();
      return token.includes(draft.slice(1).toLowerCase());
    },

    paintMenu() {
      const input = this.input();
      let active = null;

      const menu = this.el.querySelector("#cc-slash");
      if (menu) {
        menu.hidden = this.dismissed;
        const items = menu.querySelectorAll("[data-cc-command]");
        const selected = Math.min(this.selected, items.length - 1);
        items.forEach((item, index) => {
          item.setAttribute("aria-selected", String(index === selected));
        });
        if (!this.dismissed && items[selected]) active = items[selected].id;
      }

      const mention = this.el.querySelector("#cc-mention");
      if (mention) {
        const items = mention.querySelectorAll("[data-cc-path]");
        const visible = !mention.hidden && !this.mentionDismissed && items.length > 0;
        if (!visible) mention.hidden = true;
        const selected = Math.min(this.mentionSelected, items.length - 1);
        items.forEach((item, index) => {
          item.setAttribute("aria-selected", String(index === selected));
        });
        if (visible && items[selected]) active = items[selected].id;
      }

      if (active) input?.setAttribute("aria-activedescendant", active);
      else input?.removeAttribute("aria-activedescendant");
    },

    accept(command) {
      const input = this.input();
      if (!input || input.disabled) return;
      input.value = command;
      input.dispatchEvent(new Event("input", { bubbles: true }));
      // Stay closed until the next keystroke, so a second Enter sends rather
      // than re-accepting while the server's reply is still in flight.
      this.dismissed = true;
      this.paintMenu();
      input.focus();
    },

    // The `@` token being completed, from the text before the caret.
    currentMention() {
      const input = this.input();
      if (!input) return null;
      const caret = input.selectionStart ?? input.value.length;
      const before = input.value.slice(0, caret);
      const match = before.match(/(?:^|\s)@([^\s@]*)$/);
      if (!match) return null;
      const query = match[1];
      return { query, start: before.length - query.length - 1, end: caret };
    },

    checkMention() {
      const input = this.input();
      if (!input) return;
      const menu = this.el.querySelector("#cc-mention");
      const match = this.currentMention();

      if (!match) {
        this.mention = null;
        this.mentionQuery = null;
        window.clearTimeout(this.mentionTimer);
        if (menu) menu.hidden = true;
        this.paintMenu();
        return;
      }

      const query = match.query;
      this.mention = match;
      this.mentionDismissed = false;

      if (this.mentionQuery !== query) {
        this.mentionQuery = query;
        this.mentionSelected = 0;
        if (menu) menu.hidden = true;
        window.clearTimeout(this.mentionTimer);
        this.mentionTimer = window.setTimeout(() => {
          if (!this.mention || this.mention.query !== query) return;
          this.pushEvent("mention", { query });
        }, 120);
      }
      this.paintMenu();
    },

    showMention(query, items) {
      const menu = this.el.querySelector("#cc-mention");
      if (!menu) return;
      const current = this.currentMention();
      if (!current || current.query !== query) {
        menu.hidden = true;
        this.paintMenu();
        return;
      }

      const list = Array.isArray(items) ? items : [];
      if (list.length === 0) {
        menu.replaceChildren();
        menu.hidden = true;
        this.paintMenu();
        return;
      }

      this.mention = current;
      this.mentionQuery = query;
      this.mentionDismissed = false;
      this.mentionSelected = 0;
      menu.replaceChildren();

      list.forEach((item, index) => {
        const path = typeof item === "string" ? item : item?.path;
        if (typeof path !== "string" || path === "") return;
        const button = document.createElement("button");
        button.type = "button";
        button.id = `cc-mention-${index}`;
        button.className = "cc-slash-item";
        button.setAttribute("role", "option");
        button.setAttribute("data-cc-path", path);
        button.setAttribute("aria-selected", String(index === 0));
        const name = document.createElement("span");
        name.className = "cc-slash-name";
        name.textContent = "@" + path;
        const source = document.createElement("span");
        source.className = "cc-slash-source";
        source.textContent = "file";
        button.append(name, source);
        menu.append(button);
      });

      if (menu.childElementCount === 0) {
        menu.hidden = true;
        this.paintMenu();
        return;
      }

      menu.hidden = false;
      this.paintMenu();
      menu.querySelector("[data-cc-path]")?.scrollIntoView({ block: "nearest" });
    },

    hideMention() {
      const menu = this.el.querySelector("#cc-mention");
      if (menu) menu.hidden = true;
      this.mentionDismissed = true;
    },

    acceptMention(path) {
      const input = this.input();
      if (!input || input.disabled || typeof path !== "string" || path === "") return;
      const current = this.currentMention();
      window.clearTimeout(this.mentionTimer);
      if (!current) {
        this.hideMention();
        this.paintMenu();
        return;
      }
      const caret = current.end;
      input.value =
        input.value.slice(0, current.start) + "@" + path + " " + input.value.slice(caret);
      const next = current.start + path.length + 2;
      input.setSelectionRange(next, next);
      this.mention = null;
      this.mentionQuery = null;
      this.hideMention();
      this.paintMenu();
      input.dispatchEvent(new Event("input", { bubbles: true }));
      input.focus();
    },

    replace(content) {
      const input = this.input();
      if (!input) return;
      input.value = content;
      this.selected = 0;
      this.dismissed = false;
      this.mention = null;
      this.mentionQuery = null;
      const menu = this.el.querySelector("#cc-mention");
      if (menu) menu.hidden = true;
      this.resize();
      this.paintMenu();
    },

    resize() {
      const input = this.input();
      if (!input) return;
      // CSSOM writes are allowed by the CSP (unlike style attributes in markup).
      input.style.height = "auto";
      if (input.value !== "") input.style.height = `${input.scrollHeight}px`;
    },
  };

  // Running tool cards (and cards receiving live stream text) open themselves so
  // the output is visible as it arrives; once opened they stay open.
  const CcTool = {
    mounted() {
      this.maybeOpen();
    },

    updated() {
      this.maybeOpen();
    },

    maybeOpen() {
      if (this.el.dataset.ccAutoopen === "true" && !this.el.open) this.el.open = true;
    },
  };

  window.CosmoHooks = { CcShell, CcScroll, CcComposer, CcTool };
})();
