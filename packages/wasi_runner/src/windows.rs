//! Walk a drive-local mount one component at a time. Retain handles on all
//! ancestors without write or delete sharing while using a path by name.

use crate::fs::{Fail, Listing, Open, Outcome, Stat, errno};
use anyhow::Context;
use std::fs::{self, File, OpenOptions};
use std::io::{self, ErrorKind};
use std::os::windows::{fs::OpenOptionsExt, io::AsRawHandle};
use std::path::{Component, Path, PathBuf, Prefix};
use windows_sys::Win32::Storage::FileSystem::{
    BY_HANDLE_FILE_INFORMATION, FILE_ATTRIBUTE_DIRECTORY, FILE_ATTRIBUTE_REPARSE_POINT,
    FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_OPEN_REPARSE_POINT, FILE_READ_ATTRIBUTES,
    FILE_SHARE_READ, FILE_TRAVERSE, FILE_TYPE_DISK, GetFileInformationByHandle, GetFileType,
};

pub struct Local {
    path: PathBuf,
    pins: Vec<File>,
}

impl From<io::Error> for Fail {
    fn from(error: io::Error) -> Self {
        Fail::Errno(match error.kind() {
            ErrorKind::PermissionDenied => errno::ACCES,
            ErrorKind::AlreadyExists => errno::EXIST,
            ErrorKind::NotFound => errno::NOENT,
            ErrorKind::InvalidInput | ErrorKind::InvalidFilename => errno::INVAL,
            ErrorKind::NotADirectory => errno::NOTDIR,
            ErrorKind::IsADirectory => errno::ISDIR,
            ErrorKind::DirectoryNotEmpty => errno::NOTEMPTY,
            ErrorKind::StorageFull => errno::NOSPC,
            ErrorKind::ResourceBusy => errno::BUSY,
            ErrorKind::Unsupported => errno::NOTSUP,
            ErrorKind::FileTooLarge => 22,
            ErrorKind::Interrupted => 27,
            ErrorKind::ReadOnlyFilesystem => 69,
            ErrorKind::CrossesDevices => 75,
            _ => 29, // EIO
        })
    }
}

// Windows treats DOS devices as special even before a file extension.
// Also exclude alternate data streams, separators and normalized suffixes.
fn segment(name: &str) -> io::Result<&str> {
    let stem = name
        .split('.')
        .next()
        .unwrap()
        .trim_end_matches(' ')
        .to_ascii_uppercase();
    let device = matches!(
        stem.as_str(),
        "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$" | "CLOCK$"
    ) || matches!(
        stem.strip_prefix("COM")
            .or_else(|| stem.strip_prefix("LPT")),
        Some("0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³")
    );
    if device
        || name.is_empty()
        || name.ends_with(['.', ' '])
        || name.contains(['/', '\\', ':', '*', '?', '"', '<', '>', '|'])
        || name.bytes().any(|b| b < 32)
    {
        return Err(ErrorKind::PermissionDenied.into());
    }
    Ok(name)
}

fn info(file: &File) -> io::Result<Stat> {
    let handle = file.as_raw_handle();
    let mut data = BY_HANDLE_FILE_INFORMATION::default();
    // SAFETY: file owns a live handle and data is an initialized, writable struct.
    unsafe {
        if GetFileType(handle) != FILE_TYPE_DISK {
            return Err(ErrorKind::PermissionDenied.into());
        }
        if GetFileInformationByHandle(handle, &mut data) == 0 {
            return Err(io::Error::last_os_error());
        }
    }
    let directory = data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY != 0;
    if data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT != 0
        || (!directory && data.nNumberOfLinks > 1)
    {
        return Err(ErrorKind::PermissionDenied.into());
    }
    let combine = |hi: u32, lo: u32| (u64::from(hi) << 32) | u64::from(lo);
    Ok(Stat {
        ino: combine(data.nFileIndexHigh, data.nFileIndexLow),
        size: if directory {
            0
        } else {
            combine(data.nFileSizeHigh, data.nFileSizeLow)
        },
        directory,
    })
}

pub fn file_stat(file: &File) -> Outcome<Stat> {
    Ok(info(file)?)
}

fn entry(path: &Path) -> Outcome<Stat> {
    let file = OpenOptions::new()
        .access_mode(FILE_READ_ATTRIBUTES)
        .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)?;
    file_stat(&file)
}

impl Local {
    pub fn new(path: &str) -> anyhow::Result<Self> {
        let mut parts = Path::new(path).components();
        let Some(Component::Prefix(prefix)) = parts.next() else {
            anyhow::bail!("expected an absolute drive path");
        };
        let (Prefix::Disk(drive) | Prefix::VerbatimDisk(drive)) = prefix.kind() else {
            anyhow::bail!("device and network mounts are unsupported");
        };
        anyhow::ensure!(
            parts.next() == Some(Component::RootDir),
            "expected an absolute drive path"
        );
        let mut root = Self {
            path: PathBuf::from(format!("{}:\\", char::from(drive))),
            pins: Vec::new(),
        };
        root.pin()?;
        for part in parts {
            let Component::Normal(name) = part else {
                anyhow::bail!("invalid WASI mount path");
            };
            root.path
                .push(segment(name.to_str().context("invalid mount name")?)?);
            root.pin()?;
        }
        Ok(root)
    }

