// The example runner's signature. Each checked application gets a fresh t.
import { toList } from '../../packages/gleam_cli/build/dev/javascript/eyg_cli/gleam.mjs'
import * as infer from '../../packages/gleam_cli/build/dev/javascript/eyg_analysis/eyg/analysis/inference/levels_j/contextual.mjs'
import * as binding from '../../packages/gleam_cli/build/dev/javascript/eyg_analysis/eyg/analysis/type_/binding.mjs'
import * as debug from '../../packages/gleam_cli/build/dev/javascript/eyg_analysis/eyg/analysis/type_/binding/debug.mjs'
import * as t from '../../packages/gleam_cli/build/dev/javascript/eyg_analysis/eyg/analysis/type_/isomorphic.mjs'
import * as http from '../../packages/gleam_cli/build/dev/javascript/touch_grass/touch_grass/fetch.mjs'
import * as sleep from '../../packages/gleam_cli/build/dev/javascript/touch_grass/touch_grass/sleep.mjs'

const effects = rows => infer.with_effects(infer.pure(), toList(rows)).eff
const record = fields => t.record(toList(Object.entries(fields)))
const ref = t.Type$Integer$const
const worker = effects([
  ['Fetch', [http.lift(), http.lower()]],
  ['Sleep', [sleep.lift(), sleep.lower()]],
])

export function checkApplication(tree) {
  const context = infer.pure()
  const [message, b1] = binding.mono(context.level, context.bindings)
  const [view, b2] = binding.mono(context.level, b1)
  const [output, bindings] = binding.mono(context.level, b2)
  // Without this shared variable Start and Ready would be unrelated labels.
  const task = new t.Fun(t.unit, worker, message)
  const event = t.union(toList([
    ['Key', t.Type$String$const],
    ['Reply', record({ref, result: message})],
    ['Down', record({ref, reason: t.Type$String$const})],
  ]))
  const owner = effects([
    ['Start', [task, ref]],
    ['Ready', [t.unit, new t.List(event)]],
    ['Stop', [ref, t.unit]],
    ['Draw', [view, t.unit]],
  ])
  const expected = record({run: new t.Fun(http.lift(), owner, output)})
  const check = infer.check(infer.with_expected_type(context.withFields({bindings}), expected), tree)
  if (!(check instanceof infer.Done)) throw new Error('The examples must be self-contained')
  const errors = infer.all_errors(check[0]).toArray()
  if (errors.length) {
    throw new TypeError(errors.map(([span, reason]) => `${span}: ${debug.render_reason(reason)}`).join('\n'))
  }
}
