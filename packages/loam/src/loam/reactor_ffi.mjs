import { emitKeypressEvents } from 'node:readline';
import { PassThrough } from 'node:stream';
import { Result$Ok, Result$Error } from '../gleam.mjs';

export function run(session, embedded) {
  const slots = new Map();
  const ready = [];
  let plan = session.initial, closed = false, scheduled = false;
  return new Promise(resolve => {
    const terminal = screen(embedded, slots, fail);

    function finish(result) {
      if (closed) return;
      closed = true;
      for (const slot of slots.values()) slot.controller.abort();
      slots.clear();
      ready.length = 0;
      try { terminal.close(); } catch (error) { result = Result$Error(String(error)); }
      resolve(result);
    }

    function fail(error) {
      finish(Result$Error(String(error?.message ?? error)));
    }

    // Keep even a completed slot occupied until its action is consumed. A
    // second ready task must not be restarted when the first update commits.
    function reconcile() {
      const tasks = plan.tasks.toArray();
      if (!tasks.length) return finish(Result$Ok(plan.state));
      const wanted = new Set();
      for (const { id } of tasks) {
        if (wanted.has(id)) throw new Error(`Duplicate task id: ${id}`);
        wanted.add(id);
      }
      for (const [id, slot] of slots) {
        if (wanted.has(id)) continue;
        slots.delete(id);
        slot.controller.abort();
      }
      for (const task of tasks) {
        let slot = slots.get(task.id);
        if (slot?.busy) continue;
        if (!slot) {
          slot = { terminal, controller: new AbortController() };
          slots.set(task.id, slot);
        }
        slot.busy = true;
        task.run(slot).then(
          result => enqueue(slot, result),
          error => enqueue(slot, Result$Error(String(error))),
        );
      }
    }

    function enqueue(slot, result) {
      if (!active(slot)) return;
      ready.push({ slot, result });
      if (scheduled) return;
      scheduled = true;
      // Yield between finite batches, even for endlessly rearmed pure tasks.
      setImmediate(() => {
        scheduled = false;
        try {
          for (const { slot, result } of ready.splice(0)) {
            if (!active(slot)) continue;
            if (!result.isOk()) return finish(result);
            slot.busy = false;
            const next = session.update(terminal, plan.state, result[0]);
            if (!next.isOk()) return finish(next);
            plan = next[0];
            reconcile();
          }
        } catch (error) { fail(error); }
      });
    }

    try {
      if (embedded) terminal.acquire(); // keep Ctrl+C available even for timers
      reconcile();
    } catch (error) { fail(error); }
  });
}

export const active = slot => !slot.controller.signal.aborted;
export const cancellable = (slot, request) => new Request(request, { signal: slot.controller.signal });

export function delay(slot, ms) {
  return new Promise(resolve => {
    const signal = slot.controller.signal;
    const stop = () => clearTimeout(timer);
    const timer = setTimeout(() => {
      signal.removeEventListener('abort', stop);
      resolve();
    }, ms);
    signal.addEventListener('abort', stop, { once: true });
  });
}

// Terminal ownership is lazy: timers, files and requests also work in a pipe.
function screen(embedded, slots, fail) {
  const { stdin, stdout } = process;
  let open = false, raw, flowing, keys;
  const end = () => fail('Terminal closed');
  const data = chunk => keys.write(chunk);
  const resize = () => {
    for (const slot of slots.values()) slot.resize?.();
  };
  function keypress(text, key) {
    const code = key.ctrl ? `ctrl+${key.name}` : text && !/[\x00-\x1f\x7f]/.test(text) ? text : key.name;
    if (!code) return;
    if (code === 'ctrl+c' || code === 'ctrl+q') return fail('Interrupted');
    for (const slot of slots.values()) {
      if (!slot.keys) continue;
      if (slot.key) {
        slot.key(code);
        slot.key = undefined;
      } else if (slot.keys.length < 256) slot.keys.push(code);
    }
  }
  return {
    acquire() {
      if (open) return;
      if (!stdin.isTTY || !stdout.isTTY) throw new Error('Expected terminal input and output');
      raw = !!stdin.isRaw;
      flowing = stdin.readableFlowing;
      keys = new PassThrough();
      emitKeypressEvents(keys);
      keys.on('keypress', keypress);
      open = true;
      stdin.on('end', end).on('error', fail).on('data', data);
      stdout.on('resize', resize).on('error', fail);
      if (!embedded) {
        stdin.setRawMode(true);
        stdin.resume();
        stdout.write('\x1b[?1049h\x1b[?25l');
      }
    },
    close() {
      if (!open) return;
      stdin.off('end', end).off('error', fail).off('data', data);
      stdout.off('resize', resize).off('error', fail);
      keys.off('keypress', keypress).destroy();
      if (!embedded) {
        if (!flowing) stdin.pause();
        stdin.setRawMode(raw);
        stdout.write('\x1b[?25h\x1b[?1049l');
      }
    },
  };
}

export function nextKey(slot) {
  slot.terminal.acquire();
  slot.keys ??= [];
  return new Promise(resolve => {
    if (slot.keys.length) resolve(slot.keys.shift());
    else slot.key = resolve;
  });
}

export function nextResize(slot) {
  slot.terminal.acquire();
  return new Promise(resolve => {
    slot.resize = () => {
      const { rows, columns } = process.stdout;
      if (slot.rows === rows && slot.columns === columns) return;
      slot.rows = rows;
      slot.columns = columns;
      slot.resize = undefined;
      resolve([rows, columns]);
    };
    slot.resize();
  });
}

export function draw(terminal, lines) {
  terminal.acquire();
  const { rows, columns } = process.stdout;
  const visible = [];
  for (const line of lines) {
    if (visible.length >= rows) break;
    // Never let a file supply its own terminal controls.
    const text = line.replace(/[\x00-\x1f\x7f-\x9f]/g, ' ');
    visible.push(Array.from(text).slice(0, columns).join(''));
  }
  process.stdout.write('\x1b[H\x1b[2J' + visible.join('\r\n'));
}
