import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding/error
import eyg/hub/cache
import eyg/ir/cid
import eyg/ir/dag_json
import eyg/ir/tree as ir
import gleam/crypto
import gleam/dict
import gleam/http/response
import gleam/list
import gleam/option.{None, Some}
import midas/continuation
import morph/editable
import morph/manipulation
import morph/picker
import multiformats/cid/v1
import ogre/origin
import pal/system
import website/routes/documentation/state.{State}

pub fn analyse_web_effect_test() {
  let source = ir.call(ir.perform("Alert"), [ir.string("hi")])
  let state = with_source(source)
  let assert [] = errors(state)
}

pub fn analyse_reference_test() {
  let lib = ir.record([#("count", ir.integer(43))])
  let cid = cid_from_tree(lib)

  let source = ir.get(ir.reference(cid), "count")
  let state = with_source(source)
  let assert [#([0], reason)] = errors(state)
  assert error.MissingReference(ir.Content(cid)) == reason
  let assert #(_context, [_pull, effect]) =
    state.flush_cache(state.cache, origin.https("eyg.test"))
  let assert system.Fetch(_request, resume:) = effect
  let assert system.Hash(_algorithm, bytes, resume:) =
    resume(Ok(module_response(lib)))
  let assert system.Done(message) = resume(crypto.hash(crypto.Sha256, bytes))
  let #(state, _effects) = state.update(state, message)

  let assert [] = errors(state)
}

pub fn init_collection_fetches_pinned_module_test() {
  let cid = cid_from_tree(ir.record([#("count", ir.integer(43))]))
  let state = with_source(ir.get(ir.release("counter", 1, cid), "count"))

  let #(_, actions) = cache.flush(state.cache)
  assert list.contains(actions, cache.FetchModule(cid))
}

pub fn insert_reference_test() {
  let lib = ir.record([#("user", ir.string("Bill"))])
  let cid = cid_from_tree(lib)

  let state = with_source(ir.vacant())
  let assert [#([], reason)] = errors(state)
  assert error.Todo == reason
  let assert #(state, []) = state.update(state, state.UserPressedKey("#"))
  let assert state.Manipulating(input: manipulation.PickCid(..), ..) =
    state.mode
  let message = state.PickerMessage(picker.Decided(v1.to_string(cid)))
  let assert #(state, [_pull, effect]) = state.update(state, message)
  let assert [#([], reason)] = errors(state)
  assert error.MissingReference(ir.Content(cid)) == reason
  let assert system.Fetch(_request, resume:) = effect
  let assert system.Hash(_algorithm, bytes, resume:) =
    resume(Ok(module_response(lib)))
  let assert system.Done(message) = resume(crypto.hash(crypto.Sha256, bytes))
  let assert #(state, []) = state.update(state, message)
  let assert [] = errors(state)
}

fn errors(state) {
  let State(examples:, ..) = state
  let assert Ok(buffer) = dict.get(examples, "default")
  let assert Some(analysis) = buffer.analysis
  infer.all_errors(analysis)
}

fn with_source(source) {
  let sources = [#("default", editable.from_annotated(source))]

  let #(examples, cache) = state.init_collection(sources, cache.ready())

  let mode = state.Navigating(id: "default", failure: None)
  let state =
    State(
      mode:,
      examples:,
      origin: origin.https("eyg.test"),
      cache: cache,
      counter: 0,
      // spotless_origin: origin.https("spotless.test"),
      tokens: dict.new(),
    )
  state
}

fn module_response(source) {
  let body = dag_json.to_block(source)
  response.new(200)
  |> response.set_body(body)
}

fn hash_sha256(bytes) {
  continuation.return(crypto.hash(crypto.Sha256, bytes))
}

pub fn cid_from_block(bytes: BitArray) -> v1.Cid {
  cid.from_block(bytes, hash_sha256)(fn(x) { x })
}

pub fn cid_from_tree(source: ir.Node(_)) -> v1.Cid {
  cid.from_tree(source, hash_sha256)(fn(x) { x })
}
