import etui/span
import etui/style
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{Some}
import gleam/string
import overlay/agent
import overlay/chat as conversation
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/provider/ollama
import overlay/terminal

fn text(lines: List(span.Line)) {
  list.map(lines, fn(line) {
    list.map(line.spans, fn(span) { span.content }) |> string.concat
  })
}

fn user(text) {
  chat.UserMessage(text:, images: [])
}

fn assistant(text, calls) {
  chat.AssistantMessage(thinking: "", text:, tool_calls: calls)
}

fn result(text) {
  chat.ToolResultMessage(tool_call_id: "", text:, images: [])
}

pub fn calls_are_followed_by_their_results_test() {
  let messages =
    [
      user("go"),
      assistant("", [agent.run_code("a", "1"), agent.run_code("b", "2")]),
      result("one"),
      result("two"),
      assistant("done", []),
    ]
    |> list.reverse
  assert [
      "> go",
      "",
      "│ 1",
      "└ one",
      "",
      "│ 2",
      "└ two",
      "",
      "done",
    ]
    == text(terminal.lines(messages, terminal.Idle, dict.new(), [], [], 0, 40))
}

pub fn calls_of_the_newest_message_show_what_they_are_doing_test() {
  let messages =
    [
      user("go"),
      assistant("", [
        agent.run_code("a", "1"),
        agent.run_code("b", "2"),
        agent.run_code("c", "3"),
      ]),
    ]
    |> list.reverse
  // A call without an outcome is still shown as waiting.
  let working = terminal.Working([terminal.Returned("one"), terminal.Running])
  assert [
      "> go",
      "",
      "│ 1",
      "└ one",
      "",
      "│ 2",
      "⠹ running… 1s",
      "",
      "│ 3",
      "└ waiting",
    ]
    == text(terminal.lines(messages, working, dict.new(), [], [], 12, 40))
}

pub fn long_results_are_cut_short_test() {
  let messages =
    [
      user("go"),
      assistant("", [agent.run_code("a", "1")]),
      result("1\n2\n3\n4\n5\n6\n7"),
    ]
    |> list.reverse
  let lines =
    text(terminal.lines(messages, terminal.Idle, dict.new(), [], [], 0, 40))
  assert ["└ 1", "  2", "  3", "  4", "  … 3 more lines"] == list.drop(lines, 3)
}

pub fn wrapped_lines_are_indented_test() {
  let messages =
    [
      user("one two three four"),
      assistant("- alpha beta gamma\n1. delta epsilon", []),
    ]
    |> list.reverse
  assert [
      "> one two",
      "  three four",
      "",
      "- alpha beta",
      "  gamma",
      "1. delta",
      "   epsilon",
    ]
    == text(terminal.lines(messages, terminal.Idle, dict.new(), [], [], 0, 13))
}

pub fn thinking_shows_the_reply_streamed_so_far_test() {
  let messages = [user("go")]
  assert ["> go", "", "⠋ thinking…"]
    == text(terminal.lines(
      messages,
      terminal.Thinking(""),
      dict.new(),
      [],
      [],
      0,
      40,
    ))
  assert ["> go", "", "half a reply", "⠙ thinking…"]
    == text(terminal.lines(
      messages,
      terminal.Thinking("half a reply"),
      dict.new(),
      [],
      [],
      1,
      40,
    ))
}

pub fn failure_and_queued_messages_test() {
  let messages = [user("go")]
  assert [
      "> go",
      "",
      "✘ offline",
      "",
      "> now",
      "",
      "after this reply",
      "> next",
    ]
    == text(terminal.lines(
      messages,
      terminal.Failed("offline"),
      dict.new(),
      ["now"],
      ["next"],
      0,
      40,
    ))
}

