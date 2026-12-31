//! The operations a WASI import can perform on its one granted directory.

pub mod errno {
    pub const ACCES: u16 = 2;
    pub const BADF: u16 = 8;
    pub const BUSY: u16 = 10;
    pub const EXIST: u16 = 20;
    pub const FAULT: u16 = 21;
    pub const INVAL: u16 = 28;
    pub const ISDIR: u16 = 31;
    pub const NOENT: u16 = 44;
    pub const NOSPC: u16 = 51;
    pub const NOSYS: u16 = 52;
    pub const NOTDIR: u16 = 54;
    pub const NOTEMPTY: u16 = 55;
    pub const NOTSUP: u16 = 58;
    pub const SPIPE: u16 = 70;
    pub const NOTCAPABLE: u16 = 76;
}

/// A WASI error number returned to the command.
#[derive(Debug)]
pub struct Fail(pub u16);

impl From<u16> for Fail {
    fn from(errno: u16) -> Self {
        Fail(errno)
    }
}

pub type Outcome<T> = std::result::Result<T, Fail>;

pub struct Stat {
    pub ino: u64,
    pub directory: bool,
    pub size: u64,
}

pub struct Open {
    pub read: bool,
    pub write: bool,
    pub create: bool,
    pub exclusive: bool,
    pub truncate: bool,
    pub directory: bool,
}

/// Resolve a path from a directory to absolute components. Paths cannot leave the root.
pub fn resolve(base: &[String], path: &[u8]) -> Outcome<Vec<String>> {
    let path = std::str::from_utf8(path).map_err(|_| Fail(errno::INVAL))?;
    if path.contains('\0') {
        return Err(errno::INVAL.into());
    }
    let mut parts = base.to_vec();
    for part in path.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                if parts.pop().is_none() {
                    return Err(errno::NOTCAPABLE.into());
                }
            }
            name if name.len() > 255 || parts.len() >= 128 => return Err(errno::INVAL.into()),
            name => parts.push(name.to_string()),
        }
    }
    Ok(parts)
}
