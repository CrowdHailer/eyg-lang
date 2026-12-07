//! Frames to and from the host on stdin and stdout, each a 4 byte big endian length then a tag and body.
//!
//! From the host: `I` stdin, then `B` block or `N` not found, in answer to each `G`,
//! and `A` allowed or `X` denied, in answer to each `C`.
//! To the host: `G` cid to get a block, `P` codec block to put a block, `C` a read to check against the policy,
//! and once the module has run `D` the CID of the directory it left, `O` stdout, `E` stderr and `R` the outcome.

use anyhow::{Context, Result, bail};
use std::io::{Read, Write};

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
        let mut frame = vec![0u8; u32::from_be_bytes(len) as usize];
        input.read_exact(&mut frame).context("reading from host")?;
        match frame.split_first() {
            Some((tag, body)) => Ok((*tag, body.to_vec())),
            None => bail!("empty frame from host"),
        }
    }

    /// Ask the host if its policy allows a read.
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
