/*
 * cpu11 panel WebUI: LEDs and keys of a board over the WebSocket of `cpu11_panel.py serve`.
 *
 * The first part (PanelLogic) has no DOM code, tools/test_panel_web.py runs it in an embedded JavaScript
 * engine. The second part is the DOM glue and runs only in a browser.
 *
 * Messages (see tools/panel_server.py):
 *   server: {"type": "state", "link", "info": {board, cpu, pll_mhz, leds, keys, memory, memory_clock_mhz, cache, memory_bytes, window_bytes}, "stats": null | {hits, misses, evictions, slow, lat_max}, "leds": [0|1|null],
 *            "keys": [0|1|null], "virtual": [bool], "labels": {}}      {"type": "error", "message"}
 *   client: {"cmd": "press"|"release", "key": n, "momentary": bool}    {"cmd": "release"}  {"cmd": "refresh"}
 */
"use strict";

const PanelLogic = (function () {
  const COLORS = ["green", "red", "yellow", "blue", "orange", "white"];

  /** Name of the layout file of a board, null if the name is not usable. */
  function boardUrl(info) {
    if (!info || typeof info.board !== "string" || !/^[a-z0-9_-]+$/.test(info.board)) return null;
    return "boards/" + info.board + ".json";
  }

  /** Layout with an entry for every LED and key of the board: the board file, then the labels of the server, then defaults. */
  function mergeLayout(info, boardFile, labels) {
    const nLeds = (info && info.leds) || 0, nKeys = (info && info.keys) || 0;
    const bf = boardFile || {}, lb = labels || {};
    const leds = [], keys = [];
    for (let i = 0; i < nLeds; i++) {
      const b = (bf.leds && bf.leds[i]) || {};
      const l = lb.leds && lb.leds[String(i)];
      leds.push({
        name: (typeof l === "string" ? l : l && l.name) || b.name || "LED" + i,
        color: COLORS.includes(b.color) ? b.color : "green",
        title: b.title || "",
      });
    }
    for (let i = 0; i < nKeys; i++) {
      const b = (bf.keys && bf.keys[i]) || {};
      const l = lb.keys && lb.keys[String(i)];
      const lo = typeof l === "string" ? {name: l} : (l || {});
      const kind = lo.kind || b.kind;
      keys.push({
        name: lo.name || b.name || "KEY" + i,
        kind: kind === "slide" ? "slide" : "push",
        title: b.title || "",
        warn: b.warn || "",
      });
    }
    return {name: bf.name || (info && info.board) || "board", leds, keys};
  }

  /** Display order: the highest number first, as the CLI and most boards print them (unless the file says otherwise). */
  function displayOrder(count, lsbFirst) {
    const idx = [];
    for (let i = 0; i < count; i++) idx.push(i);
    return lsbFirst ? idx : idx.reverse();
  }

  /** State of one key for the display. forced: the key is 1 although the server does not hold it (a physical key or switch). */
  function keyView(state, i) {
    const on = !!(state.keys && state.keys[i] === 1);
    const held = !!(state.virtual && state.virtual[i]);
    const known = !!(state.keys && (state.keys[i] === 0 || state.keys[i] === 1));
    return {on, held, known, forced: on && !held};
  }

  function ledView(state, i) {
    const v = state.leds && state.leds[i];
    return v === 1 ? "on" : (v === 0 ? "off" : "unknown");
  }

  /** The message for a user action. A push button is momentary: the server releases it if the browser goes away. */
  function command(action, key, kind) {
    if (action === "releaseAll") return {cmd: "release"};
    const msg = {cmd: action, key: key};
    if (action === "press" && kind === "push") msg.momentary = true;
    return msg;
  }

  /** Text and level (success/warning/danger/secondary) of the connection badge. */
  function linkStatus(wsOpen, state) {
    if (!wsOpen) return {text: "server disconnected", level: "danger"};
    if (!state) return {text: "waiting for the panel", level: "secondary"};
    if (!state.link) return {text: "board not answering", level: "warning"};
    return {text: "connected", level: "success"};
  }

  /** The line about the cache counters, null if the board does not report them: "cache: 97.0 % hits, longest access 570 ns, 0 slow". */
  function statsLine(stats) {
    if (!stats) return null;
    const total = stats.hits + stats.misses;
    const rate = total ? (100 * stats.hits / total).toFixed(1) + " %" : "-";
    return "cache: " + rate + " hits (" + stats.hits + " of " + total + "), " + stats.evictions + " write-backs, longest access " +
      stats.lat_max * 10 + " ns, " + stats.slow + " slow";
  }

  /** 16384 -> "16 KB", 268435456 -> "256 MB" (powers of two). */
  function sizeText(bytes) {
    const units = ["B", "KB", "MB", "GB", "TB"];
    let v = bytes, i = 0;
    while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
    return Math.round(v * 10) / 10 + " " + units[i];
  }

  function infoBadges(info) {
    const out = [];
    if (!info) return out;
    if (info.board) out.push(info.board);
    if (info.cpu) out.push("CPU " + info.cpu);
    if (info.pll_mhz) out.push(info.pll_mhz + " MHz");
    if (info.memory && info.memory_bytes) {
      let m = info.memory + " " + sizeText(info.memory_bytes);
      if (info.window_bytes && info.window_bytes !== info.memory_bytes) m += ", window " + sizeText(info.window_bytes);
      if (info.memory_clock_mhz) m += ", " + info.memory_clock_mhz + " MHz";
      out.push(m);
    }
    if (info.cache) out.push("cache " + info.cache);
    return out;
  }

  return {boardUrl, mergeLayout, displayOrder, keyView, ledView, command, linkStatus, infoBadges, sizeText, statsLine};
})();

