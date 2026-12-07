// WASI preview 1 for the CLI, a port of `packages/wasi_runner` to JavaScript.
//
// A module sees the same machine as in a cloud box: clocks read zero, random bytes come from a fixed seed,
// argv0 is the module's CID, there is no environment, and the file system is the directory it was given,
// held in memory. Inode numbers come from the order directories are first opened,
// every timestamp is zero, and directories list in name order.
//
// `wasiCore` is self-contained, so the same code runs in this thread and, from its source, in a Worker.
// The Worker can be stopped from outside, which is how runs are bounded in time.

import {
  BitArray$BitArray,
  BitArray$BitArray$data,
  Result$Error,
  Result$Ok,
  toList,
} from "../gleam.mjs";

export function wasiCore() {
  const E = {
    ACCES: 2,
    BADF: 8,
    BUSY: 10,
    EXIST: 20,
    FAULT: 21,
    INVAL: 28,
    ISDIR: 31,
    NOENT: 44,
    NOSPC: 51,
    NOSYS: 52,
    NOTDIR: 54,
    NOTEMPTY: 55,
    NOTSUP: 58,
    SPIPE: 70,
    NOTCAPABLE: 76,
  };
  const CHARACTER_DEVICE = 2;
  const DIRECTORY = 3;
  const REGULAR_FILE = 4;
  const O_CREAT = 1;
  const O_DIRECTORY = 2;
  const O_EXCL = 4;
  const O_TRUNC = 8;
  const FD_APPEND = 1;
  const MASK64 = (1n << 64n) - 1n;
  const encoder = new TextEncoder();
  const decoder = new TextDecoder("utf-8", { fatal: true });

  class Errno {
    constructor(code) {
      this.code = code;
    }
  }
  class Exit {
    constructor(code) {
      this.code = code;
    }
  }
  class Stop {
    constructor(reason) {
      this.reason = reason;
    }
  }
  const fail = (code) => {
    throw new Errno(code);
  };

  // UnixFS and the Rust runner order names by their UTF-8 bytes.
  function compareNames(a, b) {
    const x = encoder.encode(a);
    const y = encoder.encode(b);
    for (let i = 0; i < Math.min(x.length, y.length); i++) {
      if (x[i] !== y[i]) return x[i] - y[i];
    }
    return x.length - y.length;
  }

  const split = (path) => path.split("/").filter((part) => part !== "");

  // job: { module, args, stdin, directories, files, maxMemory, maxOutput, maxWrite }
  // returns { exit, stdout, stderr, directories, files } or { stopped: reason }
  return function run(job) {
    let nextIno = 2;
    const ino = () => nextIno++;
    // A directory given to the module keeps its children in `given` until it is first opened,
    // then they are numbered in name order, as the Rust runner does when it loads a block.
    const givenDirectory = () => ({ kind: "dir", ino: 0, entries: null, given: new Map() });
    const root = givenDirectory();
    root.ino = 1;
    const ensure = (parts) => {
      let directory = root;
      for (const name of parts) {
        let child = directory.given.get(name);
        if (!child) {
          child = givenDirectory();
          directory.given.set(name, child);
        }
        directory = child;
      }
      return directory;
    };
    for (const path of job.directories) ensure(split(path));
    for (const [path, bytes] of job.files) {
      const parts = split(path);
      const name = parts.pop();
      ensure(parts).given.set(name, { kind: "file", ino: 0, buf: bytes, len: bytes.length, owned: false });
    }

    function entries(directory) {
      if (directory.entries === null) {
        const names = [...directory.given.keys()].sort(compareNames);
        directory.entries = new Map();
        for (const name of names) {
          const node = directory.given.get(name);
          node.ino = ino();
          directory.entries.set(name, node);
        }
        directory.given = null;
      }
      return directory.entries;
    }
    const sortedEntries = (directory) =>
      [...entries(directory).entries()].sort((a, b) => compareNames(a[0], b[0]));
    const newFile = () => ({ kind: "file", ino: ino(), buf: new Uint8Array(0), len: 0, owned: true });
    const newDirectory = () => ({ kind: "dir", ino: ino(), entries: new Map(), given: null });

    function lookup(path) {
      let node = root;
      for (const name of path) {
        if (node.kind !== "dir") fail(E.NOTDIR);
        node = entries(node).get(name);
        if (!node) fail(E.NOENT);
      }
      return node;
    }
    function parent(path) {
      if (path.length === 0) fail(E.BUSY);
      const directory = lookup(path.slice(0, -1));
      if (directory.kind !== "dir") fail(E.NOTDIR);
      return [directory, path[path.length - 1]];
    }
    function resolve(base, raw) {
      let path;
      try {
        path = decoder.decode(raw);
      } catch {
        fail(E.INVAL);
      }
      if (path.includes("\0")) fail(E.INVAL);
      const parts = [...base];
      for (const part of path.split("/")) {
        if (part === "" || part === ".") continue;
        if (part === "..") {
          if (parts.length === 0) fail(E.NOTCAPABLE);
          parts.pop();
        } else parts.push(part);
      }
      return parts;
    }

    // Bytes files may still grow by, so a module cannot exhaust the host's memory.
    let allowance = job.maxWrite;
    function grow(from, to) {
      const growth = Math.max(0, to - from);
      if (growth > allowance) fail(E.NOSPC);
      allowance -= growth;
    }
    // Files given to the module share their bytes with the caller and are copied before a change.
    function resize(file, length) {
      if (!file.owned || length > file.buf.length) {
        const buf = new Uint8Array(Math.max(length, file.owned ? file.buf.length * 2 : file.len));
        buf.set(file.buf.subarray(0, Math.min(file.len, length)));
        file.buf = buf;
        file.owned = true;
      } else if (length > file.len) {
        file.buf.fill(0, file.len, length);
      }
      file.len = length;
    }
    function writeFile(file, at, data) {
      const position = at === null ? file.len : at;
      const end = position + data.length;
      grow(file.len, end);
      if (end > file.len) resize(file, end);
      else resize(file, file.len);
      file.buf.set(data, position);
      return end;
    }

    const fds = new Map([
      [0, { t: "stdin" }],
      [1, { t: "stdout" }],
      [2, { t: "stderr" }],
      [3, { t: "dir", path: [], node: root, preopen: true }],
    ]);
    function insertFd(fd) {
      let number = 0;
      while (fds.has(number)) number++;
      fds.set(number, fd);
      return number;
    }
    function getFd(number) {
      const fd = fds.get(number >>> 0);
      if (!fd) fail(E.BADF);
      return fd;
    }
    function base(number) {
      const fd = getFd(number);
      if (fd.t === "dir") return fd.path;
      if (fd.t === "file") fail(E.NOTDIR);
      fail(E.BADF);
    }

    const args = job.args.map((arg) => encoder.encode(arg));
    let stdinAt = 0;
    const stdout = [];
    const stderr = [];
    const written = { stdout: 0, stderr: 0 };
    function output(stream, data) {
      // Output past the limit is dropped, the module is told it was written either way.
      const room = Math.max(0, job.maxOutput - written[stream]);
      const kept = data.subarray(0, Math.min(room, data.length));
      written[stream] += kept.length;
      (stream === "stdout" ? stdout : stderr).push(kept);
    }

    // splitmix64, the same sequence as the Rust runner.
    let random = 0x45594721n;
    function nextRandom() {
      random = (random + 0x9e3779b97f4a7c15n) & MASK64;
      let z = random;
      z = ((z ^ (z >> 30n)) * 0xbf58476d1ce4e5b9n) & MASK64;
      z = ((z ^ (z >> 27n)) * 0x94d049bb133111ebn) & MASK64;
      return z ^ (z >> 31n);
    }

    // --- Guest memory ---
    let memory = null;
    function range(ptr, len) {
      const start = ptr >>> 0;
      const end = start + len;
      if (end > memory.buffer.byteLength) fail(E.FAULT);
      return start;
    }
    const bytes = (ptr, len) => {
      const start = range(ptr, len >>> 0);
      return new Uint8Array(memory.buffer).slice(start, start + (len >>> 0));
    };
    const write = (ptr, data) => new Uint8Array(memory.buffer).set(data, range(ptr, data.length));
    const readU32 = (ptr) => new DataView(memory.buffer).getUint32(range(ptr, 4), true);
    const writeU32 = (ptr, value) => new DataView(memory.buffer).setUint32(range(ptr, 4), value >>> 0, true);
    const writeU64 = (ptr, value) => new DataView(memory.buffer).setBigUint64(range(ptr, 8), BigInt(value), true);
    function iovecs(ptr, count) {
      const list = [];
      for (let i = 0; i < count; i++) {
        const at = (ptr + i * 8) | 0;
        list.push([readU32(at) | 0, readU32(at + 4)]);
      }
      return list;
    }
    function gather(ptr, count) {
      const parts = iovecs(ptr, count).map(([buf, len]) => bytes(buf, len));
      const data = new Uint8Array(parts.reduce((total, part) => total + part.length, 0));
      let at = 0;
      for (const part of parts) {
        data.set(part, at);
        at += part.length;
      }
      return data;
    }
    function scatter(ptr, count, data) {
      let total = 0;
      for (const [buf, len] of iovecs(ptr, count)) {
        const n = Math.min(len, data.length - total);
        write(buf, data.subarray(total, total + n));
        total += n;
      }
      return total;
    }
    function writeFilestat(ptr, inode, filetype, size) {
      // dev, ino, filetype, nlink, size and three timestamps, which are always zero.
      const stat = new Uint8Array(64);
      const view = new DataView(stat.buffer);
      view.setBigUint64(8, BigInt(inode), true);
      stat[16] = filetype;
      view.setBigUint64(24, 1n, true);
      view.setBigUint64(32, BigInt(size), true);
      write(ptr, stat);
    }
    const nodeFilestat = (ptr, node) =>
      node.kind === "dir"
        ? writeFilestat(ptr, node.ino, DIRECTORY, 0)
        : writeFilestat(ptr, node.ino, REGULAR_FILE, node.len);

    // --- Files ---
    function read(number, iovs, count, offset) {
      const wanted = iovecs(iovs, count).reduce((total, [, len]) => total + len, 0);
      const fd = getFd(number);
      let data;
      if (fd.t === "stdin" && offset === null) {
        const start = Math.min(stdinAt, job.stdin.length);
        const end = Math.min(start + wanted, job.stdin.length);
        stdinAt = end;
        data = job.stdin.subarray(start, end);
      } else if (fd.t === "file") {
        const from = offset === null ? fd.at : offset;
        const start = Math.min(from, fd.node.len);
        const end = Math.min(start + wanted, fd.node.len);
        data = fd.node.buf.subarray(start, end);
        if (offset === null) fd.at = from + data.length;
      } else if (fd.t === "dir") fail(E.ISDIR);
      else if (fd.t === "stdin") fail(E.SPIPE);
      else fail(E.BADF);
      return scatter(iovs, count, data);
    }
    function writeFd(number, iovs, count, offset) {
      const data = gather(iovs, count);
      const fd = getFd(number);
      if ((fd.t === "stdout" || fd.t === "stderr") && offset === null) output(fd.t, data);
      else if (fd.t === "file") {
        const position = offset !== null ? offset : fd.append ? null : fd.at;
        const end = writeFile(fd.node, position, data);
        if (offset === null) fd.at = end;
      } else if (fd.t === "dir") fail(E.ISDIR);
      else if (fd.t === "stdout" || fd.t === "stderr") fail(E.SPIPE);
      else fail(E.BADF);
      return data.length;
    }

    // --- Paths ---
    function open(path, oflags, fdflags) {
      let node;
      try {
        node = lookup(path);
        if (oflags & O_CREAT && oflags & O_EXCL) fail(E.EXIST);
      } catch (error) {
        if (!(error instanceof Errno && error.code === E.NOENT && oflags & O_CREAT)) throw error;
        if (oflags & O_DIRECTORY) fail(E.INVAL);
        const [directory, name] = parent(path);
        node = newFile();
        entries(directory).set(name, node);
      }
      if (node.kind === "dir") {
        if (oflags & O_TRUNC) fail(E.ISDIR);
        return insertFd({ t: "dir", path, node, preopen: false });
      }
      if (oflags & O_DIRECTORY) fail(E.NOTDIR);
      if (oflags & O_TRUNC) resize(node, 0);
      return insertFd({ t: "file", path, node, at: 0, append: (fdflags & FD_APPEND) !== 0 });
    }
    function rename(from, to) {
      if (to.length > from.length && from.every((part, i) => to[i] === part)) fail(E.INVAL);
      const [fromParent, fromName] = parent(from);
      const node = entries(fromParent).get(fromName);
      if (!node) fail(E.NOENT);
      if (from.length === to.length && from.every((part, i) => to[i] === part)) return;
      const [toParent, toName] = parent(to);
      const existing = entries(toParent).get(toName);
      if (existing) {
        if (node.kind === "dir" && existing.kind === "file") fail(E.NOTDIR);
        if (node.kind === "file" && existing.kind === "dir") fail(E.ISDIR);
        if (node.kind === "dir" && entries(existing).size > 0) fail(E.NOTEMPTY);
      }
      entries(fromParent).delete(fromName);
      entries(toParent).set(toName, node);
    }
    function readdir(number, buf, len, cookie) {
      const fd = getFd(number);
      if (fd.t !== "dir") fail(E.NOTDIR);
      const listing = [
        [".", fd.node.ino, true],
        ["..", fd.node.ino, true],
        ...sortedEntries(fd.node).map(([name, node]) => [name, node.ino, node.kind === "dir"]),
      ];
      const limit = len >>> 0;
      const parts = [];
      let size = 0;
      for (let index = Number(cookie); index < listing.length; index++) {
        const [name, inode, isDirectory] = listing[index];
        const encoded = encoder.encode(name);
        const entry = new Uint8Array(24 + encoded.length);
        const view = new DataView(entry.buffer);
        view.setBigUint64(0, BigInt(index + 1), true);
        view.setBigUint64(8, BigInt(inode), true);
        view.setUint32(16, encoded.length, true);
        entry[20] = isDirectory ? DIRECTORY : REGULAR_FILE;
        entry.set(encoded, 24);
        parts.push(entry);
        size += entry.length;
        if (size >= limit) break;
      }
      // A full buffer tells the caller to read again with a larger one.
      const out = new Uint8Array(size);
      let at = 0;
      for (const part of parts) {
        out.set(part, at);
        at += part.length;
      }
      const used = out.subarray(0, Math.min(size, limit));
      write(buf, used);
      return used.length;
    }

    // --- Linking ---
    function call(f) {
      return (...params) => {
        if (memory.buffer.byteLength > job.maxMemory) throw new Stop("memory limit exceeded");
        try {
          f(...params);
          return 0;
        } catch (error) {
          if (error instanceof Errno) return error.code;
          throw error;
        }
      };
    }
    const path = (fd, ptr, len) => resolve(base(fd), bytes(ptr, len));
    const exists = (fd) => {
      getFd(fd);
    };
    const imports = {
      args_sizes_get: (count, size) => {
        writeU32(count, args.length);
        writeU32(size, args.reduce((total, arg) => total + arg.length + 1, 0));
      },
      args_get: (argv, buf) => {
        let at = buf;
        args.forEach((arg, i) => {
          writeU32(argv + 4 * i, at);
          write(at, arg);
          write(at + arg.length, [0]);
          at += arg.length + 1;
        });
      },
      environ_sizes_get: (count, size) => {
        writeU32(count, 0);
        writeU32(size, 0);
      },
      environ_get: () => {},
      clock_res_get: (_id, res) => writeU64(res, 1),
      clock_time_get: (_id, _precision, time) => writeU64(time, 0),
      random_get: (buf, len) => {
        const data = new Uint8Array(Math.ceil((len >>> 0) / 8) * 8);
        const view = new DataView(data.buffer);
        for (let at = 0; at < data.length; at += 8) view.setBigUint64(at, nextRandom(), true);
        write(buf, data.subarray(0, len >>> 0));
      },
      poll_oneoff: (subscriptions, events, count, nevents) => {
        // Time never passes, so every clock has expired and every stream is ready.
        if (count === 0) fail(E.INVAL);
        for (let i = 0; i < count; i++) {
          const subscription = bytes(subscriptions + 48 * i, 48);
          const event = new Uint8Array(32);
          event.set(subscription.subarray(0, 8), 0);
          event[10] = subscription[8];
          write(events + 32 * i, event);
        }
        writeU32(nevents, count);
      },
      fd_close: (fd) => {
        if (!fds.delete(fd >>> 0)) fail(E.BADF);
      },
      fd_fdstat_get: (number, ptr) => {
        const fd = getFd(number);
        const filetype = { dir: DIRECTORY, file: REGULAR_FILE }[fd.t] ?? CHARACTER_DEVICE;
        const stat = new Uint8Array(24);
        const view = new DataView(stat.buffer);
        stat[0] = filetype;
        view.setUint16(2, fd.t === "file" && fd.append ? 1 : 0, true);
        view.setBigUint64(8, (1n << 30n) - 1n, true);
        view.setBigUint64(16, (1n << 30n) - 1n, true);
        write(ptr, stat);
      },
      fd_fdstat_set_flags: (number, flags) => {
        const fd = getFd(number);
        if (fd.t === "file") fd.append = (flags & FD_APPEND) !== 0;
      },
      fd_fdstat_set_rights: exists,
      fd_filestat_get: (number, ptr) => {
        const fd = getFd(number);
        if (fd.t === "dir" || fd.t === "file") nodeFilestat(ptr, fd.node);
        else writeFilestat(ptr, 0, CHARACTER_DEVICE, 0);
      },
      fd_filestat_set_size: (number, size) => {
        const fd = getFd(number);
        if (fd.t !== "file") fail(E.BADF);
        grow(fd.node.len, Number(size));
        resize(fd.node, Number(size));
      },
      fd_filestat_set_times: exists,
      fd_advise: exists,
      fd_allocate: exists,
      fd_datasync: exists,
      fd_sync: exists,
      fd_prestat_get: (number, ptr) => {
        const fd = getFd(number);
        if (!(fd.t === "dir" && fd.preopen)) fail(E.BADF);
        write(ptr, [0, 0, 0, 0]);
        writeU32(ptr + 4, 1);
      },
      fd_prestat_dir_name: (number, ptr, len) => {
        const fd = getFd(number);
        if (!(fd.t === "dir" && fd.preopen)) fail(E.BADF);
        if (len < 1) fail(E.INVAL);
        write(ptr, encoder.encode("/"));
      },
      fd_read: (fd, iovs, count, nread) => writeU32(nread, read(fd, iovs, count, null)),
      fd_pread: (fd, iovs, count, offset, nread) =>
        writeU32(nread, read(fd, iovs, count, Number(BigInt.asUintN(64, offset)))),
      fd_write: (fd, iovs, count, nwritten) => writeU32(nwritten, writeFd(fd, iovs, count, null)),
      fd_pwrite: (fd, iovs, count, offset, nwritten) =>
        writeU32(nwritten, writeFd(fd, iovs, count, Number(BigInt.asUintN(64, offset)))),
      fd_seek: (number, offset, whence, newOffset) => {
        const fd = getFd(number);
        if (fd.t === "dir") fail(E.BADF);
        if (fd.t !== "file") fail(E.SPIPE);
        const start = [0, fd.at, fd.node.len][whence];
        if (start === undefined) fail(E.INVAL);
        const position = BigInt(start) + offset;
        if (position < 0n) fail(E.INVAL);
        fd.at = Number(position);
        writeU64(newOffset, position);
      },
      fd_tell: (number, ptr) => {
        const fd = getFd(number);
        if (fd.t === "dir") fail(E.BADF);
        if (fd.t !== "file") fail(E.SPIPE);
        writeU64(ptr, fd.at);
      },
      fd_readdir: (fd, buf, len, cookie, used) => writeU32(used, readdir(fd, buf, len, BigInt.asUintN(64, cookie))),
      fd_renumber: (from, to) => {
        const fd = getFd(from);
        fds.delete(from >>> 0);
        fds.set(to >>> 0, fd);
      },
      path_open: (fd, _dirflags, ptr, len, oflags, _base, _inheriting, fdflags, opened) =>
        writeU32(opened, open(path(fd, ptr, len), oflags, fdflags)),
      path_create_directory: (fd, ptr, len) => {
        let directory, name;
        try {
          [directory, name] = parent(path(fd, ptr, len));
        } catch (error) {
          if (error instanceof Errno && error.code === E.BUSY) fail(E.EXIST);
          throw error;
        }
        if (entries(directory).has(name)) fail(E.EXIST);
        entries(directory).set(name, newDirectory());
      },
      path_filestat_get: (fd, _flags, ptr, len, stat) => nodeFilestat(stat, lookup(path(fd, ptr, len))),
      path_filestat_set_times: (fd, _flags, ptr, len) => {
        lookup(path(fd, ptr, len));
      },
      path_readlink: (fd, ptr, len) => {
        // There are no symbolic links, reading anything else as one is invalid.
        lookup(path(fd, ptr, len));
        fail(E.INVAL);
      },
      path_remove_directory: (fd, ptr, len) => {
        const [directory, name] = parent(path(fd, ptr, len));
        const node = entries(directory).get(name);
        if (!node) fail(E.NOENT);
        if (node.kind === "file") fail(E.NOTDIR);
        if (entries(node).size > 0) fail(E.NOTEMPTY);
        entries(directory).delete(name);
      },
      path_unlink_file: (fd, ptr, len) => {
        const [directory, name] = parent(path(fd, ptr, len));
        const node = entries(directory).get(name);
        if (!node) fail(E.NOENT);
        if (node.kind === "dir") fail(E.ISDIR);
        entries(directory).delete(name);
      },
      path_rename: (fd, old, oldLen, newFd, next, nextLen) => rename(path(fd, old, oldLen), path(newFd, next, nextLen)),
    };
    const wasi = {};
    for (const [name, f] of Object.entries(imports)) wasi[name] = call(f);
    wasi.proc_exit = (code) => {
      throw new Exit(code);
    };
    wasi.sched_yield = () => 0;
    wasi.path_link = () => E.NOTSUP;
    wasi.path_symlink = () => E.NOTSUP;
    for (const name of ["proc_raise", "sock_accept", "sock_recv", "sock_send", "sock_shutdown"]) {
      wasi[name] = () => E.NOSYS;
    }

    let compiled;
    try {
      compiled = new WebAssembly.Module(job.module);
    } catch (error) {
      return { stopped: `invalid WebAssembly module: ${error.message}` };
    }
    let exit;
    try {
      const instance = new WebAssembly.Instance(compiled, { wasi_snapshot_preview1: wasi });
      memory = instance.exports.memory;
      if (!(memory instanceof WebAssembly.Memory)) return { stopped: "trap: module does not export its memory" };
      const start = instance.exports._start;
      if (typeof start !== "function") return { stopped: "trap: module does not export _start" };
      start();
      exit = 0;
    } catch (error) {
      if (error instanceof Exit) exit = error.code;
      else if (error instanceof Stop) return { stopped: error.reason };
      else return { stopped: `trap: ${String(error?.message ?? error).split("\n")[0]}` };
    }

    // The files a module leaves are kept only if it exited.
    const directories = [];
    const files = [];
    const walk = (directory, prefix) => {
      for (const [name, node] of sortedEntries(directory)) {
        const path = prefix + name;
        if (node.kind === "dir") {
          directories.push(path);
          walk(node, path + "/");
        } else files.push([path, node.buf.slice(0, node.len)]);
      }
    };
    walk(root, "");
    const join = (parts) => {
      const data = new Uint8Array(parts.reduce((total, part) => total + part.length, 0));
      let at = 0;
      for (const part of parts) {
        data.set(part, at);
        at += part.length;
      }
      return data;
    };
    return { exit, stdout: join(stdout), stderr: join(stderr), directories, files };
  };
}

