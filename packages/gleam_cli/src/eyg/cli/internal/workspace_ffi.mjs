import { parseEnv as parse } from "node:util";
import { Result$Ok, Result$Error, toList } from "../../../gleam.mjs";

export function parseEnv(text) {
  try {
    return Result$Ok(toList(Object.entries(parse(text))));
  } catch {
    return Result$Error("Invalid --env-file");
  }
}
