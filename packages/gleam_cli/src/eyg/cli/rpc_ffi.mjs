import { createInterface } from "node:readline";
import { Result$Ok, Result$Error } from "../../gleam.mjs";

export function lines() {
  const input = createInterface({ input: process.stdin, crlfDelay: Infinity });
  return input[Symbol.asyncIterator]();
}

export async function nextLine(iterator) {
  const { value, done } = await iterator.next();
  return done ? Result$Error(undefined) : Result$Ok(value);
}
