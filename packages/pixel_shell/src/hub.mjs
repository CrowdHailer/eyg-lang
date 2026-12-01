import {BitArray} from './gleam.mjs';
import {sha256} from '@noble/hashes/sha256';

export const digest = bytes => new BitArray(sha256(bytes.rawBuffer));
let next = 0;
const pending = new Map();
export function read(path, then) {
  const id = ++next;
  pending.set(id, then);
  Android.hubRead(id, path);
}
export function complete(id, status, text, state) {
  const then = pending.get(id);
  pending.delete(id);
  return then ? then(status, text)(state) : state;
}
