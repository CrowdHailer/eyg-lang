import gleam/dict
import gleam/json
import gleam/list
import gleam/option.{Some}
import oas/generator/utils
import overlay/langfuse
import overlay/llm/chat
import overlay/llm/tool
import overlay/session as s

fn rows(a) {
  s.entries(a, 0)
  |> list.map(fn(entry) { langfuse.event("trace", entry) |> json.to_string })
}

pub fn restart_test() {
  let assert #(a, Some(s.Fetch(id))) = s.update(s.new(), s.Prompt("go"), 1001)
  let #(a, _) = s.update(a, s.Chunk(id, chat.Completion("", "lost", [])), 1002)
  let #(cursor, _) = s.poll(a, s.beginning, True)
  let assert Ok(restored) = langfuse.restore(rows(a), 1003)
  assert s.state(restored) == s.Idle
  assert s.history(restored) == [chat.UserMessage("go", [])]
  let assert #(
    _,
    [_, _, s.Persistent(s.Entry(_, _, s.RunEnded(s.Interrupted)))],
  ) = s.poll(restored, cursor, True)
  assert langfuse.restore(rows(restored), 1004) == Ok(restored)
  assert langfuse.restore(list.take(rows(a), 1), 1004) == Error(Nil)
  assert langfuse.restore(list.reverse(rows(a)), 1004) == Error(Nil)
}

pub fn tools_test() {
  let assert #(a, Some(s.Fetch(id))) = s.update(s.new(), s.Prompt("go"), 1)
  let args = dict.from_list([#("code", utils.String("42"))])
  let call = tool.Call("id", tool.FunctionCall("run", args))
  let c = chat.Completion("thought", "hi", [call])
  let assert #(a, Some(s.Execute(key, _))) =
    s.update(a, s.Completed(id, Ok(c)), 2)
  let assert Ok(interrupted) = langfuse.restore(rows(a), 3)
  let assert [_, _, chat.ToolResultMessage("id", _, _)] = s.history(interrupted)
  let #(a, _) = s.update(a, s.Enqueue(s.Steering, "now"), 4)
  let assert #(a, Some(s.Fetch(next))) =
    s.update(a, s.Returned(key, tool.Return("42", ["img"])), 5)
  let #(a, _) = s.update(a, s.Completed(next, Error("offline")), 6)
  assert langfuse.restore(rows(a), 7) == Ok(a)
}
