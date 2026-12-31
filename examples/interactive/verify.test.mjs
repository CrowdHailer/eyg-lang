// Uses the built CLI, including the actual interpreter, checker and system driver.
import { expect, test } from 'bun:test';
import { variants } from './scores.mjs';

const cli = [process.execPath, '-e', `
  import {start} from './packages/gleam_cli/build/dev/javascript/eyg_cli/eyg_cli.mjs';
  import {toList} from './packages/gleam_cli/build/dev/javascript/prelude.mjs';
  await start(toList(process.argv.slice(1)));
`];

function command(...args) {
  const p = Bun.spawnSync([...cli, ...args], { timeout: 3000 });
  return { status: p.exitCode, text: p.stdout.toString() + p.stderr.toString() };
}

function execute(code) {
  const result = command('run', '-c', `let result = ${code}
    perform StandardOut(match result { Ok(s) -> { s } Error(reason) -> { reason } })`);
  expect(result.status).toBe(0);
  return result.text;
}

test('empty, duplicate and invalid interests, without a terminal', () => {
  const plan = tasks => `let a = {id: "a", run: (_) -> { "bad" }}
    perform StartInteractive({state: "initial", tasks: ${tasks}, update: (s, x) -> { {state: x, tasks: []} }})`;
  expect(execute(plan('[]'))).toBe('initial');
  expect(execute(plan('[a, a]'))).toContain('Duplicate task id');
  expect(execute(plan('[{id:"invalid",run:1}]'))).toContain('function expected');
  expect(execute(plan('[{id:"key",run:(_) -> {perform NextKey({})}}]'))).toContain('Expected terminal');
});

test('keep a ready action, cancel a queued action, re-use a removed id and rearm a completed slot', () => {
  expect(execute(`let task = (id, value) -> { {id, run: (_) -> { value }} }
    let a = task("a", "A")
    let b = task("b", "B")
    let old = task("c", "old")
    let update = (s, x) -> {
      let state = !string_append(s, x)
      let tasks = match !equal(state, "A") {
        True(_) -> { [task("b", "restarted")] }
        False(_) -> {
          match !equal(state, "AB") {
            True(_) -> { [task("c", "C")] }
            False(_) -> { match !equal(state, "ABC") { True(_) -> { [task("c", "D")] } False(_) -> { [] } } }
          }
        }
      }
      {state, tasks}
    }
    perform StartInteractive({state: "", tasks: [a,b,old], update})`)).toBe('ABCD');
});

test('checker connects state, action and the scoped effect rows', () => {
  const check = (expression, next = '!int_add(s, n)') => command('check', '-c', `
    let task = {id: "t", run: (_) -> { ${expression} }}
    perform StartInteractive({state: 0, tasks: [task], update: (s,n) -> { {state: ${next}, tasks: []} }})`);
  expect(check('let _ = perform Sleep(1) 10').status).toBe(0);
  expect(check('"text"').status).toBe(1);
  expect(check('10', '"wrong state"').status).toBe(1);
  expect(check('perform NextKey(1)', 's').status).toBe(1);
  expect(check('perform Exit(0)', 's').status).toBe(1);
  expect(check('10', 'let _ = perform Sleep(10) s').status).toBe(1);
});

test('headless race cancels the loser; both keeps it and returns ordered results', () => {
  const common = `let wait = import "examples/interactive/wait.eyg"
    let left = (_) -> { let _ = perform Sleep(20) "left" }
    let right = (_) -> { "right" }`;
  for (const [call, expected] of [
    ['wait.race([{id:"a",run:left},{id:"b",run:right}])', 'Some("right")'],
    ['wait.both(left, right)', '{left:Some("left"),right:Some("right")}'],
  ]) {
    const code = `${common} let result = ${call}
      match !equal(result, Ok(${expected})) { True(_) -> { Ok("ok") } False(_) -> { Error("wrong result") } }`;
    expect(command('check', '-c', code).status).toBe(0);
    expect(execute(code)).toBe('ok');
  }
});

async function terminal(args, interact) {
  let output = '';
  const child = Bun.spawn([...cli, ...args], {
    terminal: { cols: 70, rows: 7, data(_, data) { output += data.toString(); } },
  });
  const tty = child.terminal;
  async function until(text) {
    const deadline = Date.now() + 3000;
    while (!output.includes(text)) {
      if (Date.now() >= deadline) throw Error(`Missing ${text} in ${JSON.stringify(output)}`);
      await Bun.sleep(5);
    }
    const end = output.indexOf(text) + text.length;
    const before = output.slice(0, end);
    output = output.slice(end);
    return before;
  }
  try {
    await interact(tty, until);
    expect(await child.exited).toBe(0);
  } finally {
    child.kill();
    tty.close();
  }
}

for (const name of variants) {
  const path = `examples/interactive/${name}.eyg`;
  test(`${name}: type-check invocation, scroll a file, resize, reload and resume`, async () => {
    const checked = command('check', '-c', `let app = import "${path}" app.script([])`);
    expect(checked).toEqual({ status: 0, text: 'Integer\n' });
    await terminal(['script', path, 'README.md'], async (tty, until) => {
      await until('penelopea');
      tty.write('kj\x1b[B');
      await until('Line 3');
      tty.resize(44, 5);
      await until('44x5');
      tty.write('r');
      await until('penelopea');
      tty.write('jj\x1b[A');
      await until('Line 2');
      tty.write('q');
      await until('\x1b[?1049l');
      await until('Stopped at line 2');
    });
  });
}

test('the structural shell lends the terminal to a nested viewer and redraws on return', async () => {
  await terminal(['tui'], async (tty, until) => {
    await until('Write EYG');
    tty.write('\x1b[200~let a = import "examples/interactive/base.eyg" a.tui("../../README.md")\x1b[201~');
    await until('base.eyg');
    // Wait for static imports to resolve before submitting the expression.
    await Bun.sleep(250);
    tty.write('\r');
    await until('penelopea');
    tty.write('jq');
    await until('Ok(2)');
    tty.write('\x11');
  });
});

test('fetch survives input and a timer, cancellation aborts the reload, text is inert', async () => {
  let requests = 0, aborted = false;
  const server = Bun.serve({ hostname: '127.0.0.1', port: 0, async fetch(req) {
    requests++;
    req.signal.addEventListener('abort', () => { aborted = true; });
    await Bun.sleep(800);
    return new Response('first\n\x1b[2Jsecond\nthird');
  }});
  try {
    await terminal(['script', 'examples/interactive/base.eyg', `http:${server.port}`], async (tty, until) => {
      await until('Loading...');
      tty.write('jr');
      tty.resize(52, 7);
      await until('52x7');
      await until('Still loading...');
      await until('first');
      expect(await until('second')).not.toContain('\x1b');
      expect(requests).toBe(1);
      tty.write('j');
      await until('Line 2');
      tty.write('r');
      await until('Loading...');
      for (let i = 0; i < 50 && requests < 2; i++) await Bun.sleep(5);
      expect(requests).toBe(2);
      tty.write('q');
      await until('Stopped at line 1');
    });
    expect(aborted).toBe(true);
  } finally { server.stop(true); }
});
