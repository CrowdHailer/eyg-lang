import gleam/dict
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/javascript/promise
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import loam/sandbox
import loam/system
import loam/workspace
import midas/effect
import simplifile
import touch_grass/exec

@external(javascript, "node:fs", "mkdtempSync")
fn temporary_directory(prefix: String) -> String

/// Run a program in a project on the real filesystem, the sandbox has no links.
fn in_project(links, program, check) {
  let assert Ok(cwd) = simplifile.current_directory()
  let directory = temporary_directory(cwd <> "/build/workspace-")
  let root = directory <> "/project"
  let assert Ok(_) = simplifile.create_directory_all(root <> "/.eyg/env")
  let assert Ok(_) = simplifile.write(root <> "/.eyg/env/dev", "SECRET=1")
  let assert Ok(_) = simplifile.write(root <> "/inside", "inside")
  let assert Ok(_) = simplifile.write(directory <> "/outside", "outside")
  let assert Ok(_) = simplifile.write(directory <> "/project-other", "outside")
  list.each(links, fn(link) {
    let #(from, to) = link
    let assert Ok(_) =
      simplifile.create_symlink(to: directory <> to, from: root <> from)
  })
  use opened <- promise.await(system.run(workspace.open(root)))
  let assert Ok(workspace) = opened
  use result <- promise.map(system.run(workspace.confine(program, workspace)))
  check(result, directory)
  let assert Ok(_) = simplifile.delete(directory)
  Nil
}

const links = [
  #("/file", "/outside"),
  #("/sibling", "/project-other"),
  #("/missing", "/created"),
  #("/directory", ""),
  #("/environment", "/project/.eyg/env"),
  #("/alias", "/project/inside"),
]

