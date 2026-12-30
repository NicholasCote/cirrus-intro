// CIRRUS workshop `learn` page: a lesson on the left, the session's terminal
// on the right. Every URL is relative (OOD's /rnode/ proxy strips its prefix),
// and lessons are selected with the URL fragment -- #lesson=NAME[&at=ANCHOR] --
// so the page never moves below the root and relative URLs keep resolving.
"use strict";

const $ = (sel, el = document) => el.querySelector(sel);

// ---------------------------------------------------------------------------
// Terminal
// ---------------------------------------------------------------------------
const term = new Terminal({
  cursorBlink: true,
  scrollback: 5000,
  fontFamily: 'ui-monospace, SFMono-Regular, Menlo, Consolas, "DejaVu Sans Mono", monospace',
  fontSize: 14,
  // At 1.0 the underscore falls below the cell in common monospace fonts, and
  // $CIRRUS_WORKDIR reads as "$CIRRUS WORKDIR".
  lineHeight: 1.2,
  // NCAR navy, with the NCAR yellow cursor; matches --term-bg in app.css.
  theme: {
    background: "#011837",
    foreground: "#e6edf7",
    cursor: "#fdd509",
    cursorAccent: "#011837",
    selectionBackground: "rgba(66, 192, 255, 0.35)",
    blue: "#42c0ff",
    brightBlue: "#86d3fc",
    yellow: "#fdd509",
  },
});
const fit = new FitAddon.FitAddon();
term.loadAddon(fit);
// URLs in the output are links -- the kubectl device-code sign-in page above
// all, which otherwise has to be selected and copied out by hand.
term.loadAddon(new WebLinksAddon.WebLinksAddon((event, uri) => {
  event.preventDefault();
  window.open(uri, "_blank", "noopener");
}));
term.open($("#term"));

// Clipboard keys, the way a browser page expects them rather than a terminal:
//
//   Ctrl+C          copy the selection (never sent to the shell)
//   Ctrl+V          paste (as a bracketed paste, like the Run buttons)
//   Ctrl+Shift+C    interrupt: sends ^C, what Ctrl+C does in a terminal
//
// Cmd+C / Cmd+V on a Mac are the browser's own and are left alone.
term.attachCustomKeyEventHandler((e) => {
  if (e.type !== "keydown" || !e.ctrlKey || e.altKey || e.metaKey) return true;
  const key = e.key.toLowerCase();
  if (key === "c" && e.shiftKey) {
    e.preventDefault();            // Ctrl+Shift+C is also "inspect element"
    send({ type: "input", data: "\x03" });
    return false;
  }
  if (key === "c") {
    e.preventDefault();
    if (term.hasSelection()) {
      copyText(term.getSelection());
      flashStatus("copied");
    } else {
      flashStatus("nothing selected - Ctrl+Shift+C interrupts");
    }
    return false;
  }
  if (key === "v" && !e.shiftKey) {
    // Not handled here and not prevented: the browser fires its paste event
    // into xterm's textarea, and xterm pastes it (bracketed when the shell
    // asks). Returning false only stops xterm sending ^V.
    return false;
  }
  return true;
});

let ws = null;
let retry = 0;
const status = $("#status");

let statusText = "connecting\u2026";
let statusCls = "";
let flashTimer = null;

function setStatus(text, cls) {
  statusText = text;
  statusCls = cls || "";
  if (!flashTimer) {
    status.textContent = text;
    status.className = "status " + statusCls;
  }
}

// A short message in the status slot, then back to the connection state.
function flashStatus(text) {
  clearTimeout(flashTimer);
  status.textContent = text;
  status.className = "status note";
  flashTimer = setTimeout(() => {
    flashTimer = null;
    setStatus(statusText, statusCls);
  }, 1800);
}

function send(msg) {
  if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(msg));
}

function sendSize() {
  send({ type: "resize", rows: term.rows, cols: term.cols });
}

function connect() {
  const url = new URL("ws/term", location.href);
  url.protocol = location.protocol === "https:" ? "wss:" : "ws:";
  url.hash = "";
  ws = new WebSocket(url);
  ws.binaryType = "arraybuffer";
  ws.onopen = () => {
    retry = 0;
    setStatus("connected", "ok");
    // The server replays recent output on every attach; start from a clean
    // screen so a reconnect does not show it twice.
    term.reset();
    fitTerm();
    sendSize();
  };
  ws.onmessage = (ev) => {
    term.write(typeof ev.data === "string" ? ev.data : new Uint8Array(ev.data));
  };
  ws.onclose = () => {
    setStatus("disconnected - retrying", "down");
    const delay = Math.min(1000 * 2 ** retry++, 15000);
    setTimeout(connect, delay);
  };
}

term.onData((data) => send({ type: "input", data }));
term.onResize(sendSize);

function fitTerm() {
  try { fit.fit(); } catch (_) { /* pane not laid out yet */ }
}
new ResizeObserver(fitTerm).observe($(".term-pane"));

