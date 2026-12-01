// The browser around the showcase: fitting 240 by 64 cells to the window, the hash and clicks.

const COLUMNS = 240;
const ROWS = 64;

// Cells are twice as tall as wide so two half blocks make square pixels.
// The font size is chosen so the whole screen fits the window.
function fit() {
  const probe = document.createElement("span");
  probe.style = "position:absolute;visibility:hidden;white-space:pre;font-size:100px;font-family:var(--mono)";
  probe.textContent = "x".repeat(100);
  document.body.appendChild(probe);
  const ratio = probe.getBoundingClientRect().width / 100 / 100;
  probe.remove();
  const host = document.querySelector("#app");
  const width = (host && host.clientWidth) || window.innerWidth;
  const height = (host && host.clientHeight) || window.innerHeight;
  const cell = Math.max(3, Math.min(width / COLUMNS, height / (ROWS * 2)));
  const root = document.documentElement.style;
  root.setProperty("--font", cell / ratio + "px");
  root.setProperty("--cell-w", cell + "px");
  root.setProperty("--cell-h", cell * 2 + "px");
}

export function watch_size() {
  fit();
  new ResizeObserver(fit).observe(document.querySelector("#app") || document.body);
  if (document.fonts) document.fonts.ready.then(fit);
}

export function cell_at(x, y) {
  const pre = document.querySelector("pre.showcase");
  if (!pre) return [0, 0];
  const box = pre.getBoundingClientRect();
  return [
    Math.floor(((x - box.left) / box.width) * COLUMNS),
    Math.floor(((y - box.top) / box.height) * ROWS),
  ];
}

export function read_hash() {
  return decodeURIComponent(window.location.hash.replace(/^#/, ""));
}

export function write_hash(hash) {
  if (read_hash() === hash) return;
  try {
    history.replaceState(null, "", "#" + hash);
  } catch (_) {
    window.location.hash = hash;
  }
  window.dispatchEvent(new CustomEvent("showcase", { detail: hash }));
}

export function on_hash(changed) {
  window.addEventListener("hashchange", () => changed(read_hash()));
}

// Keys the screen uses do nothing else on the page, keys with ctrl or meta keep doing what the browser does.
export function watch_keys() {
  document.addEventListener(
    "keydown",
    (event) => {
      if (!event.target.closest || !event.target.closest("pre.showcase")) return;
      const bound = event.ctrlKey && event.key === "l";
      const shortcut = !bound && (event.ctrlKey || event.metaKey || /^F[0-9]+$/.test(event.key));
      if (!shortcut) event.preventDefault();
    },
    true,
  );
}

export function focus() {
  requestAnimationFrame(() => document.querySelector("pre.showcase")?.focus({ preventScroll: true }));
}
