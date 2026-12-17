import gleam/dict
import gleam/option.{None, Some}
import overlay/llm/chat
import overlay/llm/tool
import overlay/session as s

fn call(id) {
  tool.Call(id, tool.FunctionCall("run", dict.new()))
}

pub fn batch_and_queues_test() {
  let assert #(a, Some(s.Fetch(id))) = s.update(s.new(), s.Prompt("go"), 1)
  let completion = chat.Completion("", "", [call("a"), call("b")])
  let assert #(a, Some(s.Execute(first, _))) =
    s.update(a, s.Completed(id, Ok(completion)), 2)
  let #(a, _) = s.update(a, s.Enqueue(s.FollowUp, "later"), 3)
  let #(a, _) = s.update(a, s.Enqueue(s.Steering, "now"), 4)
  let assert #(a, Some(s.Execute(second, b))) =
    s.update(a, s.Returned(first, tool.Return("A", [])), 5)
  assert b.id == "b"
  assert s.pending(a, s.Steering) == ["now"]
  let assert #(a, Some(s.Fetch(next))) =
    s.update(a, s.Returned(second, tool.Return("B", [])), 6)
  assert s.pending(a, s.Steering) == []
  assert s.pending(a, s.FollowUp) == ["later"]
  let assert #(a, Some(s.Fetch(last))) =
    s.update(a, s.Completed(next, Ok(chat.fresh())), 7)
  let #(a, _) = s.update(a, s.Completed(last, Ok(chat.fresh())), 8)
  assert s.state(a) == s.Idle
  let assert [
    chat.UserMessage("go", _),
    _,
    chat.ToolResultMessage("a", "A", _),
    chat.ToolResultMessage("b", "B", _),
    chat.UserMessage("now", _),
    _,
    chat.UserMessage("later", _),
    _,
  ] = s.history(a)
}

pub fn stream_and_late_reply_test() {
  let assert #(a, Some(s.Fetch(id))) = s.update(s.new(), s.Prompt("go"), 1)
  let #(cursor, _) = s.poll(a, s.beginning, False)
  let chunk = chat.Completion("", "hi", [])
  let #(a, _) = s.update(a, s.Chunk(id, chunk), 2)
  let #(a, _) = s.update(a, s.Enqueue(s.Steering, "wait"), 3)
  let #(a, _) = s.update(a, s.Chunk(id, chunk), 4)
  let assert #(tail, [s.Delta(..), s.Persistent(_), s.Delta(..)]) =
    s.poll(a, cursor, True)
  let assert #(_, [s.Persistent(_)]) = s.poll(a, cursor, False)
  assert s.poll(a, tail, True) == #(tail, [])
  let #(a, _) = s.update(a, s.Abort, 5)
  let assert #(_, [s.Persistent(_), s.Persistent(_), s.Persistent(_)]) =
    s.poll(a, tail, True)
  let #(a, _) = s.update(a, s.Prompt("next"), 6)
  assert s.update(a, s.Completed(id, Ok(chunk)), 7) == #(a, None)
  assert s.poll(a, s.beginning, True) == s.poll(a, s.beginning, False)
}
