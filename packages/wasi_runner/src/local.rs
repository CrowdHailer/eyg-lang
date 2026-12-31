//! The CLI mount is a pinned directory descriptor. Resolve each component
//! relative to its parent, without following links, even after a guest rename.

use crate::fs::{Fail, Open, Outcome, Stat as Info, errno};
use rustix::fs::{self, AtFlags, Dir, FileType, Mode, OFlags, Stat};
use rustix::io::Errno;
use std::fs::File;
use std::os::fd::OwnedFd;
use std::path::{Component, Path};

pub struct Local(OwnedFd);

impl From<Errno> for Fail {
    fn from(e: Errno) -> Self {
        // WASI Preview 1 has its own numbering, independent of the host OS.
        Fail::Errno(match e {
            Errno::ACCESS | Errno::PERM | Errno::LOOP => errno::ACCES,
            Errno::BADF => errno::BADF,
            Errno::BUSY => errno::BUSY,
            Errno::EXIST => errno::EXIST,
            Errno::INVAL => errno::INVAL,
            Errno::ISDIR => errno::ISDIR,
            Errno::NOENT => errno::NOENT,
            Errno::NOSPC => errno::NOSPC,
            Errno::NOTDIR => errno::NOTDIR,
            Errno::NOTEMPTY => errno::NOTEMPTY,
            Errno::NOTSUP => errno::NOTSUP,
            Errno::FBIG => 22,
            Errno::INTR => 27,
            Errno::MFILE => 33,
            Errno::NAMETOOLONG => 37,
            Errno::ROFS => 69,
            Errno::XDEV => 75,
            _ => 29, // EIO
        })
    }
}

impl From<std::io::Error> for Fail {
    fn from(e: std::io::Error) -> Self {
        Errno::from_io_error(&e).unwrap_or(Errno::IO).into()
    }
}

fn segment(name: &str) -> Outcome<&str> {
    if matches!(name, "" | "." | "..") || name.contains(['/', '\\', ':', '\0']) {
        return Err(errno::NOTCAPABLE.into());
    }
    Ok(name)
}

fn directory_flags() -> OFlags {
    // Search permission on a parent need not grant permission to list it.
    #[cfg(any(target_os = "linux", target_os = "android"))]
    let access = OFlags::PATH;
    #[cfg(not(any(target_os = "linux", target_os = "android")))]
    let access = OFlags::RDONLY;
    access | OFlags::DIRECTORY | OFlags::CLOEXEC | OFlags::NOFOLLOW
}

fn info(stat: Stat) -> Outcome<Info> {
    let directory = match FileType::from_raw_mode(stat.st_mode) {
        FileType::Directory => true,
        FileType::RegularFile if stat.st_nlink == 1 => false,
        _ => return Err(errno::ACCES.into()),
    };
    Ok(Info {
        directory,
        size: if directory { 0 } else { stat.st_size as u64 },
        ino: stat.st_ino as u64,
    })
}

fn entry(parent: &OwnedFd, name: &str) -> Outcome<Info> {
    info(fs::statat(parent, name, AtFlags::SYMLINK_NOFOLLOW)?)
}

impl Local {
    pub fn new(path: &str) -> anyhow::Result<Self> {
        let mut parts = Path::new(path).components();
        anyhow::ensure!(
            parts.next() == Some(Component::RootDir),
            "expected an absolute WASI directory"
        );
        let flags = directory_flags();
        let mut dir = fs::open("/", flags, Mode::empty())?;
        for part in parts {
            let Component::Normal(name) = part else {
                anyhow::bail!("invalid WASI mount path");
            };
            dir = fs::openat(dir, name, flags, Mode::empty())?;
        }
        Ok(Self(dir))
    }

    fn directory(&self, path: &[String]) -> Outcome<OwnedFd> {
        let mut dir = self.0.try_clone()?;
        for name in path {
            dir = fs::openat(dir, segment(name)?, directory_flags(), Mode::empty())?;
        }
        Ok(dir)
    }

