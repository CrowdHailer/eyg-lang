// Run after ./bin/compile to exercise the standalone binary, including startup.
import { afterEach, beforeEach, expect, test } from "bun:test";
import { spawnSync } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const eyg = join(import.meta.dir, process.platform === "win32" ? "../dist/eyg.exe" : "../dist/eyg");
const example = join(import.meta.dir, "../../../examples/workspace");
let home, root;

beforeEach(() => {
  home = mkdtempSync(join(realpathSync(tmpdir()), "eyg-workspace-"));
  root = join(home, "project");
  mkdirSync(root);
});
afterEach(() => rmSync(home, { recursive: true }));

function run(...args) {
  return invoke(home, "run", "--workspace", root, ...args);
}

function invoke(cwd, ...args) {
  const result = spawnSync(eyg, args, {
    cwd,
    env: { HOME: home, APPDATA: home, XDG_CONFIG_HOME: home, API_KEY: "ambient" },
    encoding: "utf8",
    timeout: 5000,
  });
  if (result.error) throw result.error;
  return result;
}

function output(...args) {
  const { status, stdout, stderr } = run(...args);
  expect(status, stderr).toBe(0);
  return stdout;
}

test("nearest workspace wins, with virtual CWD and no implicit host fallback", () => {
  cpSync(example, root, { recursive: true });
  const src = join(root, "src");
  mkdirSync(src);
  writeFileSync(join(src, "here.eyg"), `
    match perform CWD({}) {
      Ok(path) -> { perform StandardOut(path) }
      Error(reason) -> { perform StandardOut(reason) }
    }`);
  expect(invoke(src, "run", "here.eyg").stdout).toBe("/src");
  expect(invoke(src, "run", "/demo.eyg").stdout).toBe("unset\n");
  expect(invoke(src, "run", "--role", "client", "--env-file", ".eyg/env/example.env", "../demo.eyg").stdout).toBe("API_KEY\n");
  expect(invoke(src, "signatory", "list").status).toBe(1);
  expect(invoke(src, "chat").status).toBe(1);
  mkdirSync(join(src, ".eyg"));
  expect(invoke(src, "run", "here.eyg").stdout).toBe("/");
  expect(invoke(src, "run", "/demo.eyg").status).toBe(1);
  expect(invoke(src, "run", "--role", "client", "here.eyg").status).toBe(1);
  expect(invoke(src, "--workspace", "..", "run", "/demo.eyg").stdout).toBe("unset\n");
  expect(invoke(src, "--escape", "run", "../demo.eyg").stdout).toBe("ambient\n");
  expect(invoke(home, "run", "project/demo.eyg").stdout).toBe("ambient\n");
  expect(invoke(home, "run", "--env-file", "vars", "project/demo.eyg").stderr).toContain("requires a workspace");
});

test("linked and malformed markers fail closed, explicit escape skips discovery", () => {
  writeFileSync(join(home, "outside.eyg"), 'perform StandardOut("ok")');
  const marker = join(root, ".eyg");
  writeFileSync(marker, "");
  expect(invoke(root, "run", "../outside.eyg").stderr).toContain("Cannot discover");
  rmSync(marker);
  mkdirSync(join(home, "other"));
  symlinkSync(join(home, "other"), marker, "junction");
  expect(invoke(root, "run", "../outside.eyg").stderr).toContain("Cannot discover");
  expect(invoke(root, "--escape", "run", "../outside.eyg").stdout).toBe("ok");
});

test("Bun ignores local startup files even before workspace selection", () => {
  writeFileSync(join(root, "bunfig.toml"), 'logLevel = "bogus"');
  writeFileSync(join(root, ".env"), 'FROM_DOTENV=bad');
  const code = 'match perform Env("FROM_DOTENV") { None(_) -> { perform StandardOut("absent") } Some(value) -> { perform StandardOut(value) } }';
  expect(invoke(root, "run", "-c", code).stdout).toBe("absent");
  mkdirSync(join(root, ".eyg"));
  expect(invoke(root, "run", "-c", code).stdout).toBe("absent");
});