// --- Gleam interface ---

const toBytes = (bitArray) => {
  const view = BitArray$BitArray$data(bitArray);
  return new Uint8Array(view.buffer, view.byteOffset, view.byteLength);
};
const fromBytes = (bytes) => BitArray$BitArray(bytes, bytes.length * 8, 0);

function toJob(module, args, stdin, directories, files, maxMemory, maxOutput, maxWrite) {
  return {
    module: toBytes(module),
    args: args.toArray(),
    stdin: toBytes(stdin),
    directories: directories.toArray(),
    files: files.toArray().map(([path, bytes]) => [path, toBytes(bytes)]),
    maxMemory,
    maxOutput,
    maxWrite,
  };
}

function fromOutcome(outcome) {
  if (outcome.stopped !== undefined) return Result$Error(outcome.stopped);
  return Result$Ok([
    outcome.exit,
    fromBytes(outcome.stdout),
    fromBytes(outcome.stderr),
    toList(outcome.directories),
    toList(outcome.files.map(([path, bytes]) => [path, fromBytes(bytes)])),
  ]);
}

/// Run in this thread, there is no time limit.
export function runHere(module, args, stdin, directories, files, maxMemory, maxOutput, maxWrite) {
  const job = toJob(module, args, stdin, directories, files, maxMemory, maxOutput, maxWrite);
  return fromOutcome(wasiCore()(job));
}

