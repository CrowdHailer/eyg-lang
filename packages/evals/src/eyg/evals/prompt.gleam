//// The system prompts to compare.

import eyg/evals/workspace
import eyg/sdk
import eyg/sdk/runtime
import gleam/list
import gleam/result
import gleam/string
import loam/system
import ogre/origin
import overlay/agent

/// The prompt used by the coding agent.
pub const shipped = "shipped"

/// The path of a prompt or `shipped`.
/// `{{effects}}` is replaced with the effects available to a program.
pub fn load(name: String) -> system.Effect(Result(String, String)) {
  let effects = runtime.interfaces(sdk.new(workspace.directory).context)
  case name == shipped {
    True ->
      system.Done(Ok(agent.system_prompt(origin.https("eyg.run"), effects)))
    False -> {
      use template <- system.map(system.read_file(name))
      use template <- result.map(template)
      let effects =
        list.map(effects, agent.describe_effect) |> string.join("\n")
      string.replace(template, "{{effects}}", effects) |> string.trim
    }
  }
}