test("absolute source, relative imports and file effects share a virtual root", () => {
  const fixtures = join(import.meta.dir, "../test/fixtures/source_relative");
  cpSync(fixtures, join(root, "src"), { recursive: true });
  // main and its imported helper each assert the content of their own data.txt.
  expect(output("/src/main.eyg")).toBe("");
  expect(output("-c", `
    let _ = match perform CWD({}) {
      Ok(dir) -> { perform StandardOut(dir) }
      Error(_) -> { perform StandardOut("no cwd") }
    }
    match !equal(perform ReadDirectory("/"), Ok([{name: "src", type: Directory({})}])) {
      True(_) -> { perform StandardOut("src") }
      False(_) -> { perform StandardOut("wrong directory") }
    }`)).toBe("/src");
});

test("user cannot import hidden files or reach the parent through a link", () => {
  mkdirSync(join(root, ".eyg/env"), { recursive: true });
  writeFileSync(join(root, ".eyg/env/private.eyg"), '"private"');
  writeFileSync(join(home, "outside.eyg"), '"outside"');
  symlinkSync("../outside.eyg", join(root, "link.eyg"));
  for (const path of ["/.eyg/env/private.eyg", "../outside.eyg", "./link.eyg"]) {
    const result = run("--role", "user", "-c", `perform StandardOut(import "${path}")`);
    expect(result.status).toBe(1);
    expect(result.stdout).toBe("");
    expect(result.stderr).not.toContain(home);
  }
});

test("user cannot execute host programs", () => {
  const result = run("-c", `
    perform Exec({program: "/bin/true", arguments: [], directory: "/", environment: []})`);
  expect(result.status).toBe(1);
  expect(result.stderr).toContain("unhandled effect Exec");
});

test("env files grant values without expansion, including after an asynchronous effect", () => {
  const dir = join(root, ".eyg/env");
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "local"), 'API_KEY="literal $HOME"\nOTHER=hello=world\n');
  const code = `
    let _ = perform Sleep(1)
    let show = (name) -> {
      match perform Env(name) {
        Some(value) -> { perform StandardOut(value) }
        None(_) -> { perform StandardOut("-") }
      }
    }
    let _ = show("API_KEY")
    let _ = show("OTHER")
    show("HOME")`;
  expect(output("-c", code)).toBe("---");
  for (const file of [".eyg/env/local", join(dir, "local")]) {
    expect(output("--env-file", file, "-c", code)).toBe("literal $HOMEhello=world-");
  }
  writeFileSync(join(home, "host.env"), "API_KEY=outside");
  expect(output("--env-file", "host.env", "-c", code)).toBe("outside--");
  symlinkSync(join(home, "host.env"), join(dir, "link"));
  writeFileSync(join(root, "visible"), "API_KEY=visible");
  for (const file of [".eyg/env/link", ".eyg/env/missing", join(root, "visible")]) {
    const result = run("--env-file", file, "-c", code);
    expect(result.status).toBe(1);
    expect(result.stdout).toBe("");
  }
});

test("only explicit variables are visible and the example masks them under --role and --policy", () => {
  cpSync(example, root, { recursive: true });
  const env = ["--env-file", ".eyg/env/example.env"];
  expect(output("demo.eyg")).toBe("unset\n");
  expect(output(...env, "--role", "user", "demo.eyg")).toBe("demo-only\n");
  expect(output(...env, "--role", "client", "demo.eyg")).toBe("API_KEY\n");
  expect(output(...env, "--policy", "/.eyg/policies/client.eyg", "demo.eyg")).toBe("API_KEY\n");
  const outside = join(home, "host.env");
  writeFileSync(outside, "API_KEY=external\n");
  expect(output("--env-file", outside, "demo.eyg")).toBe("external\n");
});