pub fn the_workspace_is_the_root_of_the_filesystem_test() {
  let program = {
    use cwd <- system.then(system.cwd())
    use names <- system.then(system.read_directory("."))
    use inside <- system.then(system.read_file("/inside"))
    use root <- system.then(system.real_path("/"))
    use alias <- system.then(system.real_path("/alias"))
    use _ <- system.then(system.create_directory("/a/b"))
    use _ <- system.map(system.write_file("/a/b/new", "new"))
    let names = result.map(names, list.sort(_, string.compare))
    #(#(cwd, names, inside), #(root, alias))
  }
  use result, directory <- in_project([#("/alias", "/project/inside")], program)
  assert result
    == #(
      #(Ok("/"), Ok([".eyg", "alias", "inside"]), Ok("inside")),
      #(Ok("/"), Ok("/inside")),
    )
  assert simplifile.read(directory <> "/project/a/b/new") == Ok("new")
}

fn refused(effect) {
  system.map(effect, result.is_error)
}

pub fn files_outside_the_workspace_and_secrets_cannot_be_used_test() {
  let program = {
    use path <- system.traverse([
      "../outside", "/../outside", "/file", "/sibling", "/missing",
      "/directory/outside", "/directory/created", "/environment/dev",
      "/.eyg/env/dev", "/.EYG/env/dev", "/.eyg/env", "/.eyg/env/created",
    ])
    use results <- system.map(
      system.traverse(
        [
          refused(system.append_file_bits(path, <<"x">>)),
          refused(system.create_directory(path)),
          refused(system.file_info(path)),
          refused(system.read_directory(path)),
          refused(system.read_file(path)),
          refused(system.read_file_range(path, 0, 10)),
          refused(system.real_path(path)),
          refused(system.set_permissions(path, 0o777)),
          refused(system.write_file(path, "x")),
          refused(system.write_file_bits(path, <<"x">>)),
        ],
        fn(effect) { effect },
      ),
    )
    #(path, list.all(results, fn(refused) { refused }))
  }
  use results, directory <- in_project(links, program)
  assert list.filter(results, fn(result) { !result.1 }) == []
  assert simplifile.read(directory <> "/outside") == Ok("outside")
  assert simplifile.is_file(directory <> "/created") == Ok(False)
  assert simplifile.read(directory <> "/project/.eyg/env/dev") == Ok("SECRET=1")
}

pub fn deleting_a_link_keeps_its_target_test() {
  let program =
    system.traverse(
      ["/alias", "/file", "/directory/outside", "/.eyg/env/dev"],
      system.delete_file,
    )
  use results, directory <- in_project(links, program)
  let denied = Error(simplifile.Eacces)
  assert results == [Ok(Nil), Ok(Nil), denied, denied]
  assert simplifile.read(directory <> "/project/inside") == Ok("inside")
  assert simplifile.read(directory <> "/outside") == Ok("outside")
}

// This is only run in a sandbox, if it failed on a computer it would delete everything.
pub fn a_workspace_cannot_be_turned_into_an_ordinary_directory_test() {
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_file("/project/.eyg/roles/a.eyg", "")
    |> sandbox.with_file("/project/nested/.eyg/roles/a.eyg", "")
  let assert #(sandbox.Returned(Ok(workspace)), _) =
    sandbox.run(workspace.open("/project"), sandbox)
  let delete = fn(path) { run_in(workspace, sandbox, system.delete_file(path)) }
  list.each(["/", ".", "/.eyg", "/.EYG", "/.eyg/", "/nested/.."], fn(path) {
    assert delete(path) == Error(simplifile.Eacces)
  })
  assert delete("/.eyg/roles") == Ok(Nil)
  assert delete("/nested/.eyg") == Ok(Nil)
}

pub fn the_nearest_workspace_is_found_test() {
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_directory("/home/other")
    |> sandbox.with_file("/home/work/.eyg/roles/a.eyg", "")
    |> sandbox.with_file("/home/work/a/b/file", "file")
    |> sandbox.with_file("/home/work/inner/.eyg/roles/a.eyg", "")
  let find = fn(cwd) {
    let sandbox = sandbox.with_cwd(sandbox, cwd)
    let assert #(sandbox.Returned(Ok(found)), _) =
      sandbox.run(workspace.find(), sandbox)
    use workspace <- option.map(found)
    let program = {
      use cwd <- system.then(system.cwd())
      use file <- system.map(system.read_file("./file"))
      #(workspace.root, cwd, file)
    }
    run_in(workspace, sandbox, program)
  }
  assert find("/home/other") == None
  assert find("/") == None
  let assert Some(#("/home/work", Ok("/"), Error(_))) = find("/home/work")
  assert find("/home/work/a/b") == Some(#("/home/work", Ok("/a/b"), Ok("file")))
  let assert Some(#("/home/work/inner", Ok("/"), Error(_))) =
    find("/home/work/inner")
}

fn run_in(workspace, sandbox, program) {
  let confined = workspace.confine(program, workspace)
  let assert #(sandbox.Returned(result), _) = sandbox.run(confined, sandbox)
  result
}

pub fn git_repositories_are_for_the_computer_test() {
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_file("/project/.git/config", "[core]")
    |> sandbox.with_file("/project/nested/.git", "gitdir: ../.git/modules/a")
    |> sandbox.with_file("/project/bare/HEAD", "ref: refs/heads/main")
    |> sandbox.with_file("/project/bare/config", "[core]")
    |> sandbox.with_file("/project/docs/HEAD/index", "")
  let assert #(sandbox.Returned(Ok(workspace)), _) =
    sandbox.run(workspace.open("/project"), sandbox)
  list.each(
    [
      "/.git", "/.git/config", "/.git/hooks/pre-commit", "/.GIT/config",
      "/nested/.git", "/docs/.git/config", "/docs/new/HEAD", "/docs/new/head",
      "/bare/HEAD", "/bare/config", "/bare/hooks/pre-commit",
    ],
    fn(path) {
      let denied = Error(simplifile.Eacces)
      let described = Error("Permission denied")
      assert run_in(workspace, sandbox, system.append_file_bits(path, <<>>))
        == denied
      assert run_in(workspace, sandbox, system.write_file_bits(path, <<>>))
        == denied
      assert run_in(workspace, sandbox, system.delete_file(path)) == denied
      assert run_in(workspace, sandbox, system.write_file(path, ""))
        == described
      assert result.replace(
          run_in(workspace, sandbox, system.create_directory(path)),
          Nil,
        )
        == described
      assert run_in(workspace, sandbox, system.set_permissions(path, 0o755))
        == described
    },
  )
  list.each(["/.git/config", "/nested/.git", "/.GIT/config"], fn(path) {
    let assert Error(_) =
      run_in(workspace, sandbox, system.read_file_range(path, 0, 1))
    let assert Error(_) = run_in(workspace, sandbox, system.file_info(path))
  })
  assert run_in(workspace, sandbox, system.read_file("/bare/config"))
    == Ok("[core]")
  use path <- list.each([
    "/.gitignore", "/.github", "/docs/a.git", "/docs/HEAD/index",
    "/docs/HEAD.md",
  ])
  assert run_in(workspace, sandbox, system.write_file(path, "")) == Ok(Nil)
}

pub fn only_the_environment_of_the_workspace_is_available_test() {
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_directory("/project")
    |> sandbox.with_env("TOKEN", "secret")
    |> sandbox.with_programs(fn(_) { Ok(exec.Output(0, "ran")) })
  let assert #(sandbox.Returned(Ok(workspace)), _) =
    sandbox.run(workspace.open("/project"), sandbox)
  let program = {
    use _ <- system.then(system.now())
    use token <- system.then(system.env("TOKEN"))
    use home <- system.then(system.env("HOME"))
    use ran <- system.map(system.exec(exec.Input("git", [], "/", [])))
    #(token, home, ran)
  }
  let env = dict.from_list([#("HOME", "/")])
  let assert #(sandbox.Returned(#(None, Some("/"), Error(_))), _) =
    workspace.confine(program, workspace.Workspace(..workspace, env:))
    |> sandbox.run(sandbox)
}

pub fn a_secret_is_only_sent_to_its_hosts_over_https_test() {
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_directory("/project")
    |> sandbox.with_network(
      fn(request, requests) {
        #(Error(effect.UnableToReadBody), [request, ..requests])
      },
      [],
    )
  let assert #(sandbox.Returned(Ok(workspace)), _) =
    sandbox.run(workspace.open("/project"), sandbox)
  let env = dict.from_list([#("KEY", "secret"), #("PLAIN", "plain")])
  let secrets =
    dict.from_list([#("KEY", ["api.test"]), #("UNSET", ["api.test"])])
  let workspace = workspace.Workspace(..workspace, env:, secrets:)
  let #(values, _) =
    system.traverse(["KEY", "PLAIN", "UNSET"], system.env)
    |> workspace.confine(workspace)
    |> sandbox.run(sandbox)
  assert values == sandbox.Returned([Some("<KEY>"), Some("plain"), None])

  let request =
    request.new()
    |> request.set_host("api.test")
    |> request.set_header("authorization", "Bearer <KEY> <UNSET>")
    |> request.set_body(<<"<KEY>">>)
  let sent = fn(request) {
    let assert system.FetchOnce(request:, local: False, ..) =
      workspace.confine(system.fetch(request), workspace)
    request
  }
  assert sent(request)
    == request.set_header(request, "authorization", "Bearer secret <UNSET>")
  let other = request.set_host(request, "api.test.evil")
  assert sent(other) == other
  let plain = request.set_scheme(request, http.Http)
  assert sent(plain) == plain
}

pub fn only_listed_hosts_can_be_local_test() {
  let sandbox = sandbox.sandbox() |> sandbox.with_directory("/project")
  let assert #(sandbox.Returned(Ok(workspace)), _) =
    sandbox.run(workspace.open("/project"), sandbox)
  let workspace =
    workspace.Workspace(..workspace, local: ["localhost:3000", "intranet"])
  let is_local = fn(url) {
    let assert Ok(request) = request.to(url)
    let assert system.FetchOnce(local:, ..) =
      request.set_body(request, <<>>)
      |> system.fetch
      |> workspace.confine(workspace)
    local
  }
  assert is_local("http://localhost:3000/a")
  assert is_local("http://intranet/a")
  assert !is_local("http://localhost/a")
  assert !is_local("http://localhost:30001/a")
  assert !is_local("http://intranet:3000/a")
  assert !is_local("https://api.test/a")
}

/// Every request made in a workspace, from a server that answers the first with a redirect.
fn redirect(request, status, location) {
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_directory("/project")
    |> sandbox.with_network(
      fn(request, sent) {
        let response = case sent {
          [] ->
            response.new(status) |> response.set_header("location", location)
          _ -> response.new(200)
        }
        #(Ok(response.set_body(response, <<>>)), [request, ..sent])
      },
      [],
    )
  let assert #(sandbox.Returned(Ok(workspace)), _) =
    sandbox.run(workspace.open("/project"), sandbox)
  let env = dict.from_list([#("KEY", "secret")])
  let secrets = dict.from_list([#("KEY", ["api.test", "also.test"])])
  let workspace = workspace.Workspace(..workspace, env:, secrets:)
  let assert #(sandbox.Returned(Ok(_)), sandbox) =
    sandbox.run(workspace.confine(system.fetch(request), workspace), sandbox)
  list.reverse(sandbox.network_state)
}

fn post() {
  request.new()
  |> request.set_method(http.Post)
  |> request.set_host("api.test")
  |> request.set_path("/a/b")
  |> request.set_header("x-api-key", "<KEY>")
  |> request.set_header("authorization", "Bearer token")
  |> request.set_header("content-type", "text/plain")
  |> request.set_body(<<"body">>)
}

pub fn a_secret_does_not_follow_a_redirect_to_another_host_test() {
  let key = fn(location) {
    let assert [first, second] = redirect(post(), 307, location)
    assert request.get_header(first, "x-api-key") == Ok("secret")
    request.get_header(second, "x-api-key")
  }
  assert key("/other") == Ok("secret")
  assert key("https://also.test/") == Ok("secret")
  assert key("https://evil.test/") == Ok("<KEY>")
  assert key("http://api.test/") == Ok("<KEY>")
}

pub fn redirects_are_followed_as_in_a_browser_test() {
  let assert [_, kept] = redirect(post(), 308, "../c?d=1")
  assert kept
    == post()
    |> request.set_header("x-api-key", "secret")
    |> request.set_path("/c")
    |> request.set_query([#("d", "1")])

  let assert [_, other] = redirect(post(), 307, "https://also.test/c")
  assert other.body == <<"body">>
  assert request.get_header(other, "authorization") == Error(Nil)

  list.each([301, 302, 303], fn(status) {
    let assert [_, changed] = redirect(post(), status, "/c")
    assert changed.method == http.Get
    assert changed.body == <<>>
    assert request.get_header(changed, "content-type") == Error(Nil)
    assert request.get_header(changed, "authorization") == Ok("Bearer token")
  })
  let head = request.set_method(post(), http.Head)
  let assert [_, head] = redirect(head, 303, "/c")
  assert head.method == http.Head

  // These are the response
  let assert [_] = redirect(post(), 304, "/c")
  let assert [_] = redirect(post(), 302, "file:///etc/passwd")
}

pub fn redirects_end_test() {
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_directory("/project")
    |> sandbox.with_network(
      fn(_request, count) {
        let response =
          response.new(302)
          |> response.set_header("location", "/")
          |> response.set_body(<<>>)
        #(Ok(response), count + 1)
      },
      0,
    )
  let assert #(sandbox.Returned(Ok(workspace)), _) =
    sandbox.run(workspace.open("/project"), sandbox)
  let assert #(sandbox.Returned(Error(_)), sandbox) =
    system.fetch(post())
    |> workspace.confine(workspace)
    |> sandbox.run(sandbox)
  assert sandbox.network_state == 21
}

pub fn a_workspace_is_an_existing_directory_test() {
  let sandbox = sandbox.sandbox() |> sandbox.with_file("/file", "")
  use path <- list.each(["/file", "/missing", "/"])
  let assert #(sandbox.Returned(Error(_)), _) =
    sandbox.run(workspace.open(path), sandbox)
}