let workerUrl = null;
function worker() {
  // A Worker made from source, so it is part of a `bun build --compile` binary without another entrypoint.
  workerUrl ??= URL.createObjectURL(
    new Blob(
      [
        `const run = (${wasiCore.toString()})();\n`,
        `self.onmessage = (event) => {\n`,
        `  let outcome;\n`,
        `  try { outcome = run(event.data); } catch (error) { outcome = { failed: String(error?.message ?? error) }; }\n`,
        `  postMessage(outcome);\n`,
        `};\n`,
      ],
      { type: "application/javascript" },
    ),
  );
  return new Worker(workerUrl);
}

/// Run in a Worker that is stopped after `timeout` milliseconds.
export function runInWorker(module, args, stdin, directories, files, maxMemory, maxOutput, maxWrite, timeout) {
  const job = toJob(module, args, stdin, directories, files, maxMemory, maxOutput, maxWrite);
  return new Promise((resolve) => {
    const thread = worker();
    const finish = (outcome) => {
      clearTimeout(timer);
      thread.terminate();
      resolve(outcome.failed !== undefined ? Result$Error(outcome.failed) : fromOutcome(outcome));
    };
    const timer = setTimeout(() => finish({ stopped: `timed out after ${timeout}ms` }), timeout);
    thread.onmessage = (event) => finish(event.data);
    thread.onerror = (event) => {
      event.preventDefault?.();
      finish({ stopped: `trap: ${event.message}` });
    };
    thread.postMessage(job);
  });
}
