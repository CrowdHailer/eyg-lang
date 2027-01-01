import eyg/analysis/inference/levels_j/contextual as infer
import eyg/evals/prompt
import eyg/evals/workspace
import eyg/sdk
import gleam/list
import gleam/string
import loam/sandbox
import loam/system

/// An example that does not work teaches mistakes.
/// References are not loaded in a test so the types of packages are not checked.
pub fn every_example_in_the_shipped_prompt_is_correct_test() {
  let assert system.Done(Ok(text)) = prompt.load(prompt.shipped)
  let assert [_, ..blocks] = string.split(text, "```eyg\n")
  assert list.length(blocks) == 8
  let session = sdk.new(workspace.directory)
  use block <- list.each(blocks)
  let assert Ok(#(code, _)) = string.split_once(block, "```")
  let assert Ok(program) = sdk.parse(code)
  case string.contains(code, "@") {
    True -> Nil
    False -> {
      let assert #(sandbox.Returned(Ok(_)), _) =
        sandbox.run(sdk.check(session, program), sandbox.sandbox())
        as code
      Nil
    }
  }
}

pub fn the_list_of_builtins_is_complete_test() {
  let assert system.Done(Ok(text)) = prompt.load(prompt.shipped)
  use #(name, _type) <- list.each(infer.builtins())
  assert string.contains(text, "!" <> name) as name
}
