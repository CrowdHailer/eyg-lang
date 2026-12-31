//! Run the module supplied on stdin with one directory and no host environment.
mod fs;
#[cfg(unix)]
mod local;
#[cfg(windows)]
#[path = "windows.rs"]
mod local;
mod native;
mod wasi;

use anyhow::{Context, Result, bail, ensure};
use std::io::{self, Read, Write};
use wasmi::{Config, Engine, Linker, Module, Store, StoreLimitsBuilder, TrapCode};

const MIB: usize = 1024 * 1024;
const FUEL: u64 = 2_000_000_000;

fn main() {
    if let Err(error) = run() {
        eprintln!("{error:#}");
        std::process::exit(1);
    }
}

fn run() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let path = args.next().context("missing directory")?;
    let argv = std::iter::once("main".to_string()).chain(args).collect();
    let mount =
        local::Local::new(&path).with_context(|| format!("Cannot mount WASI directory: {path}"))?;
    let fs = native::Native::new(mount, (32 * MIB) as u64);

    let mut input = io::stdin().lock();
    let mut size = [0; 4];
    input.read_exact(&mut size)?;
    let size = u32::from_be_bytes(size) as usize;
    ensure!(size <= 32 * MIB, "Module exceeds 32 MiB");
    let mut module = vec![0; size];
    input.read_exact(&mut module)?;
    let mut stdin = Vec::new();
    input.take((64 * MIB + 1) as u64).read_to_end(&mut stdin)?;
    ensure!(stdin.len() <= 64 * MIB, "WASI stdin exceeds 64 MiB");

    let (exit, state) = execute(fs, &module, argv, stdin, FUEL)?;
    // Preserve the full guest status, including nonzero exits. A failing
    // runner uses its own exit code and sends a diagnostic on stderr.
    let mut out = io::stdout().lock();
    out.write_all(&exit.to_be_bytes())?;
    out.write_all(&state.stdout)?;
    io::stderr().write_all(&state.stderr)?;
    Ok(())
}

fn execute(
    fs: native::Native,
    bytes: &[u8],
    argv: Vec<String>,
    stdin: Vec<u8>,
    fuel: u64,
) -> Result<(i32, wasi::State)> {
    let mut config = Config::default();
    config.consume_fuel(true);
    let engine = Engine::new(&config);
    let module = Module::new(&engine, bytes).context("invalid WebAssembly module")?;
    let limits = StoreLimitsBuilder::new()
        .memory_size(256 * MIB)
        .memories(1)
        .tables(8)
        .table_elements(100_000)
        .instances(1)
        .build();
    let state = wasi::State::new(fs, argv, stdin, 8 * MIB, limits);
    let mut store = Store::new(&engine, state);
    store.limiter(|state| &mut state.limits);
    store.set_fuel(fuel)?;
    let mut linker = Linker::new(&engine);
    wasi::add(&mut linker)?;
    let outcome = linker
        .instantiate_and_start(&mut store, &module)
        .and_then(|instance| instance.get_typed_func::<(), ()>(&mut store, "_start"))
        .and_then(|start| start.call(&mut store, ()));
    let exit = match outcome {
        Ok(()) => 0,
        Err(error) if error.as_trap_code() == Some(TrapCode::OutOfFuel) => bail!("out of fuel"),
        Err(error) => match error.i32_exit_status() {
            Some(code) => code,
            None => bail!("trap: {error}"),
        },
    };
    Ok((exit, store.into_data()))
}

#[test]
fn long_loops_stop_at_the_fuel_limit() {
    let path = std::env::current_dir().unwrap().canonicalize().unwrap();
    let mount = local::Local::new(path.to_str().unwrap()).unwrap();
    let result = execute(
        native::Native::new(mount, 0),
        include_bytes!("../fixtures/spin.wasm"),
        vec![],
        vec![],
        100_000,
    );
    assert_eq!(result.err().unwrap().to_string(), "out of fuel");
}
