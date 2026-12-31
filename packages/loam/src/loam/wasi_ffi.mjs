import { randomFillSync } from "node:crypto";
import { BitArray$BitArray, Result$Ok, Result$Error } from "../gleam.mjs";
import { Output$Output } from "../../touch_grass/touch_grass/wasi_call.mjs";
import { files } from "./wasi_files_ffi.mjs";

const WASI = "wasi_snapshot_preview1";

// Error numbers from WASI Preview 1.
const SUCCESS = 0;
const EBADF = 8;
const ENOSYS = 52;

class Exit {
  constructor(status) {
    this.status = status;
  }
}

function bytes(bits) {
  if (bits.bitOffset === 0) return bits.rawBuffer.subarray(0, bits.byteSize);
  return Uint8Array.from({ length: bits.byteSize }, (_, i) => bits.byteAt(i));
}

// The WASI functions for a command that only has arguments, stdin, stdout and stderr.
// A pointer outside of memory throws, which ends the command as a trap.
function host(args, stdin, memory) {
  const written = { 1: [], 2: [] };
  let seed = 1;

  // Growing memory replaces its buffer so always create a new view.
  const slice = (at, length) => new Uint8Array(memory().buffer, at >>> 0, length >>> 0);
  const view = () => new DataView(memory().buffer);
  const setU32 = (at, value) => view().setUint32(at >>> 0, value, true);
  const getU32 = (at) => view().getUint32(at >>> 0, true);

  // Call `each` with every buffer in a list and write the total of what it returns.
  function transfer(list, count, total, each) {
    let size = 0;
    for (let i = 0; i < count; i++) {
      const at = (list >>> 0) + i * 8;
      size += each(slice(getU32(at), getU32(at + 4)));
    }
    setU32(total, size);
    return SUCCESS;
  }

  const functions = {
    args_sizes_get(count, size) {
      setU32(count, args.length);
      setU32(size, args.reduce((total, arg) => total + arg.length, 0));
      return SUCCESS;
    },
    args_get(pointers, at) {
      args.forEach((arg, i) => {
        setU32((pointers >>> 0) + i * 4, at);
        slice(at, arg.length).set(arg);
        at += arg.length;
      });
      return SUCCESS;
    },
    environ_sizes_get(count, size) {
      setU32(count, 0);
      setU32(size, 0);
      return SUCCESS;
    },
    environ_get: () => SUCCESS,
    // Time never passes.
    clock_time_get(_id, _precision, at) {
      view().setBigUint64(at >>> 0, 0n, true);
      return SUCCESS;
    },
    // The same bytes for every call, languages use them to seed hash maps.
    random_get(at, length) {
      const buffer = slice(at, length);
      for (let i = 0; i < buffer.length; i++) {
        seed = (Math.imul(seed, 1103515245) + 12345) >>> 0;
        buffer[i] = seed >>> 16;
      }
      return SUCCESS;
    },
    fd_read(fd, list, count, total) {
      if (fd !== 0) return EBADF;
      return transfer(list, count, total, (buffer) => {
        const part = stdin.subarray(0, buffer.length);
        buffer.set(part);
        stdin = stdin.subarray(part.length);
        return part.length;
      });
    },
    fd_write(fd, list, count, total) {
      if (fd !== 1 && fd !== 2) return EBADF;
      return transfer(list, count, total, (buffer) => {
        written[fd].push(buffer.slice());
        return buffer.length;
      });
    },
    // Programs use this to find the directories they were given, there are none.
    fd_prestat_get: () => EBADF,
    proc_exit(status) {
      throw new Exit(status >>> 0);
    },
  };
  return { functions, written, tools: { slice, view, transfer, setU32 } };
}

export function call(input) {
  return run(input, () => ({ functions: {}, close() {} }));
}

// The same as `call` with files, the time and random bytes from the host.
export function exec(input) {
  return run(input, (base, tools) => {
    const { functions, close } = files(input.directory, tools);
    // Descriptors for stdin, stdout and stderr work as they do without files.
    const shared = (name) => (fd, ...args) =>
      (fd >= 0 && fd < 3 ? base : functions)[name](fd, ...args);
    return {
      functions: {
        ...functions,
        fd_read: shared("fd_read"),
        fd_write: shared("fd_write"),
        clock_time_get(id, _precision, at) {
          const now = id === 0 ? BigInt(Date.now()) * 1_000_000n : process.hrtime.bigint();
          tools.view().setBigUint64(at >>> 0, now, true);
          return SUCCESS;
        },
        random_get(at, length) {
          randomFillSync(tools.slice(at, length));
          return SUCCESS;
        },
      },
      close,
    };
  });
}

// `extend` returns functions to use in place of those for a command without files.
function run(input, extend) {
  const encoder = new TextEncoder();
  const args = ["main", ...input.arguments.toArray()];
  if (args.some((arg) => arg.includes("\0"))) return Result$Error("arguments cannot contain NUL");

  let module;
  try {
    module = new WebAssembly.Module(bytes(input.module));
  } catch {
    return Result$Error("invalid WebAssembly module");
  }
  const kinds = new Map(WebAssembly.Module.exports(module).map((e) => [e.name, e.kind]));
  if (kinds.get("memory") !== "memory" || kinds.get("_start") !== "function") {
    return Result$Error("module is not a WASI command, it must export memory and _start");
  }

  let instance;
  const { functions: base, written, tools } = host(
    args.map((arg) => encoder.encode(arg + "\0")),
    bytes(input.stdin),
    () => instance.exports.memory,
  );
  let extended;
  try {
    extended = extend(base, tools);
  } catch (reason) {
    return Result$Error(`cannot use directory: ${reason.message}`);
  }
  const functions = { ...base, ...extended.functions };
  const imports = {};
  for (const { module: from, name, kind } of WebAssembly.Module.imports(module)) {
    if (from !== WASI || kind !== "function") {
      return Result$Error(`module can only import WASI functions, found ${from}.${name}`);
    }
    // Every import must exist for the module to load, even when it is not used.
    imports[name] = functions[name] ?? (() => ENOSYS);
  }

  let status = 0;
  try {
    instance = new WebAssembly.Instance(module, { [WASI]: imports });
    instance.exports._start();
  } catch (reason) {
    if (!(reason instanceof Exit)) return trapped(written[2]);
    status = reason.status;
  } finally {
    extended.close();
  }
  return Result$Ok(Output$Output(status, join(written[1]), join(written[2])));
}

function join(chunks) {
  return BitArray$BitArray(new Uint8Array(Buffer.concat(chunks)));
}

// Languages write why they failed to stderr before they trap.
// Do not include messages from the engine, they are different on each host.
function trapped(stderr) {
  const message = Buffer.concat(stderr).toString().trim();
  return Result$Error(message ? `command trapped: ${message}` : "command trapped");
}
