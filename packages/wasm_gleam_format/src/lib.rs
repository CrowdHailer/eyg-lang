//! The Gleam formatter as a pure function from bytes to bytes.
//!
//! The module imports nothing, so it cannot reach files, clocks or the network.
//! The caller writes its input at the pointer returned by `alloc`, then calls `format`.
//! Each call is given a new instance, so memory is never freed.

use camino::Utf8Path;

#[unsafe(no_mangle)]
pub extern "C" fn alloc(len: usize) -> *mut u8 {
    Vec::leak(vec![0; len]).as_mut_ptr()
}

// The compiler links getrandom but formatting never uses it.
// Fail rather than import a source of randomness from the host.
getrandom::register_custom_getrandom!(no_randomness);

fn no_randomness(_: &mut [u8]) -> Result<(), getrandom::Error> {
    Err(getrandom::Error::UNSUPPORTED)
}

/// Input is Gleam source. Output is `ok\n` and the formatted source,
/// or `error\n` and a description of why it does not parse.
///
/// # Safety
/// `ptr` and `len` must describe memory returned by `alloc`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn format(ptr: *const u8, len: usize) -> u64 {
    let input = unsafe { std::slice::from_raw_parts(ptr, len) };
    give(match format_source(input) {
        Ok(formatted) => format!("ok\n{formatted}"),
        Err(reason) => format!("error\n{reason}"),
    })
}

fn format_source(input: &[u8]) -> Result<String, String> {
    let source = std::str::from_utf8(input).map_err(|e| e.to_string())?;
    let mut output = String::new();
    gleam_format::pretty(&mut output, &source.into(), Utf8Path::new("<input>"))
        .map_err(|error| error.pretty_string())?;
    Ok(output)
}

/// Pack where the output is into one number, the pointer in the high 32 bits and the length in the low.
fn give(output: String) -> u64 {
    let bytes = output.into_bytes().leak();
    ((bytes.as_ptr() as u64) << 32) | bytes.len() as u64
}
