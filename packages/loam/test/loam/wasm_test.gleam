import envoy
import gleam/javascript/promise
import gleam/option.{None}
import gleam/string
import loam/internal/process as child
import loam/internal/wasm
import simplifile
import touch_grass/process
import touch_grass/wasi_exec

fn fixture(name) {
  let assert Ok(bytes) =
    simplifile.read_bits("../wasi_runner/fixtures/" <> name <> ".wasm")
  bytes
}

fn in_directory(callback) {
  use scope <- child.with_scope
  use result <- promise.await(child.perform(scope, process.TemporaryDirectory))
  let assert Ok(process.Text(directory)) = result
  callback(scope, directory)
}

fn run(scope, directory, name, limits) {
  let module = fixture(name)
  let input = wasi_exec.Input(module, ["--fuel", "0"], directory, <<0, 255, 1>>)
  wasm.run(scope, input, limits)
}

pub fn missing_mount_is_reported_test() {
  case envoy.get("EYG_WASI_RUN") {
    Error(_) -> promise.resolve(Nil)
    Ok(_) -> {
      use scope, directory <- in_directory
      let mount = directory <> "/missing"
      use result <- promise.map(run(
        scope,
        mount,
        "echo",
        wasi_exec.default_limits,
      ))
      let assert Error(reason) = result
      assert string.starts_with(
        reason,
        "Cannot mount WASI directory: " <> mount,
      )
    }
  }
}

// A failed operation belongs to the guest. It can keep working on other files.
pub fn recover_from_a_denied_link_test() {
  case envoy.get("EYG_WASI_RUN") {
    Error(_) -> promise.resolve(Nil)
    Ok(_) -> {
      use scope, directory <- in_directory
      let target = directory <> "/outside"
      let mount = directory <> "/mount"
      let assert Ok(Nil) = simplifile.write(target, "private")
      let assert Ok(Nil) = simplifile.create_directory(mount)
      let assert Ok(Nil) =
        simplifile.create_symlink(target, mount <> "/denied.txt")
      use result <- promise.map(run(
        scope,
        mount,
        "recover",
        wasi_exec.default_limits,
      ))
      assert result == Ok(wasi_exec.Output(0, <<2>>, <<>>))
      assert simplifile.read(target) == Ok("private")
      assert simplifile.read(mount <> "/allowed.txt") == Ok("ok")
    }
  }
}

pub fn writes_are_visible_even_if_the_guest_traps_test() {
  case envoy.get("EYG_WASI_RUN") {
    Error(_) -> promise.resolve(Nil)
    Ok(_) -> {
      use scope, directory <- in_directory
      use result <- promise.await(run(
        scope,
        directory,
        "write_trap",
        wasi_exec.default_limits,
      ))
      let assert Error("trap: " <> _) = result
      assert simplifile.read(directory <> "/trap.txt") == Ok("ok")
      use result <- promise.map(run(
        scope,
        directory,
        "rename",
        wasi_exec.default_limits,
      ))
      assert result == Ok(wasi_exec.Output(0, <<>>, <<>>))
      assert simplifile.read(directory <> "/first.txt")
        == Error(simplifile.Enoent)
      assert simplifile.read(directory <> "/second.txt") == Ok("ab")
    }
  }
}

// CI sets EYG_WASI_RUN to the same runner used for the Cloud tests.
pub fn runner_test() {
  case envoy.get("EYG_WASI_RUN") {
    Error(_) -> promise.resolve(Nil)
    Ok(_) -> {
      use scope, directory <- in_directory
      let limits = wasi_exec.default_limits
      let assert Ok(Nil) = simplifile.write(directory <> "/in.txt", "hello")
      use result <- promise.await(run(scope, directory, "echo", limits))
      assert result == Ok(wasi_exec.Output(3, <<0, 255, 1>>, <<>>))
      assert simplifile.read(directory <> "/out.txt") == Ok("written by wasm")
      use result <- promise.await(run(scope, directory, "read", limits))
      assert result == Ok(wasi_exec.Output(0, <<0, 0, "hello">>, <<>>))
      use result <- promise.await(run(scope, directory, "trap", limits))
      let assert Error("trap: " <> _) = result
      use result <- promise.map(run(
        scope,
        directory,
        "spin",
        wasi_exec.Limits(..limits, fuel: 1000),
      ))
      assert result == Error("out of fuel")
    }
  }
}

fn spawn_guest(scope, directory, module) {
  let input = wasi_exec.Input(module, ["--window"], directory, <<>>)
  wasm.spawn(scope, input, None, wasi_exec.default_limits)
}

pub fn interactive_streams_test() {
  case envoy.get("EYG_WASI_RUN") {
    Error(_) -> promise.resolve(Nil)
    Ok(_) -> {
      use scope, directory <- in_directory
      use result <- promise.await(spawn_guest(
        scope,
        directory,
        fixture("interactive"),
      ))
      let assert Ok(handle) = result
      let request = child.perform(scope, _)
      let read = fn(timeout, limit) {
        request(process.Read(handle, 1, 10, timeout, limit))
      }
      use result <- promise.await(read(1, 10))
      let assert Error(_) = result
      use result <- promise.await(request(process.Write(handle, 1, <<0>>)))
      let assert Error(_) = result
      use result <- promise.await(
        request(process.Write(handle, 0, <<255, 0, 10, 42, 10>>)),
      )
      assert result == Ok(process.Success)
      use result <- promise.await(read(3000, 1))
      let assert Error(_) = result
      use result <- promise.await(read(3000, 2))
      assert result == Ok(process.Bytes(<<255, 0>>))
      use result <- promise.await(read(3000, 1))
      assert result == Ok(process.Bytes(<<42>>))
      use result <- promise.await(
        request(process.Write(handle, 0, <<"again\n">>)),
      )
      assert result == Ok(process.Success)
      use result <- promise.await(read(3000, 5))
      assert result == Ok(process.Bytes(<<"again">>))
      use result <- promise.await(request(process.Stop(handle)))
      assert result == Ok(process.Success)
      use result <- promise.map(read(3000, 1))
      assert result == Error("Unknown process")
    }
  }
}

pub fn interactive_snapshot_and_exit_test() {
  case envoy.get("EYG_WASI_RUN") {
    Error(_) -> promise.resolve(Nil)
    Ok(_) -> {
      use scope, directory <- in_directory
      use result <- promise.await(
        spawn_guest(scope, directory, <<"not a wasm module">>),
      )
      let assert Error("invalid WebAssembly module: " <> _) = result
      use result <- promise.await(spawn_guest(scope, directory, fixture("echo")))
      let assert Ok(handle) = result
      use result <- promise.await(child.perform(
        scope,
        process.Write(handle, 0, <<>>),
      ))
      assert result == Ok(process.Success)
      use result <- promise.await(child.perform(
        scope,
        process.Read(handle, 1, 10, 3000, 1),
      ))
      assert result == Error("Process pipe closed")
      assert simplifile.is_file(directory <> "/out.txt") == Ok(False)
      use result <- promise.map(child.perform(scope, process.Stop(handle)))
      assert result == Ok(process.Success)
    }
  }
}
