import { spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { once } from "node:events";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { BitArray$BitArray, Result$Error, Result$Ok } from "../../gleam.mjs";
import {
  Request$isSpawn, Request$isRead, Request$isStop, Request$isTemporaryDirectory, Request$isDiscardTemporaryDirectory,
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

function signal(child, name) {
  if (!(child.pid > 1)) return;
  try {
    if (process.platform === "win32") child.kill(name);
    else process.kill(-child.pid, name);
  } catch (error) {
    if (error.code !== "ESRCH") throw error;
  }
}

async function start(scope, { command, inherit_environment, pipes }) {
  const directions = new Map([[0, false], [1, true], [2, true]]);
  const stdio = ["pipe", "pipe", "pipe"];
  for (const { fd, read } of pipes) {
    if (fd < 3 || fd > 31 || directions.has(fd)) return Result$Error("Invalid pipe descriptor");
    while (stdio.length < fd) stdio.push("ignore");
    stdio[fd] = "pipe";
    directions.set(fd, read);
  }
  const child = spawn(command.program, command.arguments.toArray(), {
    cwd: command.directory, detached: true, stdio,
    env: { ...(inherit_environment ? process.env : {}), ...Object.fromEntries(command.environment) },
  });
  const handle = randomUUID();
  const state = { child, readers: new Map(), writers: new Map() };
  scope.children.set(handle, state);
  const ready = once(child, "spawn");
  child.on("error", () => {});
  child.on("exit", () => {
    // Children in the same group must not survive their leader.
    signal(child, "SIGKILL");
    state.child = undefined;
  });
  try {
    for (const [fd, read] of directions) {
      const stream = child.stdio[fd];
      if (read) state.readers.set(fd, reader(stream));
      else {
        stream.on("error", () => {});
        state.writers.set(fd, stream);
      }
    }
    await ready;
    return Result$Ok(Response$Text(handle));
  } catch (error) {
    scope.children.delete(handle);
    signal(child, "SIGKILL");
    throw error;
  }
}

async function stop(state) {
  if (state.child) {
    const child = state.child;
    const done = once(child, "exit");
    signal(child, "SIGTERM");
    const timer = setTimeout(() => signal(child, "SIGKILL"), 500);
    try { await done; } finally { clearTimeout(timer); }
  }
  for (const stream of state.writers.values()) stream.destroy();
}

function discard(path) {
  rmSync(path, { recursive: true, force: true, maxRetries: 3 });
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
    if (Request$isSpawn(input)) return await start(scope, input);
    const state = scope.children.get(input.process);
    if (!state) return Result$Error("Unknown process");
    if (Request$isStop(input)) {
      await stop(state);
      scope.children.delete(input.process);
    } else if (Request$isRead(input)) {
      const read = state.readers.get(input.fd);
      return read ? await read(input) : Result$Error("Invalid read descriptor");
    } else {
      const writer = state.writers.get(input.fd);
      if (!writer) return Result$Error("Invalid write descriptor");
      if (!state.child || !writer.writable) return Result$Error("Process pipe closed");
      await new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          writer.destroy();
          reject(new Error("Process write timed out"));
        }, 12000);
        writer.write(input.content.rawBuffer, error => {
          clearTimeout(timer);
          error ? reject(error) : resolve();
        });
      });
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
    for (const { child } of scope.children.values()) if (child) signal(child, "SIGKILL");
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