fn styles(lines: List(span.Line)) {
  list.flat_map(lines, fn(line) {
    list.map(line.spans, fn(span) { #(span.content, span.style) })
  })
}

pub fn code_in_a_message_is_drawn_in_a_gutter_test() {
  let reply = "Run this:\n```eyg\nlet x = 1\nx\n```\n```sh\nls -a\n```\nDone"
  let messages = [assistant(reply, []), user("how?")]
  assert [
      "> how?",
      "",
      "Run this:",
      "│ let x = 1",
      "│ x",
      "│ ls -a",
      "Done",
    ]
    == text(terminal.lines(messages, terminal.Idle, dict.new(), [], [], 0, 40))
}

pub fn eyg_code_is_highlighted_test() {
  let highlighted = fn(reply) {
    terminal.lines(
      [assistant(reply, [])],
      terminal.Idle,
      dict.new(),
      [],
      [],
      0,
      40,
    )
    |> styles
    |> list.filter(fn(span) { span.0 == "let" })
  }
  let assert [#(_, keyword)] = highlighted("```\nlet x = 1\n```")
  assert keyword != style.default_style()
  // Code in another language is not highlighted as EYG.
  assert [#("let", style.default_style())]
    == list.filter(
      styles(terminal.lines(
        [assistant("```js\nlet\n```", [])],
        terminal.Idle,
        dict.new(),
        [],
        [],
        0,
        40,
      )),
      fn(span) { span.0 == "let" },
    )
}

pub fn inline_code_is_coloured_test() {
  let lines =
    terminal.lines(
      [assistant("read `notes.md` now", [])],
      terminal.Idle,
      dict.new(),
      [],
      [],
      0,
      40,
    )
  assert ["read notes.md now"] == text(lines)
  let assert [#(_, plain), #(_, code), #(_, _)] =
    styles(lines) |> list.filter(fn(span) { span.0 != "" })
  assert plain != code
}

pub fn a_fence_being_streamed_is_code_test() {
  let lines =
    terminal.lines(
      [user("go")],
      terminal.Thinking("```\nlet x"),
      dict.new(),
      [],
      [],
      0,
      40,
    )
  assert ["> go", "", "│ let x", "⠋ thinking…"] == text(lines)
}

pub fn what_the_code_writes_is_shown_under_it_test() {
  let messages = [assistant("", [agent.run_code("a", "1")]), user("go")]
  let key = terminal.LogKey(message: 1, call: 0)
  // Written in parts, newest first.
  let logs = dict.from_list([#(key, ["two\n", "one\nt", "starting "])])
  assert ["> go", "", "│ 1", "  starting one", "  ttwo", "⠋ running…"]
    == text(terminal.lines(
      messages,
      terminal.Working([terminal.Running]),
      logs,
      [],
      [],
      0,
      40,
    ))
  // Only the latest lines are shown.
  let many =
    int.range(1, 10, [], fn(acc, i) { [i, ..acc] })
    |> list.reverse
    |> list.map(fn(i) { int.to_string(i) <> "\n" })
    |> list.reverse
  let lines =
    terminal.lines(
      [result("done"), ..messages],
      terminal.Idle,
      dict.from_list([#(key, many)]),
      [],
      [],
      0,
      40,
    )
    |> text
  assert [
      "│ 1",
      "  … 3 earlier lines",
      "  4",
      "  5",
      "  6",
      "  7",
      "  8",
      "  9",
      "└ done",
    ]
    == list.drop(lines, 2)
}

pub fn calls_without_ids_keep_separate_logs_across_turns_test() {
  let state =
    conversation.new(
      provider.Llm(provider.Ollama(ollama.local()), ""),
      provider.Context("", []),
    )
  let assert Ok(#(state, counter, [agent.CompleteAfter(ref:, ..)])) =
    conversation.prompt(state, "go", 0)
  let response =
    chat.Completion("", "", [agent.run_code("", "1"), agent.run_code("", "2")])
  let #(state, counter, actions) =
    conversation.from_llm(state, #(ref, Ok(response)), counter)
  let assert [
    agent.ProcessToolCall(ref: first, ..),
    agent.ProcessToolCall(ref: second, ..),
  ] = actions
  let keys = terminal.log_keys(state)
  let assert Ok(a) = dict.get(keys, first)
  let assert Ok(b) = dict.get(keys, second)

  // The second call finishes first, then the model requests another call.
  let #(state, counter, _) =
    conversation.from_evaluation(state, second, "two", counter)
  let assert #(state, counter, [agent.CompleteAfter(ref:, ..)]) =
    conversation.from_evaluation(state, first, "one", counter)
  let response = chat.Completion("", "", [agent.run_code("", "3")])
  let assert #(state, _, [agent.ProcessToolCall(ref:, ..)]) =
    conversation.from_llm(state, #(ref, Ok(response)), counter)
  let assert Ok(c) = dict.get(terminal.log_keys(state), ref)
  let logs =
    dict.from_list([#(a, ["first"]), #(b, ["second"]), #(c, ["third"])])
  let activity = terminal.activity(state, Some(ref), "")
  let messages = conversation.messages(state)
  assert [
      "> go",
      "",
      "│ 1",
      "  first",
      "└ one",
      "",
      "│ 2",
      "  second",
      "└ two",
      "",
      "│ 3",
      "  third",
      "⠋ running…",
    ]
    == text(terminal.lines(messages, activity, logs, [], [], 0, 40))
}
