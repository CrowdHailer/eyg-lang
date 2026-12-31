// A WASI command for testing WasiExec, each argument is an operation and its paths separated by commas.
// Prints the result of each operation, then exits. Compile after any change with
// rustc files.rs --edition 2024 --target wasm32-wasip1 -C opt-level=z -C lto -C panic=abort -C strip=symbols
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::time::{SystemTime, UNIX_EPOCH};

fn operation(parts: &[&str]) -> io::Result<String> {
    let done = |()| "ok".to_string();
    match parts {
        ["read", path] => fs::read_to_string(path),
        ["write", path, text] => fs::write(path, text).map(done),
        ["append", path, text] => {
            let mut file = OpenOptions::new().append(true).create(true).open(path)?;
            file.write_all(text.as_bytes()).map(done)
        }
        ["new", path] => File::create_new(path).map(|_| "ok".to_string()),
        // Overwrite from an offset, then read all of the file with the same descriptor.
        ["seek", path, offset, text] => {
            let mut file = OpenOptions::new().read(true).write(true).open(path)?;
            file.seek(SeekFrom::Start(offset.parse().unwrap()))?;
            file.write_all(text.as_bytes())?;
            let end = file.seek(SeekFrom::End(0))?;
            file.rewind()?;
            let mut contents = String::new();
            file.read_to_string(&mut contents)?;
            Ok(format!("{end} {contents}"))
        }
        ["truncate", path, size] => {
            let file = OpenOptions::new().write(true).open(path)?;
            file.set_len(size.parse().unwrap()).map(done)
        }
        ["list", path] => {
            let mut names = Vec::new();
            for entry in fs::read_dir(path)? {
                let entry = entry?;
                let slash = if entry.file_type()?.is_dir() { "/" } else { "" };
                names.push(format!("{}{slash}", entry.file_name().to_str().unwrap()));
            }
            names.sort();
            Ok(names.join(" "))
        }
        ["count", path] => Ok(fs::read_dir(path)?.count().to_string()),
        ["mkdir", path] => fs::create_dir(path).map(done),
        ["mkdirs", path] => fs::create_dir_all(path).map(done),
        ["rename", from, to] => fs::rename(from, to).map(done),
        ["link", from, to] => fs::hard_link(from, to).map(done),
        #[allow(deprecated)]
        ["symlink", from, to] => fs::soft_link(from, to).map(done),
        ["remove", path] => fs::remove_file(path).map(done),
        ["rmdir", path] => fs::remove_dir(path).map(done),
        ["clear", path] => fs::remove_dir_all(path).map(done),
        ["real", path] => fs::canonicalize(path).map(|p| p.to_str().unwrap().to_string()),
        ["modified", path] => {
            let modified = fs::metadata(path)?.modified()?;
            Ok(modified.duration_since(UNIX_EPOCH).unwrap().as_secs().to_string())
        }
        ["now"] => {
            let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
            Ok(now.as_secs().to_string())
        }
        ["stdin"] => io::read_to_string(io::stdin()),
        ["trap"] => std::process::abort(),
        _ => panic!("unknown operation"),
    }
}

fn main() {
    for argument in std::env::args().skip(1) {
        let parts: Vec<&str> = argument.split(',').collect();
        match operation(&parts) {
            Ok(text) => println!("{text}"),
            // Errors without a number are from the standard library.
            Err(error) => println!("error {}", error.raw_os_error().unwrap_or(-1)),
        }
    }
}
