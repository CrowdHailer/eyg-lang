import { spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { EventEmitter, once } from "node:events";
import { PassThrough } from "node:stream";
import { mkdtempSync, rmSync } from "node:fs";
import { constants, tmpdir } from "node:os";
import { join } from "node:path";
import { BitArray$BitArray, Result$Error, Result$isError, Result$Ok } from "../../gleam.mjs";
import { Output$Output } from "../../../touch_grass/touch_grass/exec.mjs";
import { Mode$isCapture, Mode$isPackets } from "./process.mjs";
import {
  Request$isRead, Request$isStop, Request$isTemporaryDirectory, Request$isDiscardTemporaryDirectory,
  Response$Bytes, Response$Success, Response$Text,
} from "../../../touch_grass/touch_grass/process.mjs";

const capacity = 8 * 1024 * 1024;

// Drain even unused pipes so a verbose stderr cannot deadlock the program.
// Preserve partial frames across timeouts and extra frames across reads.
function reader(stream) {
  const chunks = [];
  let size = 0;
  let failure;
  let wake;
  stream.on("data", data => {
    if (failure) return;
    size += data.length;
    if (size > capacity) {
      failure = "Process pipe buffer exceeded";
      chunks.length = 0;
    } else {
      chunks.push(data);
    }
    wake?.();
  });
  stream.on("error", error => { failure = error.message; wake?.(); });
  stream.on("end", () => { failure = "Process pipe closed"; wake?.(); });

  return ({ until, limit, timeout }) => new Promise(resolve => {
    if (until < 0 || until > 255 || limit < 0 || limit > capacity ||
        timeout < 0 || timeout > 2147483647) {
      return resolve(Result$Error("Invalid process read bounds"));
    }
    const finish = result => {
      clearTimeout(timer);
      wake = undefined;
      resolve(result);
    };
    const timer = setTimeout(() => finish(Result$Error("Process read timed out")), timeout);
    let index = 0;
    let bytes = 0;
    wake = () => {
      while (index < chunks.length) {
        const chunk = chunks[index++];
        const offset = chunk.indexOf(until);
        bytes += offset < 0 ? chunk.length : offset;
        if (bytes > limit) return finish(Result$Error("Process frame too large"));
        if (offset < 0) continue;
        const frame = Buffer.concat(chunks.splice(0, index), bytes);
        size -= bytes + 1;
        if (offset + 1 < chunk.length) chunks.unshift(chunk.subarray(offset + 1));
        return finish(Result$Ok(Response$Bytes(BitArray$BitArray(frame))));
      }
      if (failure) finish(Result$Error(failure));
    };
    wake();
  });
}

// Collect independently so stderr cannot block stdout. The 'close' event
// follows EOF on both pipes, even when the child has already exited.
function capture(child) {
  return new Promise(resolve => {
    let stdout = "", stderr = "";
    let failure;
    const failed = error => { failure = error; };
    child.stdout.setEncoding("utf8").on("data", text => { stdout += text; }).on("error", failed);
    child.stderr.setEncoding("utf8").on("data", text => { stderr += text; }).on("error", failed);
    child.once("close", (code, signal) => {
      if (failure) return resolve(Result$Error(failure.message));
      const exit = code ?? 128 + constants.signals[signal];
      resolve(Result$Ok(Output$Output(exit, stdout + stderr)));
    });
  });
}

function signal({ child, detached }, name) {
  if (!child || !(child.pid > 1)) return;
  try {
    if (detached && process.platform !== "win32") process.kill(-child.pid, name);
    else child.kill(name);
  } catch (error) {
    if (error.code !== "ESRCH") throw error;
  }
}

export async function start(scope, command, inherit, pipes, mode) {
  if (scope.closing) return Result$Error("Process scope closed");
  scope.watch();
  const detached = !Mode$isCapture(mode);
  const directions = new Map([[0, false], [1, true], [2, true]]);
  const stdio = [detached ? "pipe" : "inherit", "pipe", "pipe"];
  if (Mode$isPackets(mode)) {
    stdio[2] = "ignore";
    directions.delete(2);
  }
  for (const { fd, read } of pipes) {
    if (fd < 3 || fd > 31 || directions.has(fd)) return Result$Error("Invalid pipe descriptor");
    while (stdio.length < fd) stdio.push("ignore");
    stdio[fd] = "pipe";
    directions.set(fd, read);
  }
  const handle = randomUUID();
  const state = { detached, readers: new Map(), writers: new Map() };
  try {
    const child = state.child = spawn(command.program, command.arguments.toArray(), {
      cwd: command.directory, detached, stdio,
      env: { ...(inherit ? process.env : {}), ...Object.fromEntries(command.environment) },
    });
    scope.children.set(handle, state);
    const ready = once(child, "spawn");
    child.on("error", () => {});
    child.on("exit", () => {
      // Do not let helpers survive their group leader. Exec is in the
      // foreground and shares the CLI's own process group.
      if (detached) signal(state, "SIGKILL");
      state.child = undefined;
    });
    if (Mode$isCapture(mode)) {
      state.output = capture(child);
    } else {
      for (const [fd, read] of directions) {
        const stream = child.stdio[fd];
        if (read) state.readers.set(fd, Mode$isPackets(mode) ? packetReader(stream) : reader(stream));
        else {
          stream.on("error", () => {});
          state.writers.set(fd, stream);
        }
      }
    }
    await ready;
    return Result$Ok(handle);
  } catch (error) {
    scope.children.delete(handle);
    signal(state, "SIGKILL");
    return Result$Error(`${error.message} (in ${command.directory})`);
  }
}

export async function wait(scope, handle) {
  const state = scope.children.get(handle);
  try {
    return await state.output;
  } finally {
    scope.children.delete(handle);
  }
}

async function stop(state) {
  state.input?.end();
  if (state.child) {
    const child = state.child;
    const done = once(child, "exit");
    signal(state, "SIGTERM");
    const timer = setTimeout(() => signal(state, "SIGKILL"), 500);
    try { await done; } finally { clearTimeout(timer); }
  }
  for (const stream of state.writers.values()) stream.destroy();
}

function discard(path) {
  rmSync(path, { recursive: true, force: true, maxRetries: 3 });
}

function write(state, fd, bytes, timeout) {
  const writer = state.writers.get(fd);
  if (!writer) throw new Error("Invalid write descriptor");
  if (!state.child || !writer.writable) throw new Error("Process pipe closed");
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      writer.destroy();
      reject(new Error("Process write timed out"));
    }, timeout);
    writer.write(bytes, error => {
      clearTimeout(timer);
      error ? reject(error) : resolve();
    });
  });
}

