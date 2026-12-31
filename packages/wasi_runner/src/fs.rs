//! The operations a WASI import can perform on its one granted directory.
use crate::channel::Channel;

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

/// Why an operation did not complete: an error number for the module,
/// or a failure of the host, such as a missing block, which stops the run without an answer.
#[derive(Debug)]
pub enum Fail {
    Errno(u16),
    Host(anyhow::Error),
}

impl From<u16> for Fail {
    fn from(errno: u16) -> Self {
        Fail::Errno(errno)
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

pub type Listing = Vec<(String, u64, bool)>;

pub trait Volume: 'static {
    type File: Clone;
    fn channel(&mut self) -> &mut Channel;
    fn finish(&mut self) -> anyhow::Result<Option<Vec<u8>>> {
        Ok(None)
    }
    fn stat(&mut self, path: &[String]) -> Outcome<Stat>;
    fn file_stat(&self, file: &Self::File) -> Outcome<Stat>;
    /// None is a directory. A file retains its identity across renames.
    fn open(&mut self, path: &[String], options: Open) -> Outcome<Option<Self::File>>;
    fn entries(&mut self, path: &[String]) -> Outcome<Listing>;
    fn mkdir(&mut self, path: &[String]) -> Outcome<()>;
    fn remove(&mut self, path: &[String], directory: bool) -> Outcome<()>;
    fn rename(&mut self, from: &[String], to: &[String]) -> Outcome<()>;
    /// A removed or replaced open file has no path in the mount.
    fn read(
        &mut self,
        path: Option<&[String]>,
        file: &Self::File,
        offset: u64,
        len: usize,
    ) -> Outcome<Vec<u8>>;
    /// None means append. Return bytes written and the resulting position.
    fn write(
        &mut self,
        path: Option<&[String]>,
        file: &Self::File,
        offset: Option<u64>,
        data: &[u8],
    ) -> Outcome<(usize, u64)>;
    fn resize(&mut self, path: Option<&[String]>, file: &Self::File, size: u64) -> Outcome<()>;
    fn sync(&mut self, _file: &Self::File, _data_only: bool) -> Outcome<()> {
        Ok(())
    }
}

/// Resolve a path from a directory to absolute components. Paths cannot leave the root.
pub fn resolve(base: &[String], path: &[u8]) -> Outcome<Vec<String>> {
    let path = std::str::from_utf8(path).map_err(|_| Fail::Errno(errno::INVAL))?;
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
