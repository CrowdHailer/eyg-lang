import eyg/cli/internal/config
import eyg/compiler
import eyg/compiler/js
import gleam/dict
import loam/source as source_io
import loam/system
import touch_grass/source

pub fn execute(
  input: source.Input,
  _config: config.Config,
) -> system.Effect(Result(Int, String)) {
  use loaded <- system.then(source_io.load(input))
  use #(source, _cwd) <- system.try(loaded)
  use Nil <- system.then(
    system.stdout(compiler.to_js(source, dict.new(), js.basic)),
  )
  system.Done(Ok(0))
}
