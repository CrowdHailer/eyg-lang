import * as fs from "node:fs";
import { join } from "node:path";

// Error numbers from WASI Preview 1.
const SUCCESS = 0;
const EACCES = 2;
const EBADF = 8;
const EEXIST = 20;
const EILSEQ = 25;
const EINVAL = 28;
const EIO = 29;
const EISDIR = 31;
const ELOOP = 32;
const ENOENT = 44;
const ENOTDIR = 54;
const ENOTSUP = 58;
const ENOTCAPABLE = 76;

// Error numbers for the errors from the host.
const HOST_ERRORS = {
  EACCES, EBADF, EEXIST, EINVAL, EIO, EISDIR, ELOOP, ENOENT, ENOTDIR, ENOTSUP,
  EBUSY: 10, EDQUOT: 19, EFBIG: 22, EMFILE: 33, EMLINK: 34, ENAMETOOLONG: 37, ENFILE: 41, ENOSPC: 51,
  ENOTEMPTY: 55, EPERM: 63, EROFS: 69, ETXTBSY: 74, EXDEV: 75,
};

// File types from WASI Preview 1.
const DIRECTORY = 3;
const REGULAR_FILE = 4;
const SYMBOLIC_LINK = 7;

const FOLLOW = 1;
const MAX_LINKS = 40;
// The directory is always the first descriptor after stdin, stdout and stderr.
const ROOT = 3;

class Errno {
  constructor(number) {
    this.number = number;
  }
}

function fail(number) {
  throw new Errno(number);
}

function errno(reason) {
  if (reason instanceof Errno) return reason.number;
  const code = reason?.code;
  if (typeof code === "string" && /^E[A-Z0-9]+$/.test(code)) return HOST_ERRORS[code] ?? EIO;
  // Not from the file system, for example a pointer outside of memory.
  throw reason;
}

function filetype(stat) {
  if (stat.isDirectory()) return DIRECTORY;
  if (stat.isFile()) return REGULAR_FILE;
  if (stat.isSymbolicLink()) return SYMBOLIC_LINK;
  return 0;
}

