// The browser around the terminal: where it is served from, what it keeps, and the size of the screen.

export function origin() {
  return window.location.origin;
}

export function load(key) {
  try {
    const value = window.localStorage.getItem(key);
    return value === null ? "" : value;
  } catch (_) {
    return "";
  }
}

export function store(key, value) {
  try {
    if (value === "") window.localStorage.removeItem(key);
    else window.localStorage.setItem(key, value);
  } catch (_) {}
}

const probe = () => {
  const span = document.createElement("span");
  span.style = "position: absolute; visibility: hidden; font: 14px/1.15 monospace; white-space: pre";
  span.textContent = "x".repeat(100);
  document.body.appendChild(span);
  const box = span.getBoundingClientRect();
  span.remove();
  return { width: box.width / 100, height: box.height };
};

// The number of cells that fit in the terminal, it has a padding of 16 pixels.
// A page shown beside the terminal makes it narrower.
export function watch_size(resized) {
  let last = "";
  const send = () => {
    const pre = document.querySelector("pre.terminal");
    const width = pre ? pre.clientWidth : window.innerWidth;
    const height = pre ? pre.clientHeight : window.innerHeight;
    const cell = probe();
    const columns = Math.max(20, Math.floor((width - 32) / cell.width));
    const rows = Math.max(10, Math.floor((height - 32) / cell.height));
    if (last === columns + "x" + rows) return;
    last = columns + "x" + rows;
    resized(columns, rows);
  };
  new ResizeObserver(send).observe(document.body);
  setInterval(send, 500);
  send();
}

// Keys the terminal uses do nothing else on the page, keys with ctrl or meta and function keys keep doing what the browser does.
// Pasted text is given to the terminal.
export function watch_input(pasted) {
  document.addEventListener("keydown", (event) => {
    // ctrl+x halts and ctrl+l clears a terminal, they are kept from the browser.
    const bound = event.ctrlKey && (event.key === "x" || event.key === "l");
    const shortcut = !bound && (event.ctrlKey || event.metaKey || /^F[0-9]+$/.test(event.key));
    if (!shortcut) event.preventDefault();
  }, true);
  document.addEventListener("paste", (event) => {
    event.preventDefault();
    pasted(event.clipboardData.getData("text"));
  });
}

// The cell of a click on the terminal.
export function cell_at(x, y) {
  const pre = document.querySelector("pre.terminal");
  if (!pre) return [0, 0];
  const cell = probe();
  const box = pre.getBoundingClientRect();
  return [Math.floor((x - box.left - 16) / cell.width), Math.floor((y - box.top - 16) / cell.height)];
}

export function focus() {
  requestAnimationFrame(() => document.querySelector("pre.terminal")?.focus());
}

export function after(milliseconds, then) {
  setTimeout(then, milliseconds);
}

// Subscribe to server-sent events with the token, `changed` is called for each event.
// The returned function ends the subscription.
export function subscribe(path, token, changed) {
  const controller = new AbortController();
  fetch(window.location.origin + path, {
    headers: { authorization: "Bearer " + token, accept: "text/event-stream" },
    signal: controller.signal,
  }).then(async (response) => {
    const reader = response.body.getReader();
    const decoder = new TextDecoder();
    let buffered = "";
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      buffered += decoder.decode(value, { stream: true });
      const events = buffered.split("\n\n");
      buffered = events.pop();
      if (events.some((event) => event.includes("data:"))) changed();
    }
  }).catch(() => {});
  return () => controller.abort();
}