// Type a block into the terminal and press Enter. paste() wraps it in
// bracketed-paste markers when the shell asked for them (bash, zsh), so a
// multi-line block arrives as one edit and runs on the single Enter.
function runInTerminal(text) {
  term.paste(text.replace(/\s+$/, ""));
  send({ type: "input", data: "\r" });
  term.focus();
}

// ---------------------------------------------------------------------------
// Draggable split, side by side or stacked
// ---------------------------------------------------------------------------
// The layout and each layout's own split size are remembered per browser.
(() => {
  const gutter = $("#gutter");
  const split = $("#split");
  const button = $("#layout");
  const root = document.documentElement.style;
  const load = (k) => { try { return localStorage.getItem(k); } catch (_) { return null; } };
  const save = (k, v) => { try { localStorage.setItem(k, v); } catch (_) { /* storage unavailable */ } };
  const stacked = () => split.classList.contains("stacked");
  const sizeKey = () => (stacked() ? "cirrus-learn-split-stacked" : "cirrus-learn-split");

  function apply(isStacked) {
    split.classList.toggle("stacked", isStacked);
    gutter.setAttribute("aria-orientation", isStacked ? "horizontal" : "vertical");
    button.textContent = isStacked ? "Side by side" : "Stack panes";
    button.title = isStacked ? "Put the terminal beside the lesson" : "Put the terminal below the lesson";
    const saved = load(sizeKey());
    if (saved) root.setProperty("--split", saved);
    else root.removeProperty("--split");
  }

  apply(load("cirrus-learn-layout") === "stacked");
  button.addEventListener("click", () => {
    apply(!stacked());
    save("cirrus-learn-layout", stacked() ? "stacked" : "side");
    term.focus();
  });

  gutter.addEventListener("pointerdown", (e) => {
    gutter.setPointerCapture(e.pointerId);
    gutter.classList.add("drag");
  });
  gutter.addEventListener("pointermove", (e) => {
    if (!gutter.hasPointerCapture(e.pointerId)) return;
    const r = split.getBoundingClientRect();
    const frac = stacked() ? (e.clientY - r.top) / r.height : (e.clientX - r.left) / r.width;
    const pct = Math.max(20, Math.min(80, frac * 100));
    root.setProperty("--split", pct.toFixed(1) + "%");
  });
  gutter.addEventListener("pointerup", (e) => {
    gutter.releasePointerCapture(e.pointerId);
    gutter.classList.remove("drag");
    save(sizeKey(), getComputedStyle(document.documentElement).getPropertyValue("--split").trim());
  });
})();

// ---------------------------------------------------------------------------
// Lessons
// ---------------------------------------------------------------------------
let lessons = [];
let current = null;
const article = $("#lesson");
const picker = $("#picker");

function route() {
  const p = new URLSearchParams(location.hash.slice(1));
  return { lesson: p.get("lesson"), at: p.get("at") };
}

function go(name) {
  location.hash = "lesson=" + encodeURIComponent(name);
}

async function loadIndex() {
  const res = await fetch("api/lessons", { cache: "no-store" });
  const data = await res.json();
  lessons = data.lessons;
  picker.innerHTML = "";
  for (const l of lessons) {
    const opt = document.createElement("option");
    opt.value = l.name;
    opt.textContent = l.title || l.name;
    picker.append(opt);
  }
  if (!lessons.length) {
    article.innerHTML = '<p class="muted">No lessons found in this session\'s lesson directory.</p>';
  }
}

async function show() {
  const { lesson, at } = route();
  const name = lesson || (lessons[0] && lessons[0].name);
  if (!name) return;
  if (name !== current) {
    const res = await fetch("api/lesson?name=" + encodeURIComponent(name), { cache: "no-store" });
    if (!res.ok) {
      article.innerHTML = "";
      const p = document.createElement("p");
      p.className = "muted";
      p.textContent = `Lesson ${name} was not found.`;
      article.append(p);
      current = null;
      return;
    }
    const data = await res.json();
    // Sanitized on the server (nh3); decorated here.
    article.innerHTML = data.html;
    decorate(article);
    current = name;
    document.title = `${data.title} - CIRRUS Workshop`;
    article.scrollTop = 0;
  }
  const idx = lessons.findIndex((l) => l.name === name);
  picker.value = name;
  $("#prev").disabled = idx <= 0;
  $("#next").disabled = idx < 0 || idx >= lessons.length - 1;
  if (at) {
    const target = document.getElementById(at);
    if (target) target.scrollIntoView();
  }
}

function step(delta) {
  const idx = lessons.findIndex((l) => l.name === current);
  const next = lessons[idx + delta];
  if (next) go(next.name);
}

picker.addEventListener("change", () => go(picker.value));
$("#prev").addEventListener("click", () => step(-1));
$("#next").addEventListener("click", () => step(1));
window.addEventListener("hashchange", show);

// ---------------------------------------------------------------------------
// Decorations: Run / Copy on code blocks, Check on :::check placeholders
// ---------------------------------------------------------------------------
function button(label, cls, onClick) {
  const b = document.createElement("button");
  b.type = "button";
  b.textContent = label;
  b.className = cls;
  b.addEventListener("click", onClick);
  return b;
}

