import eyg/cli/args
import eyg/cli/helpers
import eyg/cli/internal/startup
import eyg/cli/runtime
import eyg/interpreter/value as v
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/list
import gleam/option.{None, Some}
import loam/os
import loam/sandbox
import simplifile
import touch_grass/source

const env_file = Some("project/.eyg/env/example")

/// Run code in the example and return what it printed and the requests it made.
fn run(role, env_file, code) {
  let files = [".eyg/roles/client.eyg", ".eyg/env/example", "entry.eyg"]
  let sandbox =
    list.fold(files, sandbox.sandbox(), fn(sandbox, file) {
      let assert Ok(contents) =
        simplifile.read("../../examples/workspace/" <> file)
      sandbox.with_file(sandbox, "/home/project/" <> file, contents)
    })
    |> sandbox.with_cwd("/home")
    |> sandbox.with_network(
      fn(request, requests) {
        #(Ok(response.new(200) |> response.set_body(<<>>)), [
          request,
          ..requests
        ])
      },
      [],
    )
  let options = args.Options(place: args.Workspace("project"), env_file:, role:)
  let assert #(sandbox.Returned(Ok(context)), sandbox) =
    startup.context(options, helpers.config.dirs, helpers.state())
    |> sandbox.run(sandbox)
  let assert Ok(source) = source.parse(code, source.Inline)
  let assert #(sandbox.Returned(#(Ok(#(Some(value), _)), _)), sandbox) =
    runtime.block(source, [], context, helpers.state())
    |> runtime.confine(context.workspace)
    |> sandbox.run(sandbox)
  #(value, list.reverse(sandbox.stdout), sandbox.network_state)
}

const client = Some(args.Named("client"))

const script = "import \"/entry.eyg\".script([])"

fn authorization(requests: List(request.Request(_))) {
  let assert [request] = requests
  request.get_header(request, "authorization")
}

pub fn the_install_script_makes_the_key_a_secret_test() {
  let assert Ok(install) =
    simplifile.read("../../examples/workspace/install.eyg")
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_cwd("/home/project")
    |> sandbox.with_env("HOME", "/home")
    |> sandbox.with_env("API_KEY", "your-key")
    |> sandbox.with_file("/home/project/.eyg/roles/client.eyg", "")
    |> sandbox.with_file("/home/project/install.eyg", install)
  let evaluate = fn(options, code, sandbox) {
    let assert #(sandbox.Returned(Ok(dirs)), sandbox) =
      sandbox.run(os.directories(), sandbox)
    let assert #(sandbox.Returned(Ok(context)), sandbox) =
      startup.context(options, dirs, helpers.state()) |> sandbox.run(sandbox)
    let assert Ok(source) = source.parse(code, source.Inline)
    let assert #(sandbox.Returned(#(Ok(#(Some(value), _)), _)), sandbox) =
      runtime.block(source, [], context, helpers.state())
      |> runtime.confine(context.workspace)
      |> sandbox.run(sandbox)
    #(value, sandbox)
  }
  let host = args.Options(..args.user, place: args.Host)
  let script = "import \"/home/project/install.eyg\".script([])"
  let key = "perform Env(\"API_KEY\")"
  assert evaluate(args.user, key, sandbox).0 == v.none()
  let assert #(v.Integer(0), sandbox) = evaluate(host, script, sandbox)
  assert evaluate(args.user, key, sandbox).0 == v.some(v.String("<API_KEY>"))
  // Grants that exist are not replaced
  let assert #(v.Integer(1), _) = evaluate(host, script, sandbox)
}

pub fn the_user_has_the_key_test() {
  let assert #(v.Integer(0), output, requests) = run(None, env_file, script)
  assert output
    == [
      "The program has the key key-from-the-env-file\n",
      "The API responded with 200\n",
    ]
  assert authorization(requests) == Ok("Bearer key-from-the-env-file")
}

pub fn a_client_uses_the_key_without_seeing_it_test() {
  let assert #(v.Integer(0), output, requests) = run(client, env_file, script)
  assert output
    == [
      "The program has the key <API_KEY>\n",
      "The API responded with 200\n",
    ]
  assert authorization(requests) == Ok("Bearer key-from-the-env-file")
}

pub fn a_client_without_an_env_file_has_no_key_test() {
  let assert #(v.Integer(1), _, []) = run(client, None, script)
}

pub fn the_key_is_only_sent_to_the_api_over_https_test() {
  let fetch = fn(scheme, host) {
    let #(value, _, requests) = run(client, env_file, "perform Fetch({
          method: GET({}), scheme: " <> scheme <> ", host: \"" <> host <> "\",
          port: None({}), path: \"/\", query: None({}),
          headers: [{key: \"authorization\", value: \"<API_KEY>\"}],
          body: !string_to_binary(\"\")
        })")
    #(value, requests)
  }
  let assert #(v.Tagged("Ok", _), [request.Request(scheme: http.Https, ..)]) =
    fetch("HTTPS({})", "api.example.com")
  let assert #(v.Tagged("Error", _), []) = fetch("HTTP({})", "api.example.com")
  let assert #(v.Tagged("Error", _), []) =
    fetch("HTTPS({})", "api.example.com.evil.test")
}

pub fn a_client_cannot_change_its_role_or_read_the_env_file_test() {
  let assert #(v.Tagged("Error", _), _, _) =
    run(
      client,
      env_file,
      "perform WriteFile({
        path: \"/.eyg/roles/client.eyg\",
        contents: !string_to_binary(\"\")
      })",
    )
  let assert #(v.Tagged("Error", _), _, _) =
    run(
      client,
      env_file,
      "perform ReadFile({path: \"/.eyg/env/example\", offset: 0, limit: 100})",
    )
}