// The WASI functions for working with the files in a directory.
// Every path is resolved one part at a time, so that links are never followed out of the directory.
export function files(directory, { slice, view, transfer, setU32 }) {
  const root = fs.realpathSync(directory);
  if (!fs.statSync(root).isDirectory()) throw new Error("not a directory");

  // Directories are kept as the list of names below the root, none of which are links.
  const open = new Map([[ROOT, { names: [], entries: undefined }]]);
  const host = (names) => join(root, ...names);

  function insert(descriptor) {
    let fd = ROOT;
    while (open.has(fd)) fd++;
    open.set(fd, descriptor);
    return fd;
  }
  const descriptor = (fd) => open.get(fd) ?? fail(EBADF);
  function file(fd) {
    const found = descriptor(fd);
    return found.names ? fail(EISDIR) : found;
  }
  const folder = (fd) => descriptor(fd).names ?? fail(ENOTDIR);

  function text(at, length) {
    let decoded;
    // Copy as some hosts do not decode from memory that can grow.
    const bytes = slice(at, length).slice();
    try {
      decoded = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes);
    } catch {
      fail(EILSEQ);
    }
    return decoded.includes("\0") ? fail(EINVAL) : decoded;
  }

  function lstat(names) {
    return fs.lstatSync(host(names), { bigint: true });
  }

  // The names below the root for a path, the last name does not need to exist.
  function resolve(fd, at, length, follow) {
    const path = text(at, length);
    if (path === "") fail(ENOENT);
    let names = [...folder(fd)];
    let links = 0;
    let parts = split(path);
    while (parts.length > 0) {
      const part = parts.shift();
      if (part === "..") {
        if (names.length === 0) fail(ENOTCAPABLE);
        names.pop();
        continue;
      }
      if (part === ".") continue;
      // These separate paths on Windows.
      if (process.platform === "win32" && /[\\:]/.test(part)) fail(ENOTCAPABLE);
      const last = parts.length === 0;
      const next = [...names, part];
      let stat;
      try {
        stat = lstat(next);
      } catch (reason) {
        if (last && reason.code === "ENOENT") return next;
        throw reason;
      }
      if (stat.isSymbolicLink() && (follow || !last)) {
        if (++links > MAX_LINKS) fail(ELOOP);
        const target = fs.readlinkSync(host(next));
        if (/^[\\/]|^[A-Za-z]:/.test(target)) fail(ENOTCAPABLE);
        parts = [...split(target), ...parts];
        continue;
      }
      if (!last && !stat.isDirectory()) fail(ENOTDIR);
      names = next;
    }
    return names;
  }

  // As `resolve`, for changing an entry, which cannot be the root.
  function entry(fd, at, length) {
    const names = resolve(fd, at, length, false);
    return names.length === 0 ? fail(EINVAL) : host(names);
  }

  function writeStat(at, stat) {
    slice(at, 64).fill(0);
    const to = view();
    at = at >>> 0;
    to.setBigUint64(at, BigInt.asUintN(64, stat.dev), true);
    to.setBigUint64(at + 8, BigInt.asUintN(64, stat.ino), true);
    to.setUint8(at + 16, filetype(stat));
    to.setBigUint64(at + 24, stat.nlink, true);
    to.setBigUint64(at + 32, stat.size, true);
    // Compilers compare the times to find what has changed.
    to.setBigUint64(at + 40, BigInt.asUintN(64, stat.atimeNs), true);
    to.setBigUint64(at + 48, BigInt.asUintN(64, stat.mtimeNs), true);
    to.setBigUint64(at + 56, BigInt.asUintN(64, stat.ctimeNs), true);
    return SUCCESS;
  }

  function times(stat, atime, mtime, flags) {
    const pick = (given, current, set, now) => {
      if (flags & now) return Date.now() / 1000;
      return Number(flags & set ? BigInt.asUintN(64, given) : current) / 1e9;
    };
    return [pick(atime, stat.atimeNs, 1, 2), pick(mtime, stat.mtimeNs, 4, 8)];
  }

  function writeAll(fd, buffer, position) {
    let done = 0;
    while (done < buffer.length) {
      done += fs.writeSync(fd, buffer, done, buffer.length - done, position + done);
    }
    return done;
  }
  const size = (fd) => fs.fstatSync(fd).size;

  const functions = {
    fd_prestat_get(fd, at) {
      // Programs ask for each descriptor in turn until there is an error.
      if (fd !== ROOT) return EBADF;
      setU32(at, 0);
      setU32(at + 4, 1);
      return SUCCESS;
    },
    fd_prestat_dir_name(fd, at, length) {
      if (fd !== ROOT) return EBADF;
      if (length < 1) return EINVAL;
      slice(at, 1)[0] = "/".charCodeAt(0);
      return SUCCESS;
    },
    fd_fdstat_get(fd, at) {
      // Stdin, stdout and stderr are not terminals and have an unknown type.
      const found = fd >= 0 && fd < ROOT ? undefined : descriptor(fd);
      slice(at, 24).fill(0);
      const to = view();
      at = at >>> 0;
      if (found) to.setUint8(at, found.names ? DIRECTORY : REGULAR_FILE);
      to.setUint16(at + 2, found?.append ? 1 : 0, true);
      to.setBigUint64(at + 8, 0xffffffffffffffffn, true);
      to.setBigUint64(at + 16, 0xffffffffffffffffn, true);
      return SUCCESS;
    },
    fd_fdstat_set_flags(fd, flags) {
      file(fd).append = (flags & 1) !== 0;
      return SUCCESS;
    },
    fd_filestat_get(fd, at) {
      const found = descriptor(fd);
      const stat = found.names ? lstat(found.names) : fs.fstatSync(found.fd, { bigint: true });
      return writeStat(at, stat);
    },
    fd_filestat_set_size(fd, length) {
      fs.ftruncateSync(file(fd).fd, Number(length));
      return SUCCESS;
    },
    fd_filestat_set_times(fd, atime, mtime, flags) {
      const found = file(fd);
      const stat = fs.fstatSync(found.fd, { bigint: true });
      fs.futimesSync(found.fd, ...times(stat, atime, mtime, flags));
      return SUCCESS;
    },
    fd_close(fd) {
      const found = descriptor(fd);
      open.delete(fd);
      if (!found.names) fs.closeSync(found.fd);
      return SUCCESS;
    },
    fd_read(fd, list, count, total) {
      const found = file(fd);
      return transfer(list, count, total, (buffer) => {
        const length = fs.readSync(found.fd, buffer, 0, buffer.length, found.position);
        found.position += length;
        return length;
      });
    },
    fd_pread(fd, list, count, offset, total) {
      const found = file(fd);
      let position = Number(offset);
      return transfer(list, count, total, (buffer) => {
        const length = fs.readSync(found.fd, buffer, 0, buffer.length, position);
        position += length;
        return length;
      });
    },
    fd_write(fd, list, count, total) {
      const found = file(fd);
      if (found.append) found.position = size(found.fd);
      return transfer(list, count, total, (buffer) => {
        const length = writeAll(found.fd, buffer, found.position);
        found.position += length;
        return length;
      });
    },
    fd_pwrite(fd, list, count, offset, total) {
      const found = file(fd);
      let position = Number(offset);
      return transfer(list, count, total, (buffer) => {
        const length = writeAll(found.fd, buffer, position);
        position += length;
        return length;
      });
    },
    fd_seek(fd, offset, whence, at) {
      const found = file(fd);
      if (whence < 0 || whence > 2) return EINVAL;
      const from = [0, found.position, whence === 2 ? size(found.fd) : 0][whence];
      const position = from + Number(offset);
      if (position < 0) return EINVAL;
      found.position = position;
      view().setBigUint64(at >>> 0, BigInt(position), true);
      return SUCCESS;
    },
    fd_tell(fd, at) {
      view().setBigUint64(at >>> 0, BigInt(file(fd).position), true);
      return SUCCESS;
    },
    fd_sync(fd) {
      fs.fsyncSync(file(fd).fd);
      return SUCCESS;
    },
    fd_datasync(fd) {
      fs.fdatasyncSync(file(fd).fd);
      return SUCCESS;
    },
    fd_advise(fd) {
      file(fd);
      return SUCCESS;
    },
    // Each entry is 24 bytes followed by its name, one that does not fit is cut short.
    // The program calls again from the last entry that it read, until the buffer is not filled.
    fd_readdir(fd, at, length, cookie, used) {
      const names = folder(fd);
      const found = descriptor(fd);
      // Keep the same list between calls, as programs remove entries while reading.
      if (cookie === 0n || !found.entries) {
        const children = fs.readdirSync(host(names), { withFileTypes: true });
        found.entries = [
          { name: ".", type: DIRECTORY },
          { name: "..", type: DIRECTORY },
          ...children.map((child) => ({ name: child.name, type: filetype(child) })),
        ];
      }
      const buffer = slice(at, length);
      let filled = 0;
      for (let i = Number(cookie); i < found.entries.length && filled < buffer.length; i++) {
        const { name, type } = found.entries[i];
        const encoded = new TextEncoder().encode(name);
        const bytes = new Uint8Array(24 + encoded.length);
        const header = new DataView(bytes.buffer);
        header.setBigUint64(0, BigInt(i + 1), true);
        // The inode, at 8, is left as zero. A program that needs it asks for the filestat.
        header.setUint32(16, encoded.length, true);
        header.setUint8(20, type);
        bytes.set(encoded, 24);
        const part = bytes.subarray(0, buffer.length - filled);
        buffer.set(part, filled);
        filled += part.length;
      }
      setU32(used, filled);
      return SUCCESS;
    },
    path_open(fd, lookup, path, length, options, rights, _inheriting, flags, at) {
      const create = (options & 1) !== 0;
      const directory = (options & 2) !== 0;
      const exclusive = (options & 4) !== 0;
      const truncate = (options & 8) !== 0;
      const read = (rights & 2n) !== 0n;
      const write = (rights & 64n) !== 0n;
      const names = resolve(fd, path, length, (lookup & FOLLOW) !== 0);
      let stat;
      try {
        stat = lstat(names);
      } catch (reason) {
        if (reason.code !== "ENOENT" || !create || directory) throw reason;
      }
      if (stat) {
        if (create && exclusive) return EEXIST;
        if (stat.isSymbolicLink()) return ELOOP;
        if (stat.isDirectory()) {
          if (write || create || truncate) return EISDIR;
          setU32(at, insert({ names, entries: undefined }));
          return SUCCESS;
        }
        if (directory) return ENOTDIR;
        // Opening a pipe or device can block or have effects outside of the directory.
        if (!stat.isFile()) return EACCES;
      }
      const { O_RDONLY, O_WRONLY, O_RDWR, O_CREAT, O_EXCL, O_TRUNC, O_NOFOLLOW = 0 } = fs.constants;
      const mode =
        (write || truncate ? (read ? O_RDWR : O_WRONLY) : O_RDONLY) |
        (create ? O_CREAT : 0) |
        (exclusive ? O_EXCL : 0) |
        (truncate ? O_TRUNC : 0) |
        O_NOFOLLOW;
      const opened = fs.openSync(host(names), mode, 0o666);
      setU32(at, insert({ fd: opened, position: 0, append: (flags & 1) !== 0 }));
      return SUCCESS;
    },
    path_filestat_get(fd, lookup, path, length, at) {
      return writeStat(at, lstat(resolve(fd, path, length, (lookup & FOLLOW) !== 0)));
    },
    path_filestat_set_times(fd, lookup, path, length, atime, mtime, flags) {
      const names = resolve(fd, path, length, (lookup & FOLLOW) !== 0);
      fs.lutimesSync(host(names), ...times(lstat(names), atime, mtime, flags));
      return SUCCESS;
    },
    path_create_directory(fd, path, length) {
      // The name of a new directory can end with a separator.
      const bytes = slice(path, length);
      while (length > 1 && bytes[length - 1] === "/".charCodeAt(0)) length--;
      const names = resolve(fd, path, length, false);
      if (names.length === 0) return EEXIST;
      fs.mkdirSync(host(names));
      return SUCCESS;
    },
    path_remove_directory(fd, path, length) {
      fs.rmdirSync(entry(fd, path, length));
      return SUCCESS;
    },
    path_unlink_file(fd, path, length) {
      const target = entry(fd, path, length);
      if (fs.lstatSync(target).isDirectory()) return EISDIR;
      fs.unlinkSync(target);
      return SUCCESS;
    },
    path_rename(fd, path, length, toFd, toPath, toLength) {
      fs.renameSync(entry(fd, path, length), entry(toFd, toPath, toLength));
      return SUCCESS;
    },
    path_link(fd, lookup, path, length, toFd, toPath, toLength) {
      const names = resolve(fd, path, length, (lookup & FOLLOW) !== 0);
      // A new link to a symbolic link could change where it leads.
      if (lstat(names).isSymbolicLink()) return ENOTSUP;
      fs.linkSync(host(names), entry(toFd, toPath, toLength));
      return SUCCESS;
    },
    path_readlink(fd, path, length, at, size, used) {
      const target = fs.readlinkSync(host(resolve(fd, path, length, false)));
      const encoded = new TextEncoder().encode(target).subarray(0, size >>> 0);
      slice(at, encoded.length).set(encoded);
      setU32(used, encoded.length);
      return SUCCESS;
    },
    // A link would be followed by other programs that are not limited to the directory.
    path_symlink: () => ENOTSUP,
  };

  for (const [name, run] of Object.entries(functions)) {
    functions[name] = (...args) => {
      try {
        return run(...args);
      } catch (reason) {
        return errno(reason);
      }
    };
  }

  function close() {
    for (const found of open.values()) {
      if (!found.names) fs.closeSync(found.fd);
    }
    open.clear();
  }
  return { functions, close };
}

function split(path) {
  const parts = path.split("/").filter((part) => part !== "");
  // A path that ends with a separator must be a directory.
  if (path.endsWith("/")) parts.push(".");
  return parts;
}
