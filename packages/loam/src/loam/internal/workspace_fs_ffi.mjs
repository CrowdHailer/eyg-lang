import fs from "node:fs";
import native from "node:path";
import { Result$Ok, Result$Error, toList } from "../../gleam.mjs";
import { Some, None } from "../../../gleam_stdlib/gleam/option.mjs";
import { cast_error } from "./file_ffi.mjs";

function deny() {
  throw { code: "EACCES" };
}

// Check each component before descending. EYG cannot create links, mounts or
// subprocesses. This assumes no other process races the check and the I/O.
function inspect(target, root, mode) {
  const volume = native.parse(target).root;
  const parts = target.slice(volume.length).split(native.sep).filter(Boolean);
  let current = volume;
  let info = fs.lstatSync(volume);
  let inside = root?.path === volume;
  for (const [index, part] of parts.entries()) {
    const parent = current;
    current = native.join(parent, part);
    const last = index === parts.length - 1;
    info = fs.lstatSync(current, { throwIfNoEntry: false });
    if (!info) {
      if (inside && (mode === "mkdir" || (mode === "write" && last))) return;
      throw { code: "ENOENT" };
    }
    // A second spelling of the workspace must not qualify as a host grant.
    if (mode === "external" && info.dev === root.dev && info.ino === root.ino) deny();
    // Reject other spellings of existing names (e.g. Windows short names).
    if (inside && (process.platform === "win32" || process.platform === "darwin")
        && !fs.readdirSync(parent).includes(part)) deny();
    if (inside && info.dev !== root.dev) deny();
    if (current === root?.path) {
      if (info.dev !== root.dev || info.ino !== root.ino) deny();
      inside = true;
    }
    if (info.isDirectory()) continue;
    if (!info.isFile() || info.nlink !== 1) deny();
    if (!last || mode === "mkdir") throw { code: "ENOTDIR" };
  }
  return info;
}

// Use the nearest marker. Invalid or unreadable markers must never silently
// grant host access. process.cwd() is the physical directory on POSIX.
export function discover() {
  try {
    const cwd = process.cwd();
    let dir = cwd;
    while (true) {
      const marker = fs.lstatSync(native.join(dir, ".eyg"), { throwIfNoEntry: false });
      if (marker) {
        if (!marker.isDirectory()) deny();
        const relative = native.relative(dir, cwd).split(native.sep).join("/");
        return Result$Ok(new Some(rootAt(dir, "/" + relative)));
      }
      const parent = native.dirname(dir);
      if (parent === dir) return Result$Ok(new None());
      dir = parent;
    }
  } catch {
    return Result$Error("Cannot discover workspace. Check the .eyg directory or choose --workspace explicitly.");
  }
}

function rootAt(path, cwd) {
  if (path.split(native.sep).some(p => /^\.(git|eyg)$/i.test(p))) deny();
  const info = inspect(path);
  if (!info.isDirectory()) deny();
  return { path, cwd, dev: info.dev, ino: info.ino };
}

export function open(directory) {
  try {
    return Result$Ok(rootAt(native.resolve(directory), "/"));
  } catch {
    return Result$Error("Cannot open workspace directory (choose a real directory without symlinks)");
  }
}

export const path = root => root.path;
export const cwd = root => root.cwd;

function hidden(parent, name) {
  return /^\.git$/i.test(name) || (/^\.eyg$/i.test(parent) && /^env$/i.test(name));
}

export function access(root, path, mode, run) {
  try {
    // Virtual paths always use /, including on Windows. Never pass a drive,
    // alternate stream, UNC path or parent component to the native resolver.
    if (!path || /[\0\\:]/.test(path)) deny();
    if (mode !== "env" && !path.startsWith("/")) path = root.cwd + "/" + path;
    const parts = path.split("/").filter(p => p && p !== ".");
    if (mode === "env" && (parts[0] !== ".eyg" || parts[1] !== "env" || parts.length < 3)) deny();
    if (!parts.length && mode !== "read") deny();
    for (const [i, part] of parts.entries()) {
      if (part === "..") deny();
      if (process.platform === "win32" && (/[. ]$/.test(part) ||
          /^(con|conin\$|conout\$|prn|aux|nul|com[1-9¹²³]|lpt[1-9¹²³]) *(\.|$)/i.test(part))) deny();
      if (hidden(parts[i - 1], part) && !(mode === "env" && i === 1)) deny();
      if (mode !== "read" && mode !== "env" && /^\.eyg$/i.test(part)) deny();
    }
    const target = native.join(root.path, ...parts);
    const info = inspect(target, root, mode);
    if (path.endsWith("/") && !info?.isDirectory()) throw { code: "ENOTDIR" };
    return run(target, info);
  } catch (error) {
    return Result$Error(cast_error(error.code ?? "EACCES"));
  }
}

export function readDirectory(root, path) {
  return access(root, path, "read", dir => {
    const names = fs.readdirSync(dir).filter(name => !hidden(native.basename(dir), name));
    return Result$Ok(toList(names));
  });
}

export function remove(root, path) {
  return access(root, path, "mutate", (target, info) => {
    if (info.isDirectory()) fs.rmdirSync(target);
    else fs.unlinkSync(target);
    return Result$Ok(undefined);
  });
}

export function readExternal(root, file) {
  try {
    const target = native.resolve(file);
    const relative = native.relative(root.path, target);
    if (!relative.startsWith(".." + native.sep) && !native.isAbsolute(relative)) deny();
    if (!inspect(target, root, "external").isFile()) deny();
    return Result$Ok(fs.readFileSync(target, "utf8"));
  } catch (error) {
    return Result$Error(cast_error(error.code ?? "EACCES"));
  }
}
