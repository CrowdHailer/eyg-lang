import eyg/evals/attempt
import eyg/evals/grade
import eyg/evals/helpers
import eyg/evals/recording
import gleam/bit_array
import gleam/http/request
import gleam/http/response
import gleam/list
import gleam/string
import loam/sandbox
import loam/system
import midas/effect
import overlay/llm/stream

/// Reply to each request with the next response.
fn with_replies(work, replies) {
  let network = fn(request: request.Request(BitArray), state) {
    let assert #([next, ..rest], requests) = state
    #(next, #(rest, [request, ..requests]))
  }
  let sandbox =
    sandbox.sandbox() |> sandbox.with_network(network, #(replies, []))
  let assert #(sandbox.Returned(value), sandbox) = sandbox.run(work, sandbox)
  #(value, sandbox)
}

fn body(request: request.Request(BitArray)) {
  let assert Ok(text) = bit_array.to_string(request.body)
  text
}

pub fn one_shot_grades_the_first_call_test() {
  let work = attempt.one_shot(helpers.config(), helpers.sum(), system.fetch)
  let #(attempt, sandbox) = with_replies(work, [helpers.runs("!int_add(1, 2)")])
  assert attempt.Attempt(
      verdict: grade.Passed,
      code: "!int_add(1, 2)",
      loops: [attempt.Loop(grade.Passed, stream.Usage(10, 2))],
      usage: stream.Usage(10, 2),
    )
    == attempt
  let #(_, requests) = sandbox.network_state
  let assert [request] = requests
  assert string.contains(body(request), "Add 1 and 2")
  assert string.contains(body(request), "one call to run")
}

pub fn a_reply_without_a_call_is_a_failure_test() {
  let work = attempt.one_shot(helpers.config(), helpers.sum(), system.fetch)
  let #(attempt, _) = with_replies(work, [helpers.says("It is 3")])
  assert grade.NoProgram("replied: It is 3") == attempt.verdict
}

pub fn a_failing_provider_says_nothing_about_the_model_test() {
  let work = attempt.one_shot(helpers.config(), helpers.sum(), system.fetch)
  let #(attempt, _) = with_replies(work, [Ok(response.Response(500, [], <<>>))])
  let assert grade.Unavailable(_) = attempt.verdict
  let #(attempt, _) =
    with_replies(work, [Error(effect.NetworkError("offline"))])
  let assert grade.Unavailable(_) = attempt.verdict
}

pub fn agentic_grades_the_last_value_test() {
  let work = attempt.agentic(helpers.config(), helpers.sum(), system.fetch)
  let #(attempt, sandbox) =
    with_replies(work, [
      helpers.runs("let _ = perform StandardOut(\"hello\") let"),
      helpers.runs("let _ = perform StandardOut(\"hello\") !int_add(1, 1)"),
      helpers.runs("!int_add(1, 2)"),
      helpers.runs("let"),
      helpers.says("It is 3"),
    ])
  let attempt.Attempt(verdict:, code:, loops:, usage:) = attempt
  assert #(grade.Passed, "!int_add(1, 2)") == #(verdict, code)
  let verdicts = list.map(loops, fn(loop) { grade.label(loop.verdict) })
  assert ["syntax", "wrong", "passed", "syntax"] == verdicts
  // The message at the end is a part of what was used but not a loop.
  let each = stream.Usage(10, 2)
  assert list.repeat(each, 4) == list.map(loops, fn(loop) { loop.usage })
  assert 50 == usage.input
  let #(_, requests) = sandbox.network_state
  // The agent is told what its programs wrote and returned.
  let assert Ok(second) = list.first(list.drop(requests, 2))
  assert string.contains(body(second), "hello")
}

pub fn repair_starts_from_a_mistake_test() {
  let written = recording.program("!int_add(1, 2")
  let work =
    attempt.repair(helpers.config(), helpers.sum(), written, system.fetch)
  let #(attempt, sandbox) =
    with_replies(work, [helpers.runs("!int_add(1, 2)"), helpers.says("done")])
  let attempt.Attempt(verdict:, loops:, usage:, ..) = attempt
  assert grade.Passed == verdict
  // The model did not write the mistake, so it is not a part of the cost.
  assert [attempt.Loop(grade.Passed, stream.Usage(10, 2))] == loops
  assert 20 == usage.input
  let #(_, requests) = sandbox.network_state
  let assert Ok(first) = list.first(requests)
  assert string.contains(body(first), "a bracket is not closed")
}

pub fn an_attempt_the_provider_did_not_finish_has_no_score_test() {
  let work = attempt.agentic(helpers.config(), helpers.sum(), system.fetch)
  let #(attempt, _) =
    with_replies(work, [
      helpers.runs("!int_add(1, 2)"),
      Ok(response.Response(500, [], <<>>)),
    ])
  let assert grade.Unavailable(_) = attempt.verdict
}

pub fn agentic_keeps_changes_to_the_world_test() {
  let ready =
    helpers.ready([
      #("prompt.md", "Get two paths"),
      #("world.eyg", helpers.world),
      #("expected.eyg", "{value: 2, world: 2}"),
    ])
  let work = attempt.agentic(helpers.config(), ready, system.fetch)
  let #(attempt, _) =
    with_replies(work, [
      helpers.runs(helpers.get <> "get(\"/\")"),
      helpers.runs(helpers.get <> "get(\"/\")"),
      helpers.says("done"),
    ])
  assert grade.Passed == attempt.verdict
}

pub fn a_recording_replaces_the_provider_test() {
  let config = helpers.config()
  let recorded =
    recording.or_record("/recordings", 1, config.llm.provider, system.fetch)
  let work = attempt.one_shot(config, helpers.sum(), recorded)
  let #(first, sandbox) = with_replies(work, [helpers.runs("!int_add(1, 2)")])

  // There are no more replies so a request would fail the test.
  let replayed =
    attempt.one_shot(config, helpers.sum(), recording.replay("/recordings", 1))
  let assert #(sandbox.Returned(second), _) = sandbox.run(replayed, sandbox)
  assert first == second

  let other =
    attempt.one_shot(config, helpers.sum(), recording.replay("/recordings", 2))
  let assert #(sandbox.Returned(missing), _) = sandbox.run(other, sandbox)
  let assert grade.Unavailable(_) = missing.verdict
}

pub fn a_recording_does_not_have_the_key_test() {
  let config = helpers.config()
  let recorded =
    recording.or_record("/recordings", 1, config.llm.provider, system.fetch)
  let work = {
    use _ <- system.then(attempt.one_shot(config, helpers.sum(), recorded))
    use files <- system.then(system.read_directory("/recordings"))
    let assert Ok([file]) = files
    system.read_file("/recordings/" <> file)
  }
  let #(content, _) = with_replies(work, [helpers.runs("!int_add(1, 2)")])
  let assert Ok(content) = content
  assert False == string.contains(content, "secret")
}

pub fn a_failure_is_not_recorded_test() {
  let config = helpers.config()
  let recorded =
    recording.or_record("/recordings", 1, config.llm.provider, system.fetch)
  let work = attempt.one_shot(config, helpers.sum(), recorded)
  let #(attempt, sandbox) =
    with_replies(work, [
      Ok(response.Response(500, [], <<>>)),
      helpers.runs("!int_add(1, 2)"),
    ])
  let assert grade.Unavailable(_) = attempt.verdict
  let assert #(sandbox.Returned(attempt), _) = sandbox.run(work, sandbox)
  assert grade.Passed == attempt.verdict
}

pub fn a_busy_provider_is_asked_again_test() {
  let complete = recording.retry(system.fetch, 2)
  let work = attempt.one_shot(helpers.config(), helpers.sum(), complete)
  let busy = Ok(response.Response(429, [], <<>>))
  let #(attempt, _) = with_replies(work, [busy, helpers.runs("!int_add(1, 2)")])
  assert grade.Passed == attempt.verdict
  let #(attempt, _) = with_replies(work, [busy, busy])
  let assert grade.Unavailable(_) = attempt.verdict
  assert [] == attempt.loops
}

pub fn a_provider_is_not_asked_again_when_the_allowance_is_used_test() {
  let complete = recording.retry(system.fetch, 2)
  let work = attempt.one_shot(helpers.config(), helpers.sum(), complete)
  let body = <<
    "{\"error\":\"you have reached your session usage limit\"}":utf8,
  >>
  // There is one reply so a second request would fail the test.
  let #(attempt, _) = with_replies(work, [Ok(response.Response(429, [], body))])
  let assert grade.Unavailable(reason) = attempt.verdict
  assert string.contains(reason, "session usage limit")
}