async function copyText(text, btn = null) {
  try {
    await navigator.clipboard.writeText(text);
  } catch (_) {
    // Clipboard API needs a secure context; fall back for plain http.
    const ta = document.createElement("textarea");
    ta.value = text;
    document.body.append(ta);
    ta.select();
    document.execCommand("copy");
    ta.remove();
    term.focus();
  }
  if (!btn) return;
  const old = btn.textContent;
  btn.textContent = "Copied";
  setTimeout(() => { btn.textContent = old; }, 1200);
}

function decorate(root) {
  for (const pre of root.querySelectorAll("pre.cirrus-code")) {
    const text = pre.textContent.replace(/\n$/, "");
    const runnable = pre.classList.contains("cirrus-run");
    const wrap = document.createElement("div");
    wrap.className = "codeblock" + (runnable ? "" : " norun");
    pre.replaceWith(wrap);
    const tools = document.createElement("div");
    tools.className = "tools";
    const lang = document.createElement("span");
    lang.className = "lang";
    lang.textContent = pre.dataset.lang || "";
    tools.append(lang);
    if (runnable) {
      tools.append(button("Run \u25B6", "run", () => runInTerminal(text)));
    } else if (pre.classList.contains("cirrus-nbonly")) {
      // A notebook's Python cell: it needs the kernel, not the shell.
      const hint = document.createElement("span");
      hint.className = "hint";
      hint.textContent = "run in JupyterLab";
      tools.append(hint);
    }
    tools.append(button("Copy", "copy secondary", (e) => copyText(text, e.currentTarget)));
    wrap.append(tools, pre);
  }
  for (const div of root.querySelectorAll("div.cirrus-check")) {
    setupCheck(div, div.dataset.lab);
  }
}

function setupCheck(div, lab) {
  div.className = "check";
  const head = document.createElement("div");
  head.className = "head";
  const badge = document.createElement("span");
  badge.className = "badge";
  const out = document.createElement("pre");
  out.className = "out";
  const btn = button(`Check lab ${lab}`, "run-check", () => runCheck(lab, div, btn, badge, out));
  head.append(btn, badge);
  div.append(head, out);
}

const EXIT_RE = /\n?__CIRRUS_CHECK_EXIT__=(\d+)\n?$/;

async function runCheck(lab, card, btn, badge, out) {
  btn.disabled = true;
  card.className = "check";
  badge.className = "badge running";
  badge.textContent = "running\u2026";
  out.innerHTML = "";
  let text = "";
  let rc = null;
  try {
    const res = await fetch("api/check?lab=" + encodeURIComponent(lab), { cache: "no-store" });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const reader = res.body.getReader();
    const dec = new TextDecoder();
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      text += dec.decode(value, { stream: true });
      // Streamed so a device-code sign-in prompt shows up while it waits.
      out.innerHTML = ansiToHtml(text.replace(EXIT_RE, ""));
      out.scrollTop = out.scrollHeight;
    }
    const m = text.match(EXIT_RE);
    if (m) rc = Number(m[1]);
    out.innerHTML = ansiToHtml(text.replace(EXIT_RE, ""));
  } catch (err) {
    out.textContent = text + `\n[check could not run: ${err.message}]`;
  }
  btn.disabled = false;
  card.className = "check " + (rc === 0 ? "pass" : "fail");
  if (rc === 0) {
    badge.className = "badge pass";
    badge.textContent = "\u2714 passed";
  } else {
    badge.className = "badge fail";
    badge.textContent = rc === null ? "\u2716 did not finish" : "\u2716 failed";
  }
}

// cirrus-check colours PASS and FAIL with SGR codes; keep those, drop the rest.
function ansiToHtml(s) {
  const esc = (t) => t.replace(/[&<>]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" }[c]));
  const COLORS = { 31: "ansi-red", 32: "ansi-green", 33: "ansi-yellow", 91: "ansi-red", 92: "ansi-green", 93: "ansi-yellow" };
  let html = "";
  let open = 0;
  const parts = s.replace(/\r(?!\n)/g, "").split(/\x1b\[([0-9;]*)m/);
  for (let i = 0; i < parts.length; i++) {
    if (i % 2 === 0) {
      html += esc(parts[i].replace(/\x1b\[[0-9;?]*[A-Za-z]/g, ""));
      continue;
    }
    for (const code of (parts[i] || "0").split(";").map(Number)) {
      if (code === 0) {
        html += "</span>".repeat(open);
        open = 0;
      } else if (COLORS[code] || code === 1) {
        html += `<span class="${COLORS[code] || "ansi-bold"}">`;
        open++;
      }
    }
  }
  return html + "</span>".repeat(open);
}

// ---------------------------------------------------------------------------
(async () => {
  fitTerm();
  connect();
  try {
    await loadIndex();
    await show();
  } catch (err) {
    article.textContent = `Could not load the lessons: ${err.message}`;
  }
})();
