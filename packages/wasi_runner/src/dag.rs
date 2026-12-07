//! Content identifiers and UnixFS blocks, encoded exactly as `packages/unixfs` encodes them.
//!
//! A file is a raw block (codec 0x55) of its bytes.
//! A directory is a dag-pb block (codec 0x70): its links sorted by name, then the UnixFS data `{Type: Directory}`.
//! A CID is v1 with a sha256 multihash, kept as its binary form.

use anyhow::{Result, bail};
use sha2::{Digest, Sha256};

pub const RAW: u8 = 0x55;
pub const DAG_PB: u8 = 0x70;

pub type Cid = Vec<u8>;

pub fn cid(codec: u8, block: &[u8]) -> Cid {
    let mut cid = vec![0x01, codec, 0x12, 0x20];
    cid.extend_from_slice(&Sha256::digest(block));
    cid
}

pub fn codec(cid: &[u8]) -> Result<u8> {
    match cid {
        [0x01, codec @ (RAW | DAG_PB), 0x12, 0x20, digest @ ..] if digest.len() == 32 => Ok(*codec),
        _ => bail!("unsupported CID {}", hex(cid)),
    }
}

pub fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn from_hex(text: &str) -> Result<Vec<u8>> {
    if !text.len().is_multiple_of(2) {
        bail!("invalid hex");
    }
    (0..text.len())
        .step_by(2)
        .map(|i| Ok(u8::from_str_radix(&text[i..i + 2], 16)?))
        .collect()
}

/// A link of a directory, `size` is the cumulative size of everything below it.
#[derive(Debug, Clone, PartialEq)]
pub struct Link {
    pub name: String,
    pub cid: Cid,
    pub size: u64,
}

fn varint(out: &mut Vec<u8>, mut value: u64) {
    while value >= 0x80 {
        out.push((value as u8) | 0x80);
        value >>= 7;
    }
    out.push(value as u8);
}

fn bytes_field(out: &mut Vec<u8>, field: u64, bytes: &[u8]) {
    varint(out, field << 3 | 2);
    varint(out, bytes.len() as u64);
    out.extend_from_slice(bytes);
}

/// Encode a directory, links must already be sorted by name.
pub fn encode_directory(links: &[Link]) -> Vec<u8> {
    let mut out = Vec::new();
    for link in links {
        let mut inner = Vec::new();
        bytes_field(&mut inner, 1, &link.cid);
        bytes_field(&mut inner, 2, link.name.as_bytes());
        varint(&mut inner, 3 << 3);
        varint(&mut inner, link.size);
        bytes_field(&mut out, 2, &inner);
    }
    bytes_field(&mut out, 1, &[0x08, 0x01]);
    out
}

enum Field<'a> {
    Varint(u64),
    Bytes(&'a [u8]),
}

fn read_varint(bytes: &[u8], at: &mut usize) -> Result<u64> {
    let mut value = 0u64;
    for shift in (0..64).step_by(7) {
        let Some(byte) = bytes.get(*at) else {
            bail!("truncated varint")
        };
        *at += 1;
        value |= u64::from(byte & 0x7f) << shift;
        if byte & 0x80 == 0 {
            return Ok(value);
        }
    }
    bail!("varint too long")
}

fn fields(bytes: &[u8]) -> Result<Vec<(u64, Field<'_>)>> {
    let mut at = 0;
    let mut fields = Vec::new();
    while at < bytes.len() {
        let tag = read_varint(bytes, &mut at)?;
        let field = match tag & 7 {
            0 => Field::Varint(read_varint(bytes, &mut at)?),
            2 => {
                let len = read_varint(bytes, &mut at)? as usize;
                let Some(value) = bytes.get(at..at + len) else {
                    bail!("truncated field")
                };
                at += len;
                Field::Bytes(value)
            }
            wire => bail!("unsupported wire type {wire}"),
        };
        fields.push((tag >> 3, field));
    }
    Ok(fields)
}

pub fn decode_directory(block: &[u8]) -> Result<Vec<Link>> {
    let mut links = Vec::new();
    let mut directory = false;
    for (field, value) in fields(block)? {
        match (field, value) {
            (1, Field::Bytes([0x08, 0x01])) => directory = true,
            (2, Field::Bytes(link)) => {
                let (mut cid, mut name, mut size) = (None, None, None);
                for (field, value) in fields(link)? {
                    match (field, value) {
                        (1, Field::Bytes(bytes)) => cid = Some(bytes.to_vec()),
                        (2, Field::Bytes(bytes)) => name = Some(String::from_utf8(bytes.to_vec())?),
                        (3, Field::Varint(value)) => size = Some(value),
                        _ => bail!("invalid link"),
                    }
                }
                match (cid, name, size) {
                    (Some(cid), Some(name), Some(size)) => links.push(Link { name, cid, size }),
                    _ => bail!("incomplete link"),
                }
            }
            _ => bail!("not a UnixFS directory"),
        }
    }
    if !directory {
        bail!("not a UnixFS directory");
    }
    Ok(links)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn empty_directory_is_the_well_known_ipfs_block() {
        assert_eq!(encode_directory(&[]), vec![0x0a, 0x02, 0x08, 0x01]);
        // bafybeiczsscdsbs7ffqz55asqdf3smv6klcw3gofszvwlyarci47bgf354
        assert_eq!(
            hex(&cid(DAG_PB, &encode_directory(&[]))),
            "0170122059948439065f29619ef41280cbb932be52c56d99c5966b65e0111239f098bbef"
        );
    }

    #[test]
    fn directory_round_trip() {
        let links = vec![
            Link {
                name: "a.txt".into(),
                cid: cid(RAW, b"a"),
                size: 1,
            },
            Link {
                name: "long".repeat(40),
                cid: cid(DAG_PB, b"x"),
                size: 300,
            },
        ];
        assert_eq!(decode_directory(&encode_directory(&links)).unwrap(), links);
    }
}
