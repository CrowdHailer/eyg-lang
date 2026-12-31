// One cooperative host for the EYG programs. Build packages/gleam_cli first.
import { setTimeout as delay } from 'node:timers/promises'
import { checkApplication } from './types.mjs'
import { Ok, toList } from '../../packages/gleam_cli/build/dev/javascript/eyg_cli/gleam.mjs'
import * as dict from '../../packages/gleam_cli/build/dev/javascript/gleam_stdlib/gleam/dict.mjs'
import * as http from '../../packages/gleam_cli/build/dev/javascript/gleam_fetch/gleam/fetch.mjs'
import * as parser from '../../packages/gleam_cli/build/dev/javascript/eyg_parser/eyg/parser.mjs'
import * as expr from '../../packages/gleam_cli/build/dev/javascript/eyg_interpreter/eyg/interpreter/expression.mjs'
import * as v from '../../packages/gleam_cli/build/dev/javascript/eyg_interpreter/eyg/interpreter/value.mjs'
import * as wire from '../../packages/gleam_cli/build/dev/javascript/touch_grass/touch_grass/fetch.mjs'
import * as sleep from '../../packages/gleam_cli/build/dev/javascript/touch_grass/touch_grass/sleep.mjs'

function unwrap(result) {
  if (result instanceof Ok) return result[0]
  throw new Error(`Expected a pure result; got ${result[0]?.[0]?.label ?? result[0]}`)
}

export const evaluate = code => unwrap(expr.execute(unwrap(parser.all_from_string(code)), toList([])))
export function compile(code) {
  const tree = unwrap(parser.all_from_string(code))
  checkApplication(tree)
  return unwrap(expr.execute(tree, toList([])))
}
export const localRequest = port => evaluate(`{
  method: GET({}), scheme: HTTP({}), host: "127.0.0.1", port: Some(${port}),
  path: "/", query: None({}), headers: [], body: !string_to_binary("")
}`)
export const field = (record, key) => unwrap(dict.get(record.fields, key))
const call = (fn, ...args) => expr.call(fn, toList(args.map(arg => [arg, [0, 0]])))
const record = fields => new v.Record(dict.from_list(toList(Object.entries(fields))))
// Use the CLI's Fetch codec. Transport errors are data; a broken request is a
// host failure, reported separately so the owner can distinguish the two.
async function fetchReply(request, signal, transport) {
  const req = http.bitarray_request_to_fetch_request(unwrap(wire.decode(request)))
  try {
    const res = await transport(req, { signal })
    const body = await http.read_bytes_body(http.from_fetch_response(res))
    return body instanceof Ok ? wire.encode(body) : v.error(new v.String('Body read failed'))
  } catch (error) {
    return v.error(new v.String(error.message))
  }
}

// Interpret the entire thunk. Only the final EYG value goes back to the owner,
// even when the job performs multiple effects or transforms their replies.
async function runTask(task, signal, transport, wait) {
  let step = call(task, v.unit())
  while (!(step instanceof Ok)) {
    signal.throwIfAborted()
    const [effect, , env, k] = step[0]
    let reply
    switch (effect.label) {
      case 'Fetch': reply = await fetchReply(effect.value, signal, transport); break
      case 'Sleep':
        await wait(unwrap(sleep.decode(effect.value)), {signal})
        reply = v.unit()
        break
      default: throw new Error(effect.label ?? effect.constructor.name)
    }
    step = expr.resume(reply, env, k)
  }
  return step[0]
}

export function host(program, request, {
  transport = fetch, wait = (ms, options) => delay(ms, undefined, options),
  wake = () => {}, draw = () => {},
} = {}) {
  const active = new Map(), events = []
  let next = 0, ui, closed = false
  let step = call(field(program, 'run'), request)

  function start(task) {
    const ref = new v.Integer(++next)
    const controller = new AbortController()
    active.set(ref.value, controller)
    function deliver(tag, fields) {
      active.delete(ref.value)
      if (closed) return
      // Even a stopped transport may deliver a late result. The library decides
      // whether it still wants it, including results queued before Stop.
      events.push(new v.Tagged(tag, record({ref, ...fields})))
      wake()
    }
    runTask(task, controller.signal, transport, wait).then(
      result => deliver('Reply', {result}),
      error => deliver('Down', {reason: new v.String(error.message)}),
    )
    return ref
  }

  function close() {
    closed = true
    for (const controller of active.values()) controller.abort()
    active.clear()
    events.length = 0
    step = undefined
  }

  function drain() {
    try {
      while (!closed && !(step instanceof Ok)) {
        const [effect, , env, k] = step[0]
        let reply = v.unit()
        switch (effect.label) {
          case 'Start': reply = start(effect.value); break
          case 'Ready':
            if (!events.length) return ui // stay suspended
            reply = new v.LinkedList(toList(events.splice(0)))
            break
          case 'Stop': active.get(effect.value.value)?.abort(); break
          case 'Draw': ui = effect.value; draw(ui); break
          default: throw new Error(effect.label ?? effect.constructor.name)
        }
        step = expr.resume(reply, env, k)
      }
      close()
      return ui
    } catch (error) {
      close()
      throw error
    }
  }

  return {
    key(key) { if (!closed) events.push(new v.Tagged('Key', new v.String(key))) },
    drain, close,
  }
}

async function application(file) {
  const program = compile(await Bun.file(new URL(file, import.meta.url)).text())
  return (request, options) => host(program, request, options)
}

export const base = await application('base.eyg')
export const interrupt = await application('rtic.eyg')
export const mailbox = await application('otp.eyg')
export const signals = await application('signals.eyg')
