import { spawn } from "node:child_process";
import { BitArray$BitArray, Result$Ok, Result$Error } from "../gleam.mjs";

// Runs in a child process, it is passed as source so that it is included in the compiled CLI.
// Reasons do not include messages from the engine, they are different on each host.
function child() {
  // Not `require`, which the bundler renames to a function that does not exist in the child.
  const { readFileSync, writeSync } = process.getBuiltinModule("node:fs");
  const [name, size] = process.argv.slice(-2);
  const received = readFileSync(0);
  const code = received.subarray(0, Number(size));
  const input = received.subarray(Number(size));

  function call() {
    let module;
    try {
      module = new WebAssembly.Module(code);
    } catch {
      return { reason: "invalid WebAssembly module" };
    }
    const [imported] = WebAssembly.Module.imports(module);
    if (imported) {
      return { reason: `module must not have imports, found ${imported.module}.${imported.name}` };
    }
    const kinds = new Map(WebAssembly.Module.exports(module).map((e) => [e.name, e.kind]));
    if (kinds.get("memory") !== "memory") return { reason: "module does not export memory" };
    for (const required of ["alloc", name]) {
      if (kinds.get(required) !== "function") {
        return { reason: `module does not export the function ${required}` };
      }
    }

    let memory, output;
    try {
      const { exports } = new WebAssembly.Instance(module);
      memory = exports.memory;
      const pointer = exports.alloc(input.length) >>> 0;
      // Throws if the memory is too small for the input.
      new Uint8Array(memory.buffer, pointer, input.length).set(input);
      output = exports[name](pointer, input.length);
    } catch {
      return { reason: `${name} trapped` };
    }
    if (typeof output !== "bigint") return { reason: `${name} did not return an i64` };

    const pointer = Number(BigInt.asUintN(32, output >> 32n));
    const length = Number(BigInt.asUintN(32, output));
    // The call can grow memory, which replaces the buffer.
    if (pointer + length > memory.buffer.byteLength) {
      return { reason: `${name} returned output outside of its memory` };
    }
    return { output: new Uint8Array(memory.buffer, pointer, length) };
  }

  const { output, reason } = call();
  // The first byte is 1 when there is output.
  let rest = Buffer.concat([Buffer.from([output ? 1 : 0]), output ?? Buffer.from(reason)]);
  while (rest.length) rest = rest.subarray(writeSync(1, rest));
}

function bytes(bits) {
  if (bits.bitOffset === 0) return bits.rawBuffer.subarray(0, bits.byteSize);
  return Uint8Array.from({ length: bits.byteSize }, (_, i) => bits.byteAt(i));
}

// Bun cannot terminate a worker that is in a WebAssembly loop, a process can always be killed.
export function call(input, timeout) {
  return new Promise((resolve) => {
    const name = input.function;
    const failed = () => resolve(Result$Error(`${name} could not be run`));
    const module = bytes(input.module);
    let child_;
    try {
      child_ = spawn(
        process.execPath,
        ["-e", `(${child})()`, "--", name, String(module.length)],
        // The compiled CLI includes Bun, this variable runs that instead of the CLI.
        // Nothing else from the environment is given to the child.
        { env: { BUN_BE_BUN: "1" }, stdio: ["pipe", "pipe", "ignore"] },
      );
    } catch {
      return failed();
    }

    let expired = false;
    const kill = () => child_.kill("SIGKILL");
    const timer = setTimeout(() => {
      expired = true;
      kill();
    }, timeout);
    // A signal does not run exit handlers by default, which would leave the child running.
    const stop = () => process.exit(143);
    process.once("exit", kill);
    process.once("SIGTERM", stop);
    process.once("SIGHUP", stop);

    const chunks = [];
    child_.stdout.on("data", (chunk) => chunks.push(chunk));
    child_.stdin.on("error", () => {});
    child_.on("error", () => {});
    child_.on("close", (status) => {
      clearTimeout(timer);
      process.off("exit", kill);
      process.off("SIGTERM", stop);
      process.off("SIGHUP", stop);
      if (expired) return resolve(Result$Error(`${name} did not finish in ${timeout}ms`));
      const reply = Buffer.concat(chunks);
      if (status !== 0 || !reply.length) return failed();
      const body = reply.subarray(1);
      resolve(reply[0] ? Result$Ok(BitArray$BitArray(new Uint8Array(body))) : Result$Error(body.toString()));
    });
    child_.stdin.write(module);
    child_.stdin.end(bytes(input.input));
  });
}