    fn pin(&mut self) -> io::Result<()> {
        let dir = OpenOptions::new()
            .access_mode(FILE_TRAVERSE | FILE_READ_ATTRIBUTES)
            .share_mode(FILE_SHARE_READ)
            .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
            .open(&self.path)?;
        if !info(&dir)?.directory {
            return Err(ErrorKind::NotADirectory.into());
        }
        self.pins.push(dir);
        Ok(())
    }

    fn directory(&self, path: &[String]) -> Outcome<Self> {
        let mut dir = Self {
            path: self.path.clone(),
            pins: Vec::new(),
        };
        for name in path {
            dir.path.push(segment(name)?);
            dir.pin()?;
        }
        Ok(dir)
    }

    fn target(&self, path: &[String]) -> Outcome<Self> {
        let (leaf, parents) = path.split_last().ok_or(errno::BUSY)?;
        let mut dir = self.directory(parents)?;
        dir.path.push(segment(leaf)?);
        Ok(dir)
    }

    pub fn stat(&self, path: &[String]) -> Outcome<Stat> {
        if path.is_empty() {
            return entry(&self.path);
        }
        entry(&self.target(path)?.path)
    }

    pub fn entries(&self, path: &[String]) -> Outcome<Listing> {
        let dir = self.directory(path)?;
        let mut listing = Vec::new();
        for child in fs::read_dir(&dir.path)? {
            if listing.len() >= 4096 {
                return Err(errno::NOSPC.into());
            }
            let name = child?.file_name().into_string().map_err(|_| errno::INVAL)?;
            let stat = entry(&dir.path.join(segment(&name)?))?;
            listing.push((name, stat.ino, stat.directory));
        }
        listing.sort_unstable_by(|a, b| a.0.cmp(&b.0));
        Ok(listing)
    }

    pub fn open(
        &self,
        path: &[String],
        options: Open,
        can_create: bool,
    ) -> Outcome<(Option<File>, bool)> {
        if options.truncate && !options.write {
            return Err(errno::NOTCAPABLE.into());
        }
        let target = if path.is_empty() {
            self.directory(path)?
        } else {
            self.target(path)?
        };
        let creating = match entry(&target.path) {
            Ok(_) if options.create && options.exclusive => return Err(errno::EXIST.into()),
            Ok(item) if item.directory && options.truncate => return Err(errno::ISDIR.into()),
            Ok(item) if item.directory => return Ok((None, false)),
            Ok(_) if options.directory => return Err(errno::NOTDIR.into()),
            Ok(_) => false,
            Err(Fail::Errno(errno::NOENT)) if options.create => {
                if options.directory {
                    return Err(errno::INVAL.into());
                }
                if !can_create {
                    return Err(errno::NOSPC.into());
                }
                true
            }
            Err(e) => return Err(e),
        };
        let mut flags = OpenOptions::new();
        flags
            .read(options.read)
            .write(options.write || creating)
            .create_new(creating)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
        if !creating && !options.read && !options.write {
            flags.access_mode(FILE_READ_ATTRIBUTES);
        }
        let file = flags.open(&target.path)?;
        // Validate the actual opened file before any destructive operation.
        if file_stat(&file)?.directory {
            return Err(errno::ISDIR.into());
        }
        if options.truncate && !creating {
            file.set_len(0)?;
        }
        Ok((Some(file), creating))
    }

    pub fn mkdir(&self, path: &[String]) -> Outcome<()> {
        if path.is_empty() {
            return Err(errno::EXIST.into());
        }
        Ok(fs::create_dir(&self.target(path)?.path)?)
    }

    pub fn remove(&self, path: &[String], directory: bool) -> Outcome<()> {
        let item = self.target(path)?;
        entry(&item.path)?;
        if directory {
            fs::remove_dir(item.path)?;
        } else {
            fs::remove_file(item.path)?;
        }
        Ok(())
    }

    pub fn rename(&self, from: &[String], to: &[String]) -> Outcome<()> {
        let src = self.target(from)?;
        let dst = self.target(to)?;
        entry(&src.path)?;
        match entry(&dst.path) {
            Ok(_) | Err(Fail::Errno(errno::NOENT)) => {}
            Err(e) => return Err(e),
        }
        Ok(fs::rename(src.path, dst.path)?)
    }
}

#[test]
fn paths_reject_win32_aliases_and_streams() {
    for name in [
        "", ".", "..", "a.", "b ", "c:d", "a\\b", "a/b", "NUL", "Com1.txt", "lpt²", "con .txt",
        "AUX", "conout$",
    ] {
        assert!(segment(name).is_err(), "{name}");
    }
    assert!(segment("compiler.txt").is_ok());
    assert!(segment(".config").is_ok());
}
