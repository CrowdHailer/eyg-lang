//! The Gleam compiler as a WASI command.
//!
//! The project directory is expected to be preopened as `/`.
//! Gleam sources are read from `/src` and compiled output is written to `/build`.
//! The command never reads clocks, randomness, environment variables or the network,
//! so the same module run on the same directory always produces the same directory.
//!
//! ```text
//! gleam format                          format every module in /src in place
//! gleam format --stdin                  format source from stdin to stdout
//! gleam compile [javascript|erlang]     compile /src into /build (default javascript)
//! ```

mod memory_filesystem;

use camino::{Utf8Path, Utf8PathBuf};
use gleam_core::{
    analyse::TargetSupport,
    build::{
        ErlangOutput, Mode, NullTelemetry, PackageCompiler, StaleTracker, Target,
        TargetCodegenConfiguration,
    },
    config::PackageConfig,
    io::{FileSystemReader, FileSystemWriter},
    uid::UniqueIdGenerator,
    warning::{VectorWarningEmitterIO, WarningEmitter},
};
use hexpm::version::Version;
use memory_filesystem::MemoryFileSystem;
use std::{collections::HashSet, io::Read, process::ExitCode, rc::Rc};

const SOURCE: &str = "/src";
const BUILD: &str = "/build";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let outcome = match args.as_slice() {
        ["format", "--stdin"] => format_stdin(),
        ["format"] => format_project(),
        ["compile"] | ["compile", "javascript"] => compile(Target::JavaScript),
        ["compile", "erlang"] => compile(Target::Erlang),
        _ => Err(USAGE.to_string()),
    };
    match outcome {
        Ok(()) => ExitCode::SUCCESS,
        Err(reason) => {
            eprintln!("{reason}");
            ExitCode::FAILURE
        }
    }
}

const USAGE: &str = "usage:
  gleam format                       format every module in /src in place
  gleam format --stdin               format source from stdin to stdout
  gleam compile [javascript|erlang]  compile /src into /build";

fn format(source: &str, path: &Utf8Path) -> Result<String, String> {
    let mut output = String::new();
    gleam_format::pretty(&mut output, &source.into(), path).map_err(|e| e.pretty_string())?;
    Ok(output)
}

fn format_stdin() -> Result<(), String> {
    let mut source = String::new();
    std::io::stdin()
        .read_to_string(&mut source)
        .map_err(|e| e.to_string())?;
    print!("{}", format(&source, Utf8Path::new("<stdin>"))?);
    Ok(())
}

fn format_project() -> Result<(), String> {
    for path in gleam_files(Utf8Path::new(SOURCE))? {
        let source = std::fs::read_to_string(&path).map_err(|e| describe(&path, e))?;
        let formatted = format(&source, &path)?;
        if formatted != source {
            std::fs::write(&path, formatted).map_err(|e| describe(&path, e))?;
            eprintln!("formatted {path}");
        }
    }
    Ok(())
}

fn compile(target: Target) -> Result<(), String> {
    let fs = MemoryFileSystem::default();
    for path in gleam_files(Utf8Path::new(SOURCE))? {
        let source = std::fs::read_to_string(&path).map_err(|e| describe(&path, e))?;
        fs.write(&path, &source).map_err(|e| e.pretty_string())?;
    }

    let warnings = VectorWarningEmitterIO::default();
    let outcome = compile_package(fs.clone(), warnings.clone(), target);
    for warning in warnings.take() {
        eprintln!("{}", warning.to_pretty_string());
    }
    outcome.map_err(|error| error.pretty_string())?;

    if target == Target::JavaScript {
        fs.write(
            &Utf8PathBuf::from(BUILD).join("gleam_prelude.mjs"),
            gleam_core::javascript::PRELUDE,
        )
        .map_err(|e| e.pretty_string())?;
    }

    // Only compiled output is copied out, intermediate caches stay in memory.
    let mut outputs: Vec<Utf8PathBuf> = fs
        .files()
        .into_iter()
        .filter(|path| path.starts_with(BUILD))
        .filter(|path| {
            !path.components().any(|c| {
                c.as_str().starts_with("_gleam_artefacts") && path.extension() != Some("erl")
            })
        })
        .collect();
    outputs.sort();
    for path in outputs {
        let bytes = fs.read_bytes(&path).map_err(|e| e.pretty_string())?;
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent).map_err(|e| describe(parent, e))?;
        }
        std::fs::write(&path, bytes).map_err(|e| describe(&path, e))?;
    }
    Ok(())
}

fn compile_package(
    fs: MemoryFileSystem,
    warnings: VectorWarningEmitterIO,
    target: Target,
) -> Result<(), gleam_core::Error> {
    let config = PackageConfig {
        name: "app".into(),
        version: Version::new(1, 0, 0),
        target,
        ..PackageConfig::default()
    };
    let codegen = match target {
        Target::Erlang => TargetCodegenConfiguration::Erlang {
            app_file: None,
            // There is no BEAM compiler inside the module, so emit Erlang source.
            output: ErlangOutput::Textual,
        },
        Target::JavaScript => TargetCodegenConfiguration::JavaScript {
            emit_typescript_definitions: false,
            emit_source_maps: false,
            prelude_location: Utf8PathBuf::from("./gleam_prelude.mjs"),
        },
    };
    let package = Utf8PathBuf::from("/");
    let out = Utf8PathBuf::from(BUILD);
    let lib = Utf8PathBuf::from("/lib");
    let mut compiler = PackageCompiler::new(
        &config,
        Mode::Dev,
        &package,
        &out,
        &lib,
        &codegen,
        UniqueIdGenerator::new(),
        fs,
    );
    compiler.write_entrypoint = false;
    compiler.write_metadata = false;
    compiler.target_support = TargetSupport::Enforced;
    compiler
        .compile(
            &WarningEmitter::new(Rc::new(warnings)),
            &mut imbl::HashMap::new(),
            &mut imbl::HashMap::new(),
            &mut StaleTracker::default(),
            &mut HashSet::new(),
            &NullTelemetry,
        )
        .into_result()
        .map(|_| ())
}

/// All `.gleam` files below a directory, in a stable order.
fn gleam_files(dir: &Utf8Path) -> Result<Vec<Utf8PathBuf>, String> {
    let mut found = Vec::new();
    let mut pending = vec![dir.to_path_buf()];
    while let Some(dir) = pending.pop() {
        for entry in std::fs::read_dir(&dir).map_err(|e| describe(&dir, e))? {
            let entry = entry.map_err(|e| describe(&dir, e))?;
            let name = entry
                .file_name()
                .into_string()
                .map_err(|_| format!("{dir}: non UTF-8 file name"))?;
            let path = dir.join(name);
            let kind = entry.file_type().map_err(|e| describe(&path, e))?;
            if kind.is_dir() {
                pending.push(path);
            } else if path.extension() == Some("gleam") {
                found.push(path);
            }
        }
    }
    found.sort();
    Ok(found)
}

fn describe(path: &Utf8Path, error: std::io::Error) -> String {
    format!("{path}: {error}")
}
