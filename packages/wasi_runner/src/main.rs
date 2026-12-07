//! Run a WASI (preview 1) command so that its result depends only on its inputs.
//!
//! The module sees a directory of a box as `/`, its arguments and its stdin, nothing else.
//! The directory is a UnixFS tree, its blocks are fetched from the host by CID as the module reads them,
//! and the blocks of everything it changed are sent back with the CID of the directory it left.
//! See `fs.rs` for the file system and `wasi.rs` for the imports.
//!
//! Work is bounded by fuel rather than time, so running out is the same on every machine.
//! Floating point NaNs are canonicalised and relaxed SIMD is deterministic.
//!
//! The host talks to this process over stdin and stdout, see `channel.rs`.
//! The outcome is one line: `exit <status>`, `out-of-fuel`, `trap <message>` or `invalid-module <message>`.
//! This process exits non zero only when the host failed, such as a block that could not be fetched.

mod channel;
mod dag;
mod fs;
mod wasi;

use anyhow::{Context, Result, bail};
use std::collections::HashMap;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::path::{Path, PathBuf};
use wasmtime::{Config, Engine, Linker, Module, Store, StoreLimitsBuilder, Trap};

struct Options {
    module: dag::Cid,
    root: dag::Cid,
    cache: Option<PathBuf>,
    fuel: u64,
    max_memory: usize,
    max_output: usize,
    max_write: u64,
    argv0: String,
    args: Vec<String>,
}

fn main() {
    if let Err(error) = run() {
        eprintln!("eyg-wasi-run: {error:#}");
        std::process::exit(2);
    }
}

fn run() -> Result<()> {
    let options = parse(std::env::args().skip(1).collect())?;
    let mut channel = channel::Channel::new();
    let stdin = match channel.receive()? {
        (b'I', stdin) => stdin,
        (tag, _) => bail!("expected stdin, got frame {}", tag as char),
    };

    let mut config = Config::new();
    config
        .consume_fuel(true)
        .cranelift_nan_canonicalization(true)
        .relaxed_simd_deterministic(true)
        .wasm_threads(false)
        .shared_memory(false);
    let engine = Engine::new(&config)?;
    let module = match load(
        &engine,
        &mut channel,
        &options.module,
        options.cache.as_deref(),
    )? {
        Ok(module) => module,
        Err(reason) => {
            return finish(
                &mut channel,
                None,
                b"",
                b"",
                &format!("invalid-module {reason}"),
            );
        }
    };

    let fs = fs::FileSystem::new(channel, options.root.clone(), options.max_write);
    let limits = StoreLimitsBuilder::new()
        .memory_size(options.max_memory)
        .instances(1)
        .build();
    let mut argv = vec![options.argv0.clone()];
    argv.extend(options.args.iter().cloned());
    let state = wasi::State::new(fs, argv, stdin, options.max_output, limits);
    let mut store = Store::new(&engine, state);
    store.limiter(|state| &mut state.limits);
    store.set_fuel(options.fuel)?;

    let mut linker: Linker<wasi::State> = Linker::new(&engine);
    wasi::add(&mut linker)?;
    let outcome = linker
        .instantiate(&mut store, &module)
        .and_then(|instance| instance.get_typed_func::<(), ()>(&mut store, "_start"))
        .and_then(|start| start.call(&mut store, ()));

    let line = match outcome {
        Ok(()) => "exit 0".to_string(),
        Err(error) => {
            if let Some(failure) = error.downcast_ref::<wasi::HostFailure>() {
                bail!("{failure}");
            } else if let Some(wasi::Exit(code)) = error.downcast_ref::<wasi::Exit>() {
                format!("exit {code}")
            } else if let Some(Trap::OutOfFuel) = error.downcast_ref::<Trap>() {
                "out-of-fuel".to_string()
            } else {
                // The root cause, the context around it is a backtrace.
                let message = format!("{}", error.root_cause());
                format!("trap {}", message.lines().next().unwrap_or(""))
            }
        }
    };
    let state = store.into_data();
    let mut fs = state.fs;
    // The files a module leaves are kept only if it exited.
    let directory = if line.starts_with("exit ") {
        Some(fs.store()?)
    } else {
        None
    };
    finish(fs.channel(), directory, &state.stdout, &state.stderr, &line)
}

