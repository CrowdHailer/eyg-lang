import cloud/box/browser
import cloud/compute/effects
import eyg/analysis/inference/levels_j/contextual as infer
import eyg/interpreter/expression
import eyg/interpreter/value as v
import gleam/dict
import gleam/list
import gleam/string
import simplifile
import touch_grass/interface
import touch_grass/source

fn errors(code) {
  let assert Ok(node) = source.parse(code, source.Inline)
  let assert infer.Done(analysis) =
    infer.pure()
    |> infer.with_effects(interface.types([browser.interface()]))
    |> infer.check(node)
  infer.all_errors(analysis)
}

fn command(code) {
  let assert Ok(node) = source.parse(code, source.Inline)
  let assert Ok(input) = expression.execute(node, [])
  browser.interface().decode(input)
}

pub fn browser_guide_test() {
  let assert Ok(guide) = simplifile.read("browser.md")
  let assert [_, example, screenshot] = string.split(guide, "```eyg")
  list.each([example, screenshot], fn(section) {
    let assert Ok(#(code, _)) = string.split_once(section, "```")
    let assert Ok(node) = source.parse(code, source.Inline)
    let assert infer.Done(analysis) =
      infer.pure()
      |> infer.with_effects(interface.types(effects.all()))
      |> infer.check(node)
    assert infer.all_errors(analysis) == []
  })
}

pub fn typed_commands_test() {
  assert []
    == errors(
      "
    let _ = perform Browser(Navigate(\"https://example.org\"))
    let _ = perform Browser(Fill({target: Ref(\"e1\"), text: \"search\"}))
    match perform Browser(ReadTree(Interactive({}))) {
      Ok(page) -> { !string_append(page.title, page.text) }
      Error(reason) -> { reason }
    }",
    )
  assert []
    != errors(
      "match perform Browser(PageInfo({})) {
      Ok(page) -> { !int_add(page.title, 1) }
      Error(_) -> { 0 }
    }",
    )
  list.each(
    [
      "Click(\"#submit\")",
      "ReadTree(Unknown({}))",
      "Fill({target: Css(\"input\")})",
      "Upload({target: Ref(\"e1\"), name: \"a\", content: \"text\"})",
      "PageInfo(1)",
      "Other({})",
    ],
    fn(code) {
      assert errors("perform Browser(" <> code <> ")") != []
      let assert Error(_) = command(code)
    },
  )
}

pub fn typed_commands_reach_the_eyg_driver_as_data_test() {
  list.each(
    [
      "Navigate(\"url\")", "PageInfo({})", "ReadTree(Full({}))",
      "ReadTree(Interactive({}))", "ReadTree(Changes({}))", "Click(Ref(\"e1\"))",
      "Fill({target: Css(\"input\"), text: \"x\"})",
      "Select({target: Ref(\"e2\"), value: \"a\"})", "WaitFor(Css(\"#id\"))",
      "Type(\"text\")", "Press(\"Enter\")", "Scroll({x: 0, y: -1})",
      "ClickAt({x: 1, y: 2})", "Screenshot({})", "Evaluate(\"document.title\")",
      "NewTab(\"url\")", "Tabs({})", "SwitchTab(1)", "CloseTab(2)",
      "Upload({target: Css(\"input\"), name: \"a\", content: !string_to_binary(\"a\")})",
      "Download(Ref(\"e2\"))",
    ],
    fn(code) {
      assert [] == errors("perform Browser(" <> code <> ")")
      let assert Ok(command) = command(code)
      let assert Ok(node) = source.parse(code, source.Inline)
      let assert Ok(expected) = expression.execute(node, [])
      assert browser.request(command) == Ok(expected)
    },
  )
}

pub fn discard_unknown_fields_test() {
  let assert Ok(action) =
    command("Scroll({x: 0, y: 1, extra: (_) -> { perform Exec({}) }})")
  let assert Ok(v.Tagged("Scroll", v.Record(fields))) = browser.request(action)
  assert dict.size(fields) == 2
  assert !dict.has_key(fields, "extra")
}

pub fn request_limit_test() {
  let value = v.String(string.repeat("é", 1024 * 1024 - 1))
  let assert Ok(command) = browser.interface().decode(v.Tagged("Type", value))
  let assert Error(_) = browser.request(command)
}
