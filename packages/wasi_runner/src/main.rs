//! Run a WASI Preview 1 command with one filesystem mounted as `/`.
//! The CLI grants a local directory. A box supplies a UnixFS root and
//! authorizes individual operations. Guest arguments cannot select a mount.
//!
//! Work is bounded by fuel rather than time, so running out is the same on every machine.
//! Use deterministic floating point and no native code generation.
//!
//! The host talks to this process over stdin and stdout, see `channel.rs`.
//! Outcomes are `exit <status>`, `out-of-fuel`, `trap <message>`,
//! `mount-error <message>` or `invalid-module <message>`.
//! This process exits non zero only when the host failed, such as a block that could not be fetched.

mod channel;
mod dag;
mod fs;
#[cfg(unix)]
mod local;
#[cfg(windows)]
#[path = "windows.rs"]
mod local;
mod native;
mod tree;
mod wasi;
mod window;

use anyhow::{Context, Result, bail};
use std::collections::HashMap;
use wasmi::{Config, Engine, Linker, Module, Store, StoreLimitsBuilder, TrapCode};

enum Mount {
    Local(String),
    Tree(dag::Cid),
}

struct Options {
    interactive: bool,
    window: bool,
    mount: Mount,
    fuel: u64,
    max_memory: usize,
    max_output: usize,
    max_write: u64,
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
    #[cfg(unix)]
    if options.interactive {
        channel::watch_host()?;
    }
    let stdin = channel.stdin()?;

    let mut config = Config::default();
    config.consume_fuel(true);
    let engine = Engine::new(&config);
    let (tag, bytes) = channel.receive()?;
    if tag != b'M' || bytes.len() > 32 * 1024 * 1024 {
        bail!("expected a WebAssembly module of at most 32 MiB");
    }
    let module = match Module::new(&engine, &bytes) {
        Ok(module) => module,
        Err(error) => {
            let reason = error.to_string();
            return finish(
                &mut channel,
                None,
                (!options.interactive).then_some((vec![], vec![])),
                &format!("invalid-module {}", reason.lines().next().unwrap_or("")),
            );
        }
    };

    match &options.mount {
        Mount::Local(path) => {
            let mount = match local::Local::new(path) {
                Ok(mount) => mount,
                Err(error) => {
                    return finish(
                        &mut channel,
                        None,
                        Some((vec![], vec![])),
                        &format!("mount-error {path}: {error}"),
                    );
                }
            };
            let fs = native::Native::new(channel, mount, options.max_write);
            execute(fs, &options, &engine, &module, stdin)
        }
        Mount::Tree(root) => {
            let fs = tree::Tree::new(
                channel,
                root.clone(),
                options.max_write,
                options.interactive,
            );
            execute(fs, &options, &engine, &module, stdin)
        }
    }
}

fn execute<B: fs::Volume>(
    fs: B,
    options: &Options,
    engine: &Engine,
    module: &Module,
    stdin: Vec<u8>,
) -> Result<()> {
    let limits = StoreLimitsBuilder::new()
        .memory_size(options.max_memory)
        .memories(1)
        .tables(8)
        .table_elements(100_000)
        .instances(1)
        .build();
    let mut argv = vec!["main".to_string()];
    argv.extend(options.args.iter().cloned());
    let state = wasi::State::new(
        fs,
        argv,
        stdin,
        options.max_output,
        limits,
        options.interactive,
    );
    let mut store = Store::new(engine, state);
    store.limiter(|state| &mut state.limits);
    store.set_fuel(options.fuel)?;

    let mut linker: Linker<wasi::State<B>> = Linker::new(engine);
    wasi::add(&mut linker)?;
    if options.window {
        window::add(&mut linker)?;
    }
    let outcome = linker
        .instantiate_and_start(&mut store, module)
        .and_then(|instance| instance.get_typed_func::<(), ()>(&mut store, "_start"))
        .and_then(|start| {
            if options.interactive {
                store.data_mut().ready = true;
                store
                    .data_mut()
                    .fs
                    .channel()
                    .send(b'Y', &[])
                    .map_err(|err| wasmi::Error::host(wasi::HostFailure(err.to_string())))?;
            }
            start.call(&mut store, ())
        });

    let line = match outcome {
        Ok(()) => "exit 0".to_string(),
        Err(error) => {
            if let Some(failure) = error.downcast_ref::<wasi::HostFailure>() {
                bail!("{failure}");
            } else if let Some(code) = error.i32_exit_status() {
                format!("exit {code}")
            } else if error.as_trap_code() == Some(TrapCode::OutOfFuel) {
                "out-of-fuel".to_string()
            } else {
                let message = error.to_string();
                format!("trap {}", message.lines().next().unwrap_or(""))
            }
        }
    };
    let state = store.into_data();
    drop(state.window);
    let mut fs = state.fs;
    // Only a normal exit can publish a box revision. Local writes are already visible.
    let directory = if line.starts_with("exit ") {
        fs.finish()?
    } else {
        None
    };
    let output = (!options.interactive).then_some((state.stdout, state.stderr));
    finish(fs.channel(), directory, output, &line)
}