fn finish(
    channel: &mut channel::Channel,
    directory: Option<dag::Cid>,
    stdout: &[u8],
    stderr: &[u8],
    line: &str,
) -> Result<()> {
    if let Some(directory) = directory {
        channel.send(b'D', &directory)?;
    }
    channel.send(b'O', stdout)?;
    channel.send(b'E', stderr)?;
    channel.send(b'R', line.as_bytes())
}

/// Compile a module, or load it from the cache, fetching its bytes from the host only if needed.
/// The cache key is the module's CID and the engine's compatibility hash,
/// which covers the wasmtime version and settings, so a cached module is never stale.
/// The inner error is bytes that are not a valid module, the outer is a failure of the host.
fn load(
    engine: &Engine,
    channel: &mut channel::Channel,
    cid: &[u8],
    cache: Option<&Path>,
) -> Result<Result<Module, String>> {
    let mut hasher = DefaultHasher::new();
    engine.precompile_compatibility_hash().hash(&mut hasher);
    let path =
        cache.map(|cache| cache.join(format!("{}-{:016x}.cwasm", dag::hex(cid), hasher.finish())));
    if let Some(path) = &path
        && path.exists()
    {
        // Safe as only this program writes the cache, from modules it compiled.
        if let Ok(module) = unsafe { Module::deserialize_file(engine, path) } {
            return Ok(Ok(module));
        }
    }
    let bytes = channel.get(cid)?;
    if dag::cid(dag::RAW, &bytes) != cid {
        bail!("module does not match its hash");
    }
    let module = match Module::new(engine, &bytes) {
        Ok(module) => module,
        Err(error) => {
            return Ok(Err(format!("{}", error.root_cause())
                .lines()
                .next()
                .unwrap_or("")
                .to_string()));
        }
    };
    if let Some(path) = path {
        std::fs::create_dir_all(path.parent().unwrap())?;
        let partial = path.with_extension(format!("partial{}", std::process::id()));
        std::fs::write(&partial, module.serialize()?)?;
        std::fs::rename(&partial, &path)?;
    }
    Ok(Ok(module))
}

const USAGE: &str = "usage: eyg-wasi-run --module CID_HEX --root CID_HEX --fuel N --max-memory BYTES --max-output BYTES --max-write BYTES [--cache DIR] [--argv0 NAME] [-- ARGS...]";

fn parse(arguments: Vec<String>) -> Result<Options> {
    let mut values = HashMap::new();
    let mut rest = arguments.into_iter();
    let mut args = Vec::new();
    while let Some(flag) = rest.next() {
        if flag == "--" {
            args = rest.collect();
            break;
        }
        let Some(name) = flag.strip_prefix("--") else {
            bail!("unexpected argument {flag}\n{USAGE}")
        };
        let value = rest
            .next()
            .with_context(|| format!("missing value for {flag}\n{USAGE}"))?;
        values.insert(name.to_string(), value);
    }
    let mut take = |name: &str| {
        values
            .remove(name)
            .with_context(|| format!("missing --{name}\n{USAGE}"))
    };
    let module = dag::from_hex(&take("module")?)?;
    let root = dag::from_hex(&take("root")?)?;
    dag::codec(&module)?;
    if dag::codec(&root)? != dag::DAG_PB {
        bail!("the root must be a directory");
    }
    let options = Options {
        module,
        root,
        fuel: take("fuel")?.parse()?,
        max_memory: take("max-memory")?.parse()?,
        max_output: take("max-output")?.parse()?,
        max_write: take("max-write")?.parse()?,
        cache: values.remove("cache").map(PathBuf::from),
        argv0: values.remove("argv0").unwrap_or_else(|| "main".into()),
        args,
    };
    if let Some(unknown) = values.keys().next() {
        bail!("unknown option --{unknown}\n{USAGE}");
    }
    Ok(options)
}
