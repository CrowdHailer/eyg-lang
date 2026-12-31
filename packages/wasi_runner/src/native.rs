//! Foreground CLI commands work on the mounted directory as each syscall runs.
//! Keep open files by descriptor so rename and unlink preserve their identity.

use crate::channel::Channel;
use crate::fs::{Listing, Open, Outcome, Stat, Volume, errno};
use crate::local::Local;
use std::fs::File;
#[cfg(unix)]
use std::os::unix::fs::{FileExt, MetadataExt};
#[cfg(windows)]
use std::os::windows::fs::FileExt;
use std::rc::Rc;

pub struct Native {
    mount: Local,
    channel: Channel,
    remaining: u64,
}

impl Native {
    pub fn new(channel: Channel, mount: Local, max_write: u64) -> Self {
        Self {
            mount,
            channel,
            remaining: max_write,
        }
    }

    fn check_growth(&self, amount: u64) -> Outcome<()> {
        if amount > self.remaining {
            return Err(errno::NOSPC.into());
        }
        Ok(())
    }
}

// Empty files and directory entries must also spend the write budget.
fn entry_cost(path: &[String]) -> u64 {
    64 + path.last().map_or(0, |s| s.len() as u64)
}

impl Volume for Native {
    type File = Rc<File>;

    fn channel(&mut self) -> &mut Channel {
        &mut self.channel
    }

    fn stat(&mut self, path: &[String]) -> Outcome<Stat> {
        self.mount.stat(path)
    }

    #[cfg(windows)]
    fn file_stat(&self, file: &Self::File) -> Outcome<Stat> {
        crate::local::file_stat(file)
    }

    #[cfg(unix)]
    fn file_stat(&self, file: &Self::File) -> Outcome<Stat> {
        let meta = file.metadata()?;
        // An unlinked open file has no names. Additional links are forbidden.
        if meta.nlink() > 1 {
            return Err(errno::ACCES.into());
        }
        Ok(Stat {
            directory: false,
            size: meta.len(),
            ino: meta.ino(),
        })
    }

    fn open(&mut self, path: &[String], options: Open) -> Outcome<Option<Self::File>> {
        let cost = entry_cost(path);
        let (file, created) = self.mount.open(path, options, cost <= self.remaining)?;
        if created {
            self.remaining -= cost;
        }
        Ok(file.map(Rc::new))
    }

    fn entries(&mut self, path: &[String]) -> Outcome<Listing> {
        self.mount.entries(path)
    }

    fn mkdir(&mut self, path: &[String]) -> Outcome<()> {
        let cost = entry_cost(path);
        self.check_growth(cost)?;
        self.mount.mkdir(path)?;
        self.remaining -= cost;
        Ok(())
    }

    fn remove(&mut self, path: &[String], directory: bool) -> Outcome<()> {
        self.mount.remove(path, directory)
    }

    fn rename(&mut self, from: &[String], to: &[String]) -> Outcome<()> {
        let cost = if from == to { 0 } else { entry_cost(to) };
        self.check_growth(cost)?;
        self.mount.rename(from, to)?;
        self.remaining -= cost;
        Ok(())
    }

    fn read(
        &mut self,
        _: Option<&[String]>,
        file: &Self::File,
        offset: u64,
        len: usize,
    ) -> Outcome<Vec<u8>> {
        let size = self.file_stat(file)?.size;
        let available = size.saturating_sub(offset).min(32 * 1024 * 1024);
        let mut bytes = vec![0; len.min(available as usize)];
        if !bytes.is_empty() {
            #[cfg(windows)]
            let n = file.seek_read(&mut bytes, offset)?;
            #[cfg(unix)]
            let n = file.read_at(&mut bytes, offset)?;
            bytes.truncate(n);
        }
        Ok(bytes)
    }

    fn write(
        &mut self,
        _: Option<&[String]>,
        file: &Self::File,
        offset: Option<u64>,
        data: &[u8],
    ) -> Outcome<(usize, u64)> {
        let before = self.file_stat(file)?.size;
        let start = offset.unwrap_or(before);
        if data.is_empty() {
            return Ok((0, start));
        }
        let end = start.checked_add(data.len() as u64).ok_or(errno::INVAL)?;
        self.check_growth(end.saturating_sub(before))?;
        #[cfg(windows)]
        let written = file.seek_write(data, start)?;
        #[cfg(unix)]
        let written = file.write_at(data, start)?;
        let position = start + written as u64;
        if written != 0 {
            self.remaining -= position.saturating_sub(before);
        }
        Ok((written, position))
    }