test("imports ignore role ReadFile gates but stay inside the workspace", () => {
  cpSync(example, root, { recursive: true });
  writeFileSync(join(root, "module.eyg"), '"loaded"');
  writeFileSync(join(home, "outside.eyg"), '"outside"');
  mkdirSync(join(root, ".git"));
  writeFileSync(join(root, ".git/hidden.eyg"), '"hidden"');
  writeFileSync(join(root, ".eyg/env/private.eyg"), '"private"');
  const load = path => `let _ = perform Sleep(1) perform StandardOut(import "${path}")`;
  for (const flags of [["--role", "client"], ["--policy", "/.eyg/policies/client.eyg"]]) {
    expect(output(...flags, "-c", load("./module.eyg"))).toBe("loaded");
    for (const path of ["../outside.eyg", "/.git/hidden.eyg", "/.eyg/env/private.eyg"]) {
      const result = run(...flags, "-c", load(path));
      expect(result.status).toBe(1);
      expect(result.stdout).toBe("");
    }
  }
});

function grant(config, directory = root) {
  const dir = join(home, "eyg/workspace", directory.replace(/^([A-Za-z]):/, "$1"));
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "config.json"), JSON.stringify(config));
}

test("host grants apply only to the exact workspace and explicit env files take precedence", () => {
  cpSync(example, root, { recursive: true });
  grant({ allowEnv: ["API_KEY"] }, home);
  expect(output("demo.eyg")).toBe("unset\n");
  grant({ allowEnv: ["API_KEY"] });
  expect(output("demo.eyg")).toBe("ambient\n");
  expect(output("--role", "client", "demo.eyg")).toBe("API_KEY\n");
  expect(output("--env-file", ".eyg/env/example.env", "demo.eyg")).toBe("demo-only\n");
  expect(output("-c", 'match perform Env("HOME") { None(_) -> { perform StandardOut("absent") } Some(_) -> { {} } }')).toBe("absent");
  grant({ allowEnv: "all" });
  expect(run("demo.eyg").status).toBe(1);
});

test("host-managed secrets stay masked for user and for project policies", () => {
  cpSync(example, root, { recursive: true });
  const rule = { env: "API_KEY", url: "https://api.example.com/example", header: "x-api-key" };
  grant({ headerSecrets: [rule] });
  expect(output("demo.eyg")).toBe("API_KEY\n");
  expect(output("--role", "client", "demo.eyg")).toBe("API_KEY\n");
  expect(output("--env-file", ".eyg/env/example.env", "demo.eyg")).toBe("API_KEY\n");
  grant({ headerSecrets: [{ ...rule, url: "http://api.example.com/example" }] });
  expect(run("demo.eyg").status).toBe(1);
});

// Inspect the final fetch request without sending a credential over the network.
test("only an exact single-header GET can redeem a placeholder, redirects stay manual", async () => {
  const { headerSecret, workspaceRequest } = await import("../build/dev/javascript/loam/loam/system_ffi.mjs");
  const url = "https://api.example.com/example";
  const key = { "x-api-key": "KEY" };
  const secret = headerSecret("KEY", "private", url, "x-api-key")[0];
  function prepare(target, headers = key, method = "GET") {
    const request = workspaceRequest(() => new Request(target, { method, headers }), [secret])[0];
    expect(request.redirect).toBe("manual");
    return request.headers.get("x-api-key");
  }
  expect(prepare(url)).toBe("private");
  expect(prepare(url + "?x")).toBe("KEY");
  expect(prepare("https://other.example/example")).toBe("KEY");
  expect(prepare("https://api.example.com:8443/example")).toBe("KEY");
  expect(prepare("http://api.example.com/example")).toBe("KEY");
  expect(prepare(url, { ...key, Host: "other.example" })).toBe("KEY");
  expect(prepare(url, key, "POST")).toBe("KEY");
  expect(prepare(url, { "x-api-key": "other" })).toBe("other");

  const bearer = headerSecret("TOKEN", "private", url, "Authorization")[0];
  const build = () => new Request(url, { headers: { Authorization: "Bearer TOKEN" } });
  const request = workspaceRequest(build, [bearer])[0];
  expect(request.headers.get("authorization")).toBe("Bearer private");
  expect(request.redirect).toBe("manual");
});
