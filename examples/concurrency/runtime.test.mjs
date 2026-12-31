import { expect, test } from 'bun:test'
import { base, compile, evaluate, field, host, interrupt, localRequest, mailbox, signals } from './runtime.mjs'

test('one result type per application: bare incompatible results are rejected', () => {
  expect(() => compile(`{run: (_) -> {
    let a = perform Start((_) -> { 42 })
    let b = perform Start((_) -> { "hello" })
    perform Ready({})
  }}`)).toThrow(/type mismatch/)
  expect(() => compile(`{run: (request) -> {
    let a = perform Start((_) -> { perform Fetch(request) })
    let b = perform Start((_) -> { perform Sleep(1) })
    perform Ready({})
  }}`)).toThrow(/type mismatch/)
})

test('the worker result and receiver payload must agree, even for a single worker', () => {
  const source = value => `{run: (_) -> {
    let _ = perform Start((_) -> { Message(${value}) })
    !list_fold(perform Ready({}), "", (event, text) -> {
      match event {
        Reply({result}) -> { match result { Message(s) -> { !string_append(text, s) } } }
        | (_) -> { text }
      }
    })
  }}`
  expect(() => compile(source('"ok"'))).not.toThrow()
  expect(() => compile(source('42'))).toThrow(/type mismatch/)
})

test('a job receives unit and may only use worker effects', () => {
  expect(() => compile('{run: (_) -> { perform Start((n) -> { !int_add(n, 1) }) }}')).toThrow(TypeError)
  expect(() => compile('{run: (_) -> { perform Start((_) -> { perform Ready({}) }) }}')).toThrow(TypeError)
})

test('one thunk can sleep, fetch, and send just its computed return value', async () => {
  const program = compile(`{run: (request) -> {
    let _ = perform Start((_) -> {
      let _ = perform Sleep(1)
      match perform Fetch(request) {
        Ok(response) -> { !int_add(response.status, 10) }
        Error(_) -> { 0 }
      }
    })
    perform Draw(perform Ready({}))
  }}`)
  const {promise, resolve} = Promise.withResolvers()
  const app = host(program, localRequest(1234), {
    transport: async () => new Response('ok', {status: 201}), wake: resolve,
  })
  app.drain()
  await promise
  const replies = app.drain().elements.toArray()
  expect(replies.length).toBe(1)
  expect(field(replies[0].value, 'result').value).toBe(211)
})

// Hold the transport at a known point. Resolving it queues a completion but
// does not dispatch; this makes a key and a reply ready in the same turn.
function setup(host, autoStart = true) {
  const requests = [], frames = [], sleeps = []
  let awake = Promise.withResolvers()
  const app = host(localRequest(1234), {
    draw: ui => frames.push(ui),
    wake() {
      awake.resolve()
      awake = Promise.withResolvers()
    },
    transport(_, {signal}) {
      const {promise, resolve, reject} = Promise.withResolvers()
      requests.push({signal, resolve, reject})
      return promise
    },
    wait(ms, {signal}) {
      const {promise, resolve} = Promise.withResolvers()
      sleeps.push({ms, signal, resolve})
      return promise
    },
  })
  function turn(...keys) {
    keys.forEach(app.key)
    const ui = app.drain()
    return {line: field(ui, 'line').value, data: field(ui, 'data'), ticks: field(ui, 'ticks').value}
  }
  async function reply(index, status = 200) {
    const ready = awake.promise
    requests[index].resolve(new Response('hello', {status}))
    await ready
  }
  async function tick() {
    const ready = awake.promise
    sleeps.at(-1).resolve()
    await ready
  }
  if (autoStart) turn('r')
  return {requests, frames, sleeps, turn, reply, tick, ready: () => awake.promise, close: app.close}
}

for (const [name, host] of Object.entries({base, interrupt, mailbox, signals})) {
  test(`${name}: the clock can finish before the fetch, then tick after it`, async () => {
    const {requests, sleeps, tick, turn, reply, close} = setup(host)
    expect(sleeps[0].ms).toBe(1000)
    expect(requests.length).toBe(1)
    await tick()
    expect(turn('j')).toMatchObject({line: 2, ticks: 1, data: {label: 'Pending'}})
    expect(sleeps.length).toBe(2)
    await reply(0)
    expect(turn().data.label).toBe('Complete')
    await tick()
    expect(turn()).toMatchObject({line: 2, ticks: 2, data: {label: 'Complete'}})
    expect(requests.length).toBe(1)
    close()
  })

  test(`${name}: move while loading, keep the reply across later input`, async () => {
    const {requests, turn, reply} = setup(host)
    expect(turn('j', 'j').line).toBe(3)
    expect(turn().data.label).toBe('Pending')
    await reply(0)
    const {data, line} = turn()
    expect(line).toBe(3)
    expect(data.label).toBe('Complete')
    expect(field(data.value.value, 'status').value).toBe(200)
    expect(turn('j')).toEqual({line: 4, data, ticks: 0})
    expect(requests.length).toBe(1)
  })

  test(`${name}: cancel, reload, ignore late data even if transport ignores abort`, async () => {
    const {requests, turn, reply, tick, sleeps} = setup(host)
    expect(turn('c').data.label).toBe('Cancelled')
    expect(requests[0].signal.aborted).toBe(true)
    expect(sleeps[0].signal.aborted).toBe(false)
    await tick()
    expect(turn()).toMatchObject({ticks: 1, data: {label: 'Cancelled'}})
    turn('r')
    await reply(0)
    expect(turn('j').data.label).toBe('Pending')
    await reply(1, 201)
    expect(field(turn().data.value.value, 'status').value).toBe(201)
  })

  test(`${name}: close aborts both pending effects`, () => {
    const {requests, sleeps, close} = setup(host)
    close()
    expect(requests[0].signal.aborted).toBe(true)
    expect(sleeps[0].signal.aborted).toBe(true)
  })

  test(`${name}: an obsolete success cannot overwrite the new response`, async () => {
    const {turn, reply} = setup(host)
    turn('c', 'r')
    await reply(1, 201)
    expect(field(turn().data.value.value, 'status').value).toBe(201)
    await reply(0, 202)
    expect(field(turn('j').data.value.value, 'status').value).toBe(201)
  })

  test(`${name}: network failure is a Fetch error, not a host failure`, async () => {
    const {requests, turn, ready} = setup(host)
    const delivered = ready()
    requests[0].reject(new Error('offline'))
    await delivered
    const {data} = turn()
    expect(data.label).toBe('Complete')
    expect(data.value.label).toBe('Error')
    expect(data.value.value.value).toBe('offline')
  })
}