    fn resize(&mut self, _: Option<&[String]>, file: &Self::File, size: u64) -> Outcome<()> {
        let growth = size.saturating_sub(self.file_stat(file)?.size);
        self.check_growth(growth)?;
        file.set_len(size)?;
        self.remaining -= growth;
        Ok(())
    }

    fn sync(&mut self, file: &Self::File, data_only: bool) -> Outcome<()> {
        self.file_stat(file)?;
        if data_only {
            file.sync_data()?;
        } else {
            file.sync_all()?;
        }
        Ok(())
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use crate::fs::Fail;
    use std::fs;
    use std::os::unix::fs::symlink;
    use std::path::Path;

    fn mounted(name: &str, test: impl FnOnce(&mut Native, &Path)) {
        let base = std::env::temp_dir()
            .canonicalize()
            .unwrap()
            .join(format!("eyg-native-{}-{name}", std::process::id()));
        let dir = base.join("mount");
        fs::create_dir(&base).unwrap();
        fs::create_dir(&dir).unwrap();
        let mount = Local::new(dir.to_str().unwrap()).unwrap();
        let mut volume = Native::new(Channel::new(), mount, 1024);
        test(&mut volume, &dir);
        fs::remove_dir_all(base).unwrap();
    }

    fn create() -> Open {
        Open {
            read: true,
            write: true,
            create: true,
            exclusive: false,
            truncate: true,
            directory: false,
        }
    }

    #[test]
    fn links_cannot_redirect_writes_or_truncation() {
        mounted("links", |v, dir| {
            let outside = dir.parent().unwrap().join("outside");
            fs::write(&outside, "keep").unwrap();
            symlink(&outside, dir.join("link")).unwrap();
            symlink("..", dir.join("parent")).unwrap();
            fs::hard_link(&outside, dir.join("hard")).unwrap();
            for name in ["link", "hard", "parent/outside", "../outside"] {
                let path: Vec<_> = name.split('/').map(String::from).collect();
                assert!(v.open(&path, create()).is_err());
                assert!(v.remove(&path, false).is_err());
            }
            // Swapping the mount path cannot switch the pinned root.
            fs::rename(dir, dir.with_file_name("old")).unwrap();
            symlink(".", dir).unwrap();
            v.open(&["outside".into()], create()).unwrap();
            assert_eq!(fs::read(outside).unwrap(), b"keep");
        });
    }

    #[test]
    fn open_files_follow_the_inode_and_recheck_link_counts() {
        mounted("handles", |v, dir| {
            let path = ["file".into()];
            let file = v.open(&path, create()).unwrap().unwrap();
            v.write(Some(&path), &file, None, b"old").unwrap();
            fs::hard_link(dir.join("file"), dir.join("alias")).unwrap();
            assert!(matches!(
                v.resize(Some(&path), &file, 0),
                Err(Fail::Errno(errno::ACCES))
            ));
            fs::remove_file(dir.join("alias")).unwrap();
            v.remove(&path, false).unwrap();
            fs::write(dir.join("file"), "new").unwrap();
            v.write(None, &file, None, b"!").unwrap();
            assert_eq!(v.read(None, &file, 0, 4).unwrap(), b"old!");
            assert_eq!(fs::read(dir.join("file")).unwrap(), b"new");
        });
    }

    #[test]
    fn only_successful_growth_spends_the_budget() {
        mounted("limits", |v, dir| {
            v.mkdir(&["d".into()]).unwrap();
            let path = ["d".into(), "file".into()];
            let file = v.open(&path, create()).unwrap().unwrap();
            let left = v.remaining;
            assert!(matches!(
                v.remove(&["d".into()], true),
                Err(Fail::Errno(errno::NOTEMPTY))
            ));
            assert!(matches!(
                v.resize(Some(&path), &file, left + 1),
                Err(Fail::Errno(errno::NOSPC))
            ));
            v.write(Some(&path), &file, Some(left + 1), b"").unwrap();
            assert_eq!(v.remaining, left);
            assert_eq!(fs::metadata(dir.join("d/file")).unwrap().len(), 0);
            v.resize(Some(&path), &file, left).unwrap();
            assert_eq!(v.remaining, 0);
            v.write(Some(&path), &file, Some(0), b"x").unwrap();
            assert!(matches!(
                v.write(Some(&path), &file, None, b"x"),
                Err(Fail::Errno(errno::NOSPC))
            ));
        });
    }
}
