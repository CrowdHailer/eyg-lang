import gleam/javascript/promise
import gleam/option.{Some}
import loam/sandbox
import loam/system
import simplifile
import touch_grass/exec
import touch_grass/process

fn perform(request) {
  system.Process(request, system.Done)
}

fn cat() {
  process.Spawn(exec.Input("/bin/cat", [], "/", []), False, [])
}

pub fn sandbox_is_explicit_test() {
  let assert #(sandbox.Returned(Error(_)), sandbox) =
    sandbox.run(perform(cat()), sandbox.sandbox())
  let sandbox =
    sandbox.with_processes(sandbox, fn(request) {
      assert request == cat()
      Ok(process.Text("mock"))
    })
  let assert #(sandbox.Returned(Ok(process.Text("mock"))), _) =
    sandbox.run(perform(cat()), sandbox)
}

pub fn managed_lifetime_test() {
  let workflow = {
    use result <- system.then(perform(process.TemporaryDirectory))
    let assert Ok(process.Text(directory)) = result
    use result <- system.map(perform(cat()))
    let assert Ok(process.Text(handle)) = result
    #(handle, directory)
  }
  use #(handle, directory) <- promise.await(system.run(workflow))
  assert simplifile.is_directory(directory) == Ok(False)
  use result <- promise.map(system.run(perform(process.Stop(handle))))
  let assert Error(_) = result
}

pub fn process_survives_stream_read_test() {
  let workflow = {
    use result <- system.then(perform(cat()))
    let assert Ok(process.Text(handle)) = result
    use chunk <- system.ReadChunk(system.body(<<"message\n">>))
    let assert Ok(Some(#(bytes, _))) = chunk
    use result <- system.then(perform(process.Write(handle, 0, bytes)))
    let assert Ok(process.Success) = result
    use result <- system.map(perform(process.Read(handle, 1, 10, 2000, 64)))
    let assert Ok(process.Bytes(<<"message">>)) = result
  }
  system.run(workflow)
}

pub fn limits_and_errors_test() {
  let workflow = {
    use result <- system.then(perform(cat()))
    let assert Ok(process.Text(handle)) = result
    use result <- system.then(perform(process.Read(handle, 1, 10, 1, 100)))
    let assert Error(_) = result
    use result <- system.then(perform(process.Write(handle, 1, <<1>>)))
    let assert Error(_) = result
    use result <- system.then(perform(process.Write(handle, 0, <<1, 2, 10>>)))
    let assert Ok(process.Success) = result
    use result <- system.then(perform(process.Read(handle, 1, 10, 2000, 1)))
    let assert Error(_) = result
    use result <- system.then(perform(process.Read(handle, 1, 10, 2000, 2)))
    let assert Ok(process.Bytes(<<1, 2>>)) = result
    use result <- system.then(perform(process.Stop(handle)))
    let assert Ok(process.Success) = result
    use result <- system.then(perform(process.Stop(handle)))
    let assert Error(_) = result
    use result <- system.map(
      perform(process.DiscardTemporaryDirectory("/unowned")),
    )
    let assert Error(_) = result
  }
  system.run(workflow)
}

pub fn invalid_spawn_test() {
  let input = exec.Input("/missing-program", [], "/", [])
  let workflow = {
    use result <- system.then(perform(process.Spawn(input, False, [])))
    let assert Error(_) = result
    let invalid = process.Spawn(input, True, [process.Pipe(1, True)])
    use result <- system.map(perform(invalid))
    let assert Error(_) = result
  }
  system.run(workflow)
}
