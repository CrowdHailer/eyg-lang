import fs from "node:fs";
import { Result$Ok, Result$Error } from "../gleam.mjs";

export function hasResponseBody(response) {
  return response.body !== null;
}

export function readStdin() {
  try {
    return Result$Ok(fs.readFileSync(0, "utf8"));
  } catch (error) {
    return Result$Error(`failed to read stdin: ${error.message}`);
  }
}

export function workspaceRequest(build) {
  try {
    const request = build();
    if (!/^https?:\/\//.test(request.url)) throw new Error();
    return Result$Ok(new Request(request, { redirect: "manual" }));
  } catch {
    // Invalid header diagnostics may contain credentials.
    return Result$Error("Invalid workspace request");
  }
}
