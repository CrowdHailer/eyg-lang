// Run after ./bin/compile. Only the loopback test sends HTTP requests.
import { afterEach, beforeEach, expect, test } from "bun:test";
import { execFile } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";

const eyg = join(import.meta.dir, process.platform === "win32" ? "../dist/eyg.exe" : "../dist/eyg");
let home, root;

beforeEach(() => {
  home = mkdtempSync(join(realpathSync(tmpdir()), "eyg-roles-"));
  root = join(home, "project");
  cpSync(join(import.meta.dir, "../../../examples/workspace"), root, { recursive: true });
});
afterEach(() => rmSync(home, { recursive: true }));

async function output(role, code) {
  const args = ["run", "--workspace", root, "--role", role, "-c", code];
  const { stdout } = await promisify(execFile)(eyg, args, {
    cwd: home,
    env: { HOME: home, APPDATA: home, XDG_CONFIG_HOME: home },
    timeout: 5000,
  });
  return stdout;
}

test("worker can edit the project and researcher can only edit plans", async () => {
  const files = dir => `
    let show = match {
      Ok(_) -> { perform StandardOut("ok\\n") }
      Error(reason) -> { perform StandardOut(!string_append(reason, "\\n")) }
    }
    let file = {path: "${dir}/note", contents: !string_to_binary("text")}
    let _ = show(perform MakeDirectory("${dir}"))
    let _ = show(perform WriteFile(file))
    let _ = show(perform AppendFile(file))
    let _ = show(perform ReadDirectory("${dir}"))
    let _ = show(perform ReadFile({path: file.path, offset: 0, limit: 100}))
    show(perform DeleteFile(file.path))`;
  expect(await output("worker", files("/src"))).toBe("ok\n".repeat(6));
  expect(await output("researcher", files("/plans"))).toBe("ok\n".repeat(6));
  for (const dir of ["/plans-old", "/plans/../src"]) {
    expect(await output("researcher", files(dir))).toBe("denied by agent policy\n".repeat(6));
  }
});

test("even the worker cannot alter roles, Git metadata or secret files", async () => {
  mkdirSync(join(root, ".git"));
  for (const path of [".eyg/roles/worker.eyg", ".eyg/env/example.env", ".git/config"]) {
    const file = join(root, path);
    if (path === ".git/config") writeFileSync(file, "original");
    const before = readFileSync(file, "utf8");
    const result = await output("worker", `
      match perform WriteFile({path: "/${path}", contents: !string_to_binary("changed")}) {
        Ok(_) -> { perform StandardOut("wrote") }
        Error(_) -> { perform StandardOut("denied") }
      }`);
    expect(result).toBe("denied");
    expect(readFileSync(file, "utf8")).toBe(before);
  }
});

const request = `let get = {
  method: GET({}), scheme: HTTPS({}), host: "docs.example.com", port: None({}),
  path: "/guide", query: None({}), headers: [], body: !string_to_binary("")
}`;

test("worker allows only plain HTTPS GETs to its two trusted hosts", async () => {
  const decisions = await output("worker", `
    ${request}
    let worker = import "/.eyg/roles/worker.eyg"
    let check = (input) -> {
      match worker.policy.fetch(input) {
        Pass(_) -> { perform StandardOut("pass ") }
        Mock(_) -> { perform StandardOut("deny ") }
      }
    }
    let _ = check(get)
    let _ = check({host: "search.example.com", query: Some("q=eyg"), ..get})
    let _ = check({host: "docs.example.com.invalid", ..get})
    let _ = check({scheme: HTTP({}), ..get})
    let _ = check({port: Some(8443), ..get})
    let _ = check({path: "//other.example.com", ..get})
    let _ = check({method: POST({}), ..get})
    check({headers: [{key: "Host", value: "other.example.com"}], ..get})`);
  expect(decisions).toBe("pass pass " + "deny ".repeat(6));
});

test("only researcher can fetch from an arbitrary HTTP server", async () => {
  const seen = [];
  const server = Bun.serve({
    hostname: "127.0.0.1", port: 0,
    fetch(request) {
      seen.push(new URL(request.url).pathname);
      return new Response(null, { status: 302, headers: { Location: "/next" } });
    },
  });
  try {
    const code = `
      ${request}
      let local = {scheme: HTTP({}), host: "127.0.0.1", port: Some(${server.port}), ..get}
      match perform Fetch(local) {
        Ok(response) -> { perform StandardOut(!int_to_string(response.status)) }
        Error(reason) -> { perform StandardOut(reason) }
      }`;
    expect(await output("worker", code)).toBe("denied by worker policy");
    expect(seen).toEqual([]);
    expect(await output("researcher", code)).toBe("302");
    expect(seen).toEqual(["/guide"]);
  } finally {
    server.stop(true);
  }
});