const maxPacket = 64 * 1024 * 1024;
const packetTimeout = 600_000;

// Use stream backpressure instead of queuing every packet in memory.
// A chunk may split the header or contain several complete messages.
function packetReader(stream) {
  const chunks = stream[Symbol.asyncIterator]();
  let rest = Buffer.alloc(0);
  async function take(length) {
    const buffer = Buffer.allocUnsafe(length);
    let offset = 0;
    while (offset < length) {
      if (!rest.length) {
        const { value, done } = await chunks.next();
        if (done) throw new Error("Process packet pipe closed");
        rest = value;
      }
      const copied = rest.copy(buffer, offset);
      offset += copied;
      rest = rest.subarray(copied);
    }
    return buffer;
  }
  return async () => {
    const timer = setTimeout(() => stream.destroy(new Error("Process read timed out")), packetTimeout);
    try {
      const length = (await take(4)).readUInt32BE(0);
      if (length > maxPacket) return Result$Error("Process packet too large");
      return Result$Ok(BitArray$BitArray(await take(length)));
    } catch (error) {
      return Result$Error(error.message);
    } finally {
      clearTimeout(timer);
    }
  };
}

function packetSender(state) {
  return async body => {
    const bytes = body.rawBuffer;
    if (bytes.length > maxPacket) return Result$Error("Process packet too large");
    const packet = Buffer.allocUnsafe(bytes.length + 4);
    packet.writeUInt32BE(bytes.length, 0);
    packet.set(bytes, 4);
    try {
      await write(state, 0, packet, packetTimeout);
      return Result$Ok(undefined);
    } catch (error) {
      return Result$Error(error.message);
    }
  };
}

export async function exchange(scope, handle, run) {
  const state = scope.children.get(handle);
  try {
    return await run(packetSender(state), state.readers.get(1));
  } finally {
    await stop(state);
    scope.children.delete(handle);
  }
}

