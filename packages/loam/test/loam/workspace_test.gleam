import gleam/javascript/promise
import gleam/list
import gleam/option.{None}
import gleam/result
import gleam/string
import loam/sandbox
import loam/system
import loam/workspace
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

pub fn the_environment_and_programs_are_not_available_test() {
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
    use ran <- system.map(system.exec(exec.Input("git", [], "/", [])))
    #(token, ran)
  }
  let assert #(sandbox.Returned(#(None, Error(_))), _) =
    workspace.confine(program, workspace) |> sandbox.run(sandbox)
}

pub fn a_workspace_is_an_existing_directory_test() {
  let sandbox = sandbox.sandbox() |> sandbox.with_file("/file", "")
  use path <- list.each(["/file", "/missing", "/"])
  let assert #(sandbox.Returned(Error(_)), _) =
    sandbox.run(workspace.open(path), sandbox)
}