test('reply queued before cancel: input priority vs arrival order', async () => {
  for (const [host, expected] of [[interrupt, 'Cancelled'], [mailbox, 'Complete'], [signals, 'Complete']]) {
    const {turn, reply} = setup(host)
    await reply(0)
    expect(turn('c').data.label).toBe(expected)
  }
})

test('RTIC: one active instance, even when input arrives before first dispatch', () => {
  const {requests, turn, close} = setup(interrupt)
  turn('r', 'r')
  expect(requests.length).toBe(1)
  turn('c', 'r', 'r')
  expect(requests.length).toBe(2)
  close()
})

test('OTP: replace a reference without stopping the first operation', async () => {
  const {requests, turn, reply} = setup(mailbox)
  turn('r')
  expect(requests.length).toBe(2)
  expect(requests[0].signal.aborted).toBe(false)
  await reply(1, 201)
  await reply(0, 202)
  expect(field(turn().data.value.value, 'status').value).toBe(201)
})

test('OTP: selective receive skips the fetch but continues processing ticks', async () => {
  const {turn, reply, tick} = setup(mailbox)
  turn('p')
  await reply(0)
  await tick()
  expect(turn('j')).toMatchObject({ticks: 1, data: {label: 'Pending'}})
  const {line, data} = turn('p')
  expect(line).toBe(2)
  expect(data.label).toBe('Complete')
})

test('OTP: a reply already in the mailbox cannot overwrite a newer request', async () => {
  const {turn, reply} = setup(mailbox)
  turn('p')
  await reply(0)
  expect(turn('r', 'p').data.label).toBe('Pending')
  await reply(1, 201)
  expect(field(turn().data.value.value, 'status').value).toBe(201)
})

test('OTP: failure before sending becomes Down and the owner keeps taking input', async () => {
  // Invalid request: decoding fails before the HTTP transport starts.
  const {promise, resolve} = Promise.withResolvers()
  const app = mailbox(evaluate('{}'), {wake: resolve})
  app.key('r')
  app.drain()
  await promise
  app.key('j')
  const ui = app.drain()
  expect(field(ui, 'data').label).toBe('Failed')
  expect(field(ui, 'line').value).toBe(2)
  app.close()
})

test('signals: hidden data does not redraw, is retained and becomes a dependency again', async () => {
  const {frames, turn, reply} = setup(signals)
  expect(turn('v').data.label).toBe('Hidden')
  const hidden = frames.length
  await reply(0)
  turn()
  expect(frames.length).toBe(hidden)
  expect(turn('v').data.label).toBe('Complete')
  turn('r')
  await reply(1, 201)
  expect(field(turn().data.value.value, 'status').value).toBe(201)
  expect(frames.length).toBe(hidden + 3)
})

test('signals: three moves in one batch draw the resulting position once', () => {
  const {turn, frames, close} = setup(signals)
  const before = frames.length
  expect(turn('j', 'j', 'j').line).toBe(4)
  expect(frames.length).toBe(before + 1)
  close()
})

test('signals: replacing the resource stops the old operation', () => {
  const {turn, requests, close} = setup(signals)
  turn('r')
  expect(requests.length).toBe(2)
  expect(requests[0].signal.aborted).toBe(true)
  close()
})

// Use the offline slide data as integration test vectors. A and B map to
// HTTP operations in order of appearance, independently of the clock IDs.
const deck = await Bun.file(new URL('../../guides/coordination.html', import.meta.url)).text()
const schedules = JSON.parse(deck.match(/id="schedules">([\s\S]*?)<\/script>/)[1])
for (const {name, turns} of schedules) {
  test(`presentation: ${name}`, async () => {
    for (const [i, program] of [mailbox, interrupt, signals].entries()) {
      const app = setup(program, false)
      const refs = new Map()
      let ticks = 0
      try {
        for (const [batch, line, ...outcomes] of turns) {
          const keys = []
          for (const event of batch) {
            const index = 'AB'.indexOf(event)
            if (event === 't') { await app.tick(); ticks++ }
            else if (index === -1) keys.push(event)
            else if (app.requests[index]) await app.reply(index, 200 + index)
          }
          const ui = app.turn(...keys)
          let actual = ui.data.label
          if (actual === 'Pending') {
            const ref = ui.data.value.value
            // A fetch can start and be cancelled in one turn, before any draw.
            if (!refs.has(ref)) refs.set(ref, 'AB'[app.requests.length - 1])
            actual += ' ' + refs.get(ref)
          }
          if (actual === 'Complete') actual += ' ' + 'AB'[field(ui.data.value.value, 'status').value - 200]
          expect([ui.line, ui.ticks, actual]).toEqual([line, ticks, outcomes[i]])
        }
      } finally { app.close() }
    }
  })
}
