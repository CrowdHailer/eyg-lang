import * as fs from "node:fs";
import { Result$Ok, Result$Error } from "../../gleam.mjs";

function attempt(operation) {
  try { return Result$Ok(operation()); }
  catch (error) { return Result$Error(error.code ?? String(error)); }
}

export const lstat = path => attempt(() => fs.lstatSync(path));
export const isDirectory = stats => stats.isDirectory();
export const isFile = stats => stats.isFile();
export const nlink = stats => stats.nlink;
export const mode = stats => stats.mode;
export const mkdir = (path, mode) =>
  attempt(() => { fs.mkdirSync(path, {recursive: true, mode}); });
export const writeExclusive = (path, data, mode) =>
  attempt(() => fs.writeFileSync(path, data, {flag: "wx", mode}));
export const rename = (from, to) => attempt(() => fs.renameSync(from, to));
export const read = path => attempt(() => fs.readFileSync(path, "utf8"));