// The helper owns the physical pipes. Only its guest's virtual streams are
// addressable by ProcessRead and ProcessWrite, including after a guest exits.
export function interactive(scope, handle, serve) {
  const state = scope.children.get(handle);
  const receive = state.readers.get(1);
  const input = state.input = new PassThrough({ highWaterMark: capacity });
  const chunks = input[Symbol.asyncIterator]();
  const outputs = new Map([[1, new EventEmitter()], [2, new EventEmitter()]]);
  for (const [fd, stream] of outputs) state.readers.set(fd, reader(stream));
  const read = async () => {
    const { value, done } = await chunks.next();
    return Result$Ok(BitArray$BitArray(done ? Buffer.alloc(0) : value));
  };
  const emit = (fd, data) => outputs.get(fd).emit("data", Buffer.from(data.rawBuffer));
  return new Promise(resolve => {
    let started = false;
    let finished = false;
    const ready = () => {
      clearTimeout(timer);
      started = true;
      resolve(Result$Ok(handle));
    };
    const finish = result => {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      input.end();
      for (const stream of outputs.values()) stream.emit("end");
      if (!started) {
        scope.children.delete(handle);
        resolve(Result$isError(result) ? result : Result$Error("Process exited before ready"));
      }
      if (state.child) signal(state, "SIGKILL");
    };
    const timer = setTimeout(() => finish(Result$Error("Process startup timed out")), 12000);
    serve(packetSender(state), receive, ready, read, emit)
      .then(finish, error => finish(Result$Error(error.message)));
  });
}

export async function perform(scope, input) {
  try {
    if (scope.closing) return Result$Error("Process scope closed");
    scope.watch();
    if (Request$isTemporaryDirectory(input)) {
      const directory = mkdtempSync(join(tmpdir(), "eyg-"));
      scope.directories.add(directory);
      return Result$Ok(Response$Text(directory));
    }
    if (Request$isDiscardTemporaryDirectory(input)) {
      if (!scope.directories.has(input.path)) return Result$Error("Unknown temporary directory");
      discard(input.path);
      scope.directories.delete(input.path);
      return Result$Ok(Response$Success());
    }
    const state = scope.children.get(input.process);
    if (!state) return Result$Error("Unknown process");
    if (Request$isStop(input)) {
      await stop(state);
      scope.children.delete(input.process);
    } else if (Request$isRead(input)) {
      const read = state.readers.get(input.fd);
      return read ? await read(input) : Result$Error("Invalid read descriptor");
    } else if (state.input) {
      if (input.fd !== 0) return Result$Error("Invalid write descriptor");
      if (!state.child || !state.input.writable) return Result$Error("Process pipe closed");
      const bytes = input.content.rawBuffer;
      if (state.input.readableLength + bytes.length > capacity) {
        return Result$Error("Process pipe buffer exceeded");
      }
      if (bytes.length) state.input.write(Buffer.from(bytes));
      else state.input.end();
    } else {
      await write(state, input.fd, input.content.rawBuffer, 12000);
    }
    return Result$Ok(Response$Success());
  } catch (error) {
    return Result$Error(error.message);
  }
}

// Handles live only in this invocation. Exit and interrupt do not unwind
// interpreter continuations, so synchronous cleanup is also registered.
export async function withScope(run) {
  const scope = { children: new Map(), directories: new Set() };
  const cleanup = () => {
    for (const state of scope.children.values()) signal(state, "SIGKILL");
    for (const path of scope.directories) discard(path);
  };
  const interrupt = async () => { await close(scope); process.exit(130); };
  const terminate = async () => { await close(scope); process.exit(143); };
  scope.watch = () => {
    process.once("exit", cleanup);
    process.once("SIGINT", interrupt);
    process.once("SIGTERM", terminate);
    scope.watch = () => {};
  };
  try {
    return await run(scope);
  } finally {
    await close(scope);
    process.off("SIGTERM", terminate);
    process.off("SIGINT", interrupt);
    process.off("exit", cleanup);
  }
}

// Wait for the process leader to be reaped before removing its files.
export function close(scope) {
  return scope.closing ??= Promise.allSettled(Array.from(scope.children.values(), stop)).then(() => {
    for (const path of scope.directories) discard(path);
    scope.directories.clear();
  });
}