if (typeof document !== "undefined") {
  (function () {
    const $ = (id) => document.getElementById(id);
    let ws = null, wsOpen = false, state = null, layout = null, layoutFor = null, retry = 500;
    const held = new Set();                                  // keys this page holds down (push buttons)
    let ledEls = [], keyEls = [];

    function send(msg) { if (ws && wsOpen) ws.send(JSON.stringify(msg)); }

    function setStatus() {
      const s = PanelLogic.linkStatus(wsOpen, state);
      const el = $("link-badge");
      el.className = "badge text-bg-" + s.level;
      el.textContent = s.text;
      const sl = $("stats-line"), text = PanelLogic.statsLine(state && state.stats);
      sl.textContent = text || "";
      sl.classList.toggle("d-none", !text);
      $("info-badges").replaceChildren(...PanelLogic.infoBadges(state && state.info).map((t) => {
        const b = document.createElement("span");
        b.className = "badge text-bg-secondary me-1";
        b.textContent = t;
        return b;
      }));
    }

    function showError(text) {
      const a = $("alert");
      a.textContent = text;
      a.classList.remove("d-none");
      clearTimeout(showError.t);
      showError.t = setTimeout(() => a.classList.add("d-none"), 6000);
    }

    async function loadLayout(info, labels) {
      let file = null;
      const url = PanelLogic.boardUrl(info);
      if (url) {
        try {
          const r = await fetch(url);
          if (r.ok) file = await r.json();
        } catch (e) { /* no file: the generic layout */ }
      }
      layout = PanelLogic.mergeLayout(info, file, labels);
      buildPanel(file && file.lsbFirst);
    }

    function buildPanel(lsbFirst) {
      $("board-name").textContent = layout.name;
      const leds = $("leds"), keys = $("keys");
      leds.replaceChildren();
      keys.replaceChildren();
      ledEls = []; keyEls = [];
      for (const i of PanelLogic.displayOrder(layout.leds.length, lsbFirst)) {
        const d = layout.leds[i];
        const w = document.createElement("div");
        w.className = "text-center led-cell";
        w.innerHTML = '<div class="led led-' + d.color + '"></div><div class="small text-body-secondary"></div>';
        w.lastChild.textContent = d.name;
        w.title = d.title || d.name;
        leds.appendChild(w);
        ledEls[i] = w.firstChild;
      }
      for (const i of PanelLogic.displayOrder(layout.keys.length, lsbFirst)) {
        const d = layout.keys[i];
        const w = document.createElement("div");
        w.className = "key-cell text-center";
        keys.appendChild(w);
        if (d.kind === "slide") {
          const f = document.createElement("div");
          f.className = "form-check form-switch d-flex flex-column align-items-center p-0";
          const inp = document.createElement("input");
          inp.type = "checkbox";
          inp.className = "form-check-input key-switch m-0";
          inp.setAttribute("role", "switch");
          inp.id = "key" + i;
          const lab = document.createElement("label");
          lab.className = "small mt-1";
          lab.htmlFor = inp.id;
          lab.textContent = d.name;
          inp.addEventListener("change", () => send(PanelLogic.command(inp.checked ? "press" : "release", i, "slide")));
          f.append(inp, lab);
          w.appendChild(f);
          w.title = d.title || d.name;
          keyEls[i] = {kind: "slide", el: inp, cell: w};
        } else {
          const b = document.createElement("button");
          b.type = "button";
          b.className = "btn btn-outline-primary key-button" + (d.warn ? " border-danger" : "");
          b.textContent = d.name;
          b.title = (d.title || d.name) + (d.warn ? " (" + d.warn + ")" : "");
          const down = (ev) => { if (!held.has(i)) { held.add(i); send(PanelLogic.command("press", i, "push")); } };
          const up = () => { if (held.delete(i)) send(PanelLogic.command("release", i, "push")); };
          b.addEventListener("pointerdown", (ev) => { b.setPointerCapture(ev.pointerId); down(ev); ev.preventDefault(); });
          for (const t of ["pointerup", "pointercancel", "lostpointercapture"]) b.addEventListener(t, up);
          b.addEventListener("keydown", (ev) => { if ((ev.key === " " || ev.key === "Enter") && !ev.repeat) { down(ev); ev.preventDefault(); } });
          b.addEventListener("keyup", (ev) => { if (ev.key === " " || ev.key === "Enter") up(); });
          w.appendChild(b);
          keyEls[i] = {kind: "push", el: b, cell: w};
        }
      }
    }

    function render() {
      if (!state || !layout) return;
      layout.leds.forEach((d, i) => {
        const v = PanelLogic.ledView(state, i);
        ledEls[i].classList.toggle("on", v === "on");
        ledEls[i].classList.toggle("unknown", v === "unknown");
      });
      layout.keys.forEach((d, i) => {
        const v = PanelLogic.keyView(state, i), e = keyEls[i];
        if (e.kind === "slide") {
          e.el.checked = v.on;
          e.el.classList.toggle("forced", v.forced);
        } else {
          e.el.classList.toggle("active", v.on);
          e.el.classList.toggle("forced", v.forced && !held.has(i));
        }
        e.cell.classList.toggle("key-forced", v.forced);
        if (v.forced) e.cell.dataset.note = "pressed on the board"; else delete e.cell.dataset.note;
      });
    }

    function onState(msg) {
      state = msg;
      setStatus();
      const key = JSON.stringify([msg.info, msg.labels]);
      if (key !== layoutFor && msg.info && msg.info.leds !== null && msg.info.keys !== null) {
        layoutFor = key;
        loadLayout(msg.info, msg.labels).then(render);
      } else {
        render();
      }
    }

    function connect() {
      ws = new WebSocket((location.protocol === "https:" ? "wss://" : "ws://") + location.host + "/ws");
      ws.onopen = () => { wsOpen = true; retry = 500; setStatus(); };
      ws.onmessage = (e) => {
        const msg = JSON.parse(e.data);
        if (msg.type === "state") onState(msg);
        else if (msg.type === "error") showError(msg.message);
      };
      ws.onclose = () => {
        wsOpen = false; held.clear(); setStatus();
        setTimeout(connect, retry);
        retry = Math.min(retry * 2, 5000);
      };
    }

    function releaseHeld() { for (const k of Array.from(held)) { held.delete(k); send(PanelLogic.command("release", k, "push")); } }
    window.addEventListener("blur", releaseHeld);
    window.addEventListener("pagehide", releaseHeld);
    document.addEventListener("visibilitychange", () => { if (document.hidden) releaseHeld(); });

    // theme: auto, light, dark
    const themes = ["auto", "light", "dark"];
    function applyTheme(t) {
      const dark = t === "dark" || (t === "auto" && window.matchMedia("(prefers-color-scheme: dark)").matches);
      document.documentElement.setAttribute("data-bs-theme", dark ? "dark" : "light");
      $("theme-btn").textContent = "theme: " + t;
    }
    let theme = "auto";
    try { theme = localStorage.getItem("panel-theme") || "auto"; } catch (e) { /* storage not available */ }
    applyTheme(theme);
    $("theme-btn").addEventListener("click", () => {
      theme = themes[(themes.indexOf(theme) + 1) % themes.length];
      try { localStorage.setItem("panel-theme", theme); } catch (e) { /* ignore */ }
      applyTheme(theme);
    });
    $("release-all").addEventListener("click", () => send(PanelLogic.command("releaseAll")));
    setStatus();
    connect();
  })();
}

if (typeof module !== "undefined") module.exports = PanelLogic;
