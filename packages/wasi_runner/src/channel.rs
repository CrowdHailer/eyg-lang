//! Frames on stdin and stdout start with a 4-byte big-endian length, then a tag and body.
//! The host sends `I` for guest stdin, `M` for the module and answers `G` with a block (`B`) or missing (`N`).
//! UnixFS mounts check operations with `C` and wait for approval (`A`) or denial (`X`).
//! On normal exit they send changed blocks (`P`) and the resulting directory CID (`D`).
//! Local mounts perform file operations directly. Both send output (`O`, `E`) and outcome (`R`).
//!
//! Interactive runs announce readiness with `Y`, stream `O` and `E` immediately,
//! and request a new `I` packet by sending `S` when guest stdin runs dry.

use anyhow::{Context, Result, bail};
use std::io::{Read, Write};

pub const MAX_FRAME: usize = 64 * 1024 * 1024;

pub struct Channel {
    input: std::io::Stdin,
    output: std::io::Stdout,
}

impl Channel {
    pub fn new() -> Self {
        Channel {
            input: std::io::stdin(),
            output: std::io::stdout(),
        }
    }

    pub fn send(&mut self, tag: u8, body: &[u8]) -> Result<()> {
        if body.len() >= MAX_FRAME {
            bail!("runner frame too large");
        }
        let mut out = self.output.lock();
        out.write_all(&((body.len() + 1) as u32).to_be_bytes())?;
        out.write_all(&[tag])?;
        out.write_all(body)?;
        out.flush()?;
        Ok(())
    }

    pub fn receive(&mut self) -> Result<(u8, Vec<u8>)> {
        let mut input = self.input.lock();
        let mut len = [0u8; 4];
        input.read_exact(&mut len).context("reading from host")?;
        let len = u32::from_be_bytes(len) as usize;
        if len == 0 || len > MAX_FRAME {
            bail!("invalid runner frame length");
        }
        let mut frame = vec![0u8; len];
        input.read_exact(&mut frame).context("reading from host")?;
        let tag = frame.remove(0);
        Ok((tag, frame))
    }

    pub fn stdin(&mut self) -> Result<Vec<u8>> {
        match self.receive()? {
            (b'I', bytes) => Ok(bytes),
            (tag, _) => bail!("expected stdin, got frame {}", tag as char),
        }
    }

    /// Ask the host if its policy allows a file operation.
    pub fn check(&mut self, request: &[u8]) -> Result<bool> {
        self.send(b'C', request)?;
        match self.receive()? {
            (b'A', _) => Ok(true),
            (b'X', _) => Ok(false),
            (tag, _) => bail!("unexpected frame {}", tag as char),
        }
    }

    pub fn get(&mut self, cid: &[u8]) -> Result<Vec<u8>> {
        self.send(b'G', cid)?;
        match self.receive()? {
            (b'B', block) => Ok(block),
            (b'N', _) => bail!("block {} not found", crate::dag::hex(cid)),
            (tag, _) => bail!("unexpected frame {}", tag as char),
        }
    }
}

/// A stopped port closes the control pipe. An interactive guest may be
/// waiting on another device or using CPU without calling the host again.
/// Watch only for disconnect so this thread never consumes input frames.
#[cfg(unix)]
pub fn watch_host() -> std::io::Result<()> {
    std::thread::Builder::new().spawn(|| {
        let mut pipe = libc::pollfd {
            fd: libc::STDIN_FILENO,
            #[cfg(target_os = "linux")]
            events: libc::POLLRDHUP,
            #[cfg(not(target_os = "linux"))]
            events: 0,
            revents: 0,
        };
        loop {
            // SAFETY: one live pollfd, used only by this thread.
            let n = unsafe { libc::poll(&mut pipe, 1, -1) };
            if n == -1 && std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted
            {
                continue;
            }
            std::process::exit(0);
        }
    })?;
    Ok(())
}
