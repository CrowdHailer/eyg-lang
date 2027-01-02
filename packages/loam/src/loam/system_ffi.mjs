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

// Build the authenticated request entirely from trusted configuration. Never
// copy caller-controlled headers, request bodies or routing options into it.
export function headerSecret(name, value, url, header) {
  try {
    const target = new URL(url);
    if (
      target.protocol !== "https:" || target.href !== url || target.hash ||
      target.username || target.password ||
      !/^(authorization|x-[a-z0-9-]+)$/i.test(header) ||
      !/^[A-Za-z_][A-Za-z_0-9]*$/.test(name)
    ) {
      throw new Error();
    }
    const prefix = header.toLowerCase() === "authorization" ? "Bearer " : "";
    const headers = new Headers({ [header]: prefix + value });
    return Result$Ok(request => {
      if (request.url === url && request.headers.get(header) === prefix + name) {
        return new Request(url, { headers, redirect: "manual" });
      }
    });
  } catch {
    return Result$Error("Invalid workspace header secret");
  }
}

export function workspaceRequest(build, secrets) {
  try {
    const request = build();
    if (!/^https?:\/\//.test(request.url)) throw new Error();
    if (request.method === "GET" && [...request.headers].length === 1) {
      for (const apply of secrets) {
        const authenticated = apply(request);
        if (authenticated) return Result$Ok(authenticated);
      }
    }
    return Result$Ok(new Request(request, { redirect: "manual" }));
  } catch {
    // Invalid header diagnostics may contain credentials.
    return Result$Error("Invalid workspace request");
  }
}