fn finish(
    channel: &mut channel::Channel,
    directory: Option<dag::Cid>,
    output: Option<(Vec<u8>, Vec<u8>)>,
    line: &str,
) -> Result<()> {
    if let Some(directory) = directory {
        channel.send(b'D', &directory)?;
    }
    if let Some((stdout, stderr)) = output {
        channel.send(b'O', &stdout)?;
        channel.send(b'E', &stderr)?;
    }
    channel.send(b'R', line.as_bytes())
}

const USAGE: &str = "usage: eyg-wasi-run [--interactive [--window]] (--directory PATH | --root CID_HEX) --fuel N --max-memory BYTES --max-output BYTES --max-write BYTES [-- ARGS...]";

fn parse(arguments: Vec<String>) -> Result<Options> {
    let mut values = HashMap::new();
    let mut rest = arguments.into_iter().peekable();
    let interactive = rest.next_if(|arg| arg == "--interactive").is_some();
    let window = interactive && rest.next_if(|arg| arg == "--window").is_some();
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
        if values.insert(name.to_string(), value).is_some() {
            bail!("duplicate option {flag}")
        }
    }
    let mount = match (values.remove("directory"), values.remove("root")) {
        (Some(path), None) if !interactive => Mount::Local(path),
        (None, Some(text)) => {
            let root = dag::from_hex(&text)?;
            if dag::codec(&root)? != dag::DAG_PB {
                bail!("the root must be a directory")
            }
            Mount::Tree(root)
        }
        _ => bail!("expected exactly one mount; interactive commands need --root"),
    };
    let mut take = |name: &str| {
        values
            .remove(name)
            .with_context(|| format!("missing --{name}\n{USAGE}"))
    };
    let options = Options {
        interactive,
        window,
        mount,
        fuel: take("fuel")?.parse()?,
        max_memory: take("max-memory")?.parse()?,
        max_output: take("max-output")?.parse()?,
        max_write: take("max-write")?.parse()?,
        args,
    };
    if let Some(unknown) = values.keys().next() {
        bail!("unknown option --{unknown}\n{USAGE}");
    }
    Ok(options)
}

#[test]
fn long_loops_stop_at_the_fuel_limit() {
    // Debug builds must also dispatch guest instructions without growing
    // the native stack on each step.
    let mut config = Config::default();
    config.consume_fuel(true);
    let engine = Engine::new(&config);
    let module = Module::new(&engine, include_bytes!("../fixtures/spin.wasm")).unwrap();
    let mut store = Store::new(&engine, ());
    store.set_fuel(100_000).unwrap();
    let instance = Linker::new(&engine)
        .instantiate_and_start(&mut store, &module)
        .unwrap();
    let start = instance.get_typed_func::<(), ()>(&store, "_start").unwrap();
    let error = start.call(&mut store, ()).unwrap_err();
    assert_eq!(error.as_trap_code(), Some(TrapCode::OutOfFuel));
}