    fn parent<'a>(&self, path: &'a [String]) -> Outcome<(OwnedFd, &'a str)> {
        let (name, parent) = path.split_last().ok_or(errno::BUSY)?;
        Ok((self.directory(parent)?, segment(name)?))
    }

    pub fn stat(&self, path: &[String]) -> Outcome<Info> {
        if path.is_empty() {
            return info(fs::fstat(&self.0)?);
        }
        let (parent, name) = self.parent(path)?;
        entry(&parent, name)
    }

    pub fn entries(&self, path: &[String]) -> Outcome<Vec<(String, u64, bool)>> {
        let parent = self.directory(path)?;
        let flags = OFlags::DIRECTORY | OFlags::CLOEXEC | OFlags::RDONLY;
        let dir = Dir::new(fs::openat(&parent, ".", flags, Mode::empty())?)?;
        let mut entries = Vec::new();
        for child in dir {
            let child = child?;
            let name = child.file_name().to_str().map_err(|_| errno::INVAL)?;
            if matches!(name, "." | "..") {
                continue;
            }
            if entries.len() >= 4096 {
                return Err(errno::NOSPC.into());
            }
            let item = entry(&parent, segment(name)?)?;
            entries.push((name.to_owned(), item.ino, item.directory));
        }
        entries.sort_unstable_by(|a, b| a.0.cmp(&b.0));
        Ok(entries)
    }

    /// Return the file descriptor (None for a directory) and whether this
    /// call added an entry. Only a successful create spends the entry budget.
    pub fn open(
        &self,
        path: &[String],
        options: Open,
        can_create: bool,
    ) -> Outcome<(Option<File>, bool)> {
        if options.truncate && !options.write {
            return Err(errno::NOTCAPABLE.into());
        }
        if path.is_empty() {
            return open_directory(options);
        }
        let (dir, name) = self.parent(path)?;
        let creating = match entry(&dir, name) {
            Ok(_) if options.create && options.exclusive => return Err(errno::EXIST.into()),
            Ok(item) if item.directory => return open_directory(options),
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
        let access = match (options.read, options.write) {
            (true, true) => OFlags::RDWR,
            (false, true) => OFlags::WRONLY,
            #[cfg(any(target_os = "linux", target_os = "android"))]
            (false, false) if !creating => OFlags::PATH,
            _ => OFlags::RDONLY,
        };
        let mut flags =
            access | OFlags::CLOEXEC | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::NOCTTY;
        if creating {
            flags |= OFlags::CREATE | OFlags::EXCL;
        }
        // Never use O_TRUNC. Recheck the opened inode before changing its bytes.
        let fd = fs::openat(dir, name, flags, Mode::from_raw_mode(0o666))?;
        if info(fs::fstat(&fd)?)?.directory {
            return Err(errno::ISDIR.into());
        }
        if options.truncate && !creating {
            fs::ftruncate(&fd, 0)?;
        }
        Ok((Some(File::from(fd)), creating))
    }

    pub fn mkdir(&self, path: &[String]) -> Outcome<()> {
        if path.is_empty() {
            return Err(errno::EXIST.into());
        }
        let (dir, name) = self.parent(path)?;
        Ok(fs::mkdirat(dir, name, Mode::from_raw_mode(0o777))?)
    }

    pub fn remove(&self, path: &[String], directory: bool) -> Outcome<()> {
        let (dir, name) = self.parent(path)?;
        entry(&dir, name)?;
        let flags = if directory {
            AtFlags::REMOVEDIR
        } else {
            AtFlags::empty()
        };
        Ok(fs::unlinkat(dir, name, flags)?)
    }

    pub fn rename(&self, from: &[String], to: &[String]) -> Outcome<()> {
        let (src, old) = self.parent(from)?;
        let (dst, new) = self.parent(to)?;
        entry(&src, old)?;
        match entry(&dst, new) {
            Ok(_) | Err(Fail::Errno(errno::NOENT)) => {}
            Err(e) => return Err(e),
        }
        Ok(fs::renameat(src, old, dst, new)?)
    }
}

fn open_directory(options: Open) -> Outcome<(Option<File>, bool)> {
    if options.create && options.exclusive {
        return Err(errno::EXIST.into());
    }
    if options.truncate {
        return Err(errno::ISDIR.into());
    }
    Ok((None, false))
}
