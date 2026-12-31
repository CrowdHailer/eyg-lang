//! A file system over a UnixFS tree, loaded block by block from the host as it is used.
//!
//! Inode numbers are given in the order nodes are first seen, every timestamp is zero,
//! and directory entries are listed in name order, as they are stored.
//! There are no symbolic or hard links.

use crate::channel::{Channel, MAX_FRAME};
use crate::dag::{self, Cid, Link};
use crate::fs::{Fail, Listing, Open, Outcome, Stat, Volume, errno};
use anyhow::Result;
use std::cell::RefCell;
use std::collections::{BTreeMap, HashSet};
use std::rc::Rc;

fn host(error: anyhow::Error) -> Fail {
    Fail::Host(error)
}

type Shared<T> = Rc<RefCell<T>>;

#[derive(Clone)]
enum Node {
    File(Shared<File>),
    Directory(Shared<Directory>),
}

pub struct File {
    ino: u64,
    content: Content,
    /// A partial edit may retain bytes from the original mount even after the file is loaded.
    original: bool,
}

impl File {
    fn content_len(&self) -> u64 {
        match &self.content {
            Content::Stored { size, .. } => *size,
            Content::Loaded(bytes) => bytes.len() as u64,
        }
    }
}

enum Content {
    Stored { cid: Cid, size: u64 },
    Loaded(Vec<u8>),
}

struct Directory {
    ino: u64,
    entries: Entries,
}

enum Entries {
    Stored { cid: Cid, size: u64 },
    Loaded(BTreeMap<String, Node>),
}

enum Operation<'a> {
    Read(u64),
    List,
    Write(&'a [u8]),
    Mkdir,
    Delete,
}

pub struct Tree {
    root: Shared<Directory>,
    channel: Channel,
    next_ino: u64,
    /// Blocks read from the host, the host has them already.
    known: HashSet<Cid>,
    /// Bytes files may still grow by, so a module cannot exhaust the host's memory.
    write_allowance: u64,
    interactive: bool,
}

impl Node {
    fn stat(&self) -> Stat {
        match self {
            Node::File(file) => {
                let file = file.borrow();
                Stat {
                    ino: file.ino,
                    directory: false,
                    size: file.content_len(),
                }
            }
            Node::Directory(directory) => Stat {
                ino: directory.borrow().ino,
                directory: true,
                size: 0,
            },
        }
    }
}

impl Tree {
    pub fn new(channel: Channel, root: Cid, write_allowance: u64, interactive: bool) -> Self {
        let root = Rc::new(RefCell::new(Directory {
            ino: 1,
            entries: Entries::Stored { cid: root, size: 0 },
        }));
        Tree {
            root,
            channel,
            next_ino: 2,
            known: HashSet::new(),
            write_allowance,
            interactive,
        }
    }

    fn ino(&mut self) -> u64 {
        let ino = self.next_ino;
        self.next_ino += 1;
        ino
    }

    fn fetch(&mut self, cid: &[u8]) -> Outcome<Vec<u8>> {
        let block = self.channel.get(cid).map_err(host)?;
        // The host is trusted to send the block, the hash is checked anyway.
        if dag::cid(dag::codec(cid).map_err(host)?, &block) != cid {
            return Err(host(anyhow::anyhow!(
                "block {} does not match its hash",
                dag::hex(cid)
            )));
        }
        self.known.insert(cid.to_vec());
        Ok(block)
    }

    /// The entries of a directory, loading them if needed.
    fn children(&mut self, directory: &Shared<Directory>) -> Outcome<Vec<(String, Node)>> {
        let stored = match &directory.borrow().entries {
            Entries::Loaded(entries) => {
                return Ok(entries
                    .iter()
                    .map(|(n, e)| (n.clone(), e.clone()))
                    .collect());
            }
            Entries::Stored { cid, .. } => cid.clone(),
        };
        let block = self.fetch(&stored)?;
        let links = dag::decode_directory(&block).map_err(host)?;
        let mut entries = BTreeMap::new();
        for Link { name, cid, size } in links {
            let node = match dag::codec(&cid).map_err(host)? {
                dag::RAW => Node::File(Rc::new(RefCell::new(File {
                    ino: self.ino(),
                    original: true,
                    content: Content::Stored { cid, size },
                }))),
                _ => Node::Directory(Rc::new(RefCell::new(Directory {
                    ino: self.ino(),
                    entries: Entries::Stored { cid, size },
                }))),
            };
            entries.insert(name, node);
        }
        directory.borrow_mut().entries = Entries::Loaded(entries);
        self.children(directory)
    }

    fn loaded<'a>(
        &mut self,
        directory: &'a Shared<Directory>,
    ) -> Outcome<std::cell::RefMut<'a, BTreeMap<String, Node>>> {
        if matches!(directory.borrow().entries, Entries::Stored { .. }) {
            self.children(directory)?;
        }
        Ok(std::cell::RefMut::map(
            directory.borrow_mut(),
            |d| match &mut d.entries {
                Entries::Loaded(entries) => entries,
                Entries::Stored { .. } => unreachable!("entries were loaded"),
            },
        ))
    }

    /// The contents of a file, loading them if needed.
    fn contents<'a>(&mut self, file: &'a Shared<File>) -> Outcome<std::cell::RefMut<'a, Vec<u8>>> {
        let stored = match &file.borrow().content {
            Content::Loaded(_) => None,
            Content::Stored { cid, .. } => Some(cid.clone()),
        };
        if let Some(cid) = stored {
            let block = self.fetch(&cid)?;
            if block.len() as u64 != file.borrow().content_len() {
                return Err(host(anyhow::anyhow!("incorrect file size in directory")));
            }
            file.borrow_mut().content = Content::Loaded(block);
        }
        Ok(std::cell::RefMut::map(
            file.borrow_mut(),
            |f| match &mut f.content {
                Content::Loaded(bytes) => bytes,
                Content::Stored { .. } => unreachable!("contents were loaded"),
            },
        ))
    }

    fn lookup(&mut self, path: &[String]) -> Outcome<Node> {
        let mut node = Node::Directory(self.root.clone());
        for name in path {
            let Node::Directory(directory) = &node else {
                return Err(errno::NOTDIR.into());
            };
            let next = self.loaded(directory)?.get(name).cloned();
            node = next.ok_or(Fail::Errno(errno::NOENT))?;
        }
        Ok(node)
    }

    /// The directory containing a path and the last name in it.
    fn parent(&mut self, path: &[String]) -> Outcome<(Shared<Directory>, String)> {
        let Some((name, parent)) = path.split_last() else {
            return Err(errno::BUSY.into());
        };
        match self.lookup(parent)? {
            Node::Directory(directory) => Ok((directory, name.clone())),
            Node::File(_) => Err(errno::NOTDIR.into()),
        }
    }

    fn child(&mut self, directory: &Shared<Directory>, name: &str) -> Outcome<Option<Node>> {
        Ok(self.loaded(directory)?.get(name).cloned())
    }

    fn put(&mut self, codec: u8, block: &[u8]) -> Result<Cid> {
        let cid = dag::cid(codec, block);
        if self.known.insert(cid.clone()) {
            let mut body = vec![codec];
            body.extend_from_slice(block);
            self.channel.send(b'P', &body)?;
        }
        Ok(cid)
    }

    fn store_directory(&mut self, directory: &Shared<Directory>) -> Result<(Cid, u64)> {
        let entries = match &directory.borrow().entries {
            Entries::Stored { cid, size } => return Ok((cid.clone(), *size)),
            Entries::Loaded(entries) => entries.clone(),
        };
        let mut links = Vec::new();
        let mut size = 0;
        // BTreeMap order is byte order of the names, the order UnixFS links are stored in.
        for (name, node) in entries {
            let (cid, child_size) = match node {
                Node::Directory(directory) => self.store_directory(&directory)?,
                Node::File(file) => match &file.borrow().content {
                    Content::Stored { cid, size } => (cid.clone(), *size),
                    Content::Loaded(bytes) => (self.put(dag::RAW, bytes)?, bytes.len() as u64),
                },
            };
            size += child_size;
            links.push(Link {
                name,
                cid,
                size: child_size,
            });
        }
        let block = dag::encode_directory(&links);
        let size = size + block.len() as u64;
        Ok((self.put(dag::DAG_PB, &block)?, size))
    }

    /// The host sees the same complete file contents as an EYG WriteFile.
    /// An interactive guest only mutates its own disposable copy.
    fn check(&mut self, path: &[String], operation: Operation<'_>) -> Outcome<()> {
        let mut request = match operation {
            Operation::Read(size) => {
                let mut bytes = vec![b'r'];
                bytes.extend_from_slice(&size.to_be_bytes());
                bytes
            }
            Operation::List => vec![b'd'],
            _ if self.interactive => return Ok(()),
            Operation::Write(_) => vec![b'w'],
            Operation::Mkdir => vec![b'm'],
            Operation::Delete => vec![b'x'],
        };
        let path = path.join("/");
        if let Operation::Write(_) = operation {
            let len = u16::try_from(path.len()).map_err(|_| errno::INVAL)?;
            request.extend_from_slice(&len.to_be_bytes());
        }
        request.extend_from_slice(path.as_bytes());
        if let Operation::Write(data) = operation {
            request.extend_from_slice(data);
        }
        if self.channel.check(&request).map_err(host)? {
            Ok(())
        } else {
            Err(errno::ACCES.into())
        }
    }

    /// Empty files and directories also consume the guest write budget.
    fn insert(&mut self, parent: &Shared<Directory>, name: String, node: Node) -> Outcome<()> {
        let left = self
            .write_allowance
            .checked_sub(64 + name.len() as u64)
            .ok_or(errno::NOSPC)?;
        self.loaded(parent)?.insert(name, node);
        self.write_allowance = left;
        Ok(())
    }

    // A write check carries "Cw", a two-byte name length, the path and
    // the whole proposed file. Reject oversized edits before allocating.
    fn check_size(&self, path: &[String], size: u64) -> Outcome<()> {
        let path_len = path.iter().map(String::len).sum::<usize>() + path.len().saturating_sub(1);
        if !self.interactive && size > MAX_FRAME.saturating_sub(4 + path_len) as u64 {
            return Err(errno::NOSPC.into());
        }
        Ok(())
    }

    /// Check the proposed result without modifying the live file. A rejected
    /// write must leave other descriptors and the growth budget unchanged.
    fn edit(
        &mut self,
        path: &[String],
        file: &Shared<File>,
        size: u64,
        at: u64,
        data: &[u8],
    ) -> Outcome<()> {
        self.check_size(path, size)?;
        let old = file.borrow().content_len();
        let left = self
            .write_allowance
            .checked_sub(size.saturating_sub(old))
            .ok_or(errno::NOSPC)?;
        let retained = old.min(size);
        let partial = retained > 0 && (at > 0 || (data.len() as u64) < retained);
        let original = partial && file.borrow().original;
        // Authorize the original size before retaining any bytes, including
        // when a descriptor truncates a large file below a policy limit.
        if original {
            self.check(path, Operation::Read(old))?;
        }
        let size = usize::try_from(size).map_err(|_| errno::NOSPC)?;
        let mut proposed = if partial {
            self.contents(file)?[..retained as usize].to_vec()
        } else {
            Vec::new()
        };
        proposed.resize(size, 0);
        let at = at as usize;
        proposed[at..at + data.len()].copy_from_slice(data);
        self.check(path, Operation::Write(&proposed))?;
        let mut target = file.borrow_mut();
        target.content = Content::Loaded(proposed);
        target.original = original;
        self.write_allowance = left;
        Ok(())
    }

    /// A subtree move must pass the file gates at both paths for every
    /// descendant. No link changes until the entire move has been approved.
    fn check_move(&mut self, from: &[String], to: &[String], node: &Node) -> Outcome<()> {
        if to.len() > 128 {
            return Err(errno::INVAL.into());
        }
        match node {
            Node::File(file) => {
                self.check(from, Operation::Read(file.borrow().content_len()))?;
                if !self.interactive {
                    self.check_size(to, file.borrow().content_len())?;
                    let bytes = self.contents(file)?;
                    self.check(to, Operation::Write(&bytes))?;
                }
            }
            Node::Directory(directory) => {
                self.check(from, Operation::List)?;
                self.check(to, Operation::Mkdir)?;
                let mut src = from.to_vec();
                let mut dst = to.to_vec();
                for (name, child) in self.children(directory)? {
                    src.push(name.clone());
                    dst.push(name);
                    self.check_move(&src, &dst, &child)?;
                    src.pop();
                    dst.pop();
                }
            }
        }
        self.check(from, Operation::Delete)
    }
}

impl Volume for Tree {
    type File = Shared<File>;

    fn channel(&mut self) -> &mut Channel {
        &mut self.channel
    }

    fn finish(&mut self) -> Result<Option<Cid>> {
        let root = self.root.clone();
        let (cid, _) = self.store_directory(&root)?;
        Ok(Some(cid))
    }

    fn stat(&mut self, path: &[String]) -> Outcome<Stat> {
        Ok(self.lookup(path)?.stat())
    }

    fn file_stat(&self, file: &Self::File) -> Outcome<Stat> {
        Ok(Node::File(file.clone()).stat())
    }

    fn open(&mut self, path: &[String], options: Open) -> Outcome<Option<Self::File>> {
        match self.lookup(path) {
            Ok(_) if options.create && options.exclusive => Err(errno::EXIST.into()),
            Ok(Node::Directory(_)) if options.truncate => Err(errno::ISDIR.into()),
            Ok(Node::Directory(_)) => Ok(None),
            Ok(Node::File(_)) if options.directory => Err(errno::NOTDIR.into()),
            Ok(Node::File(file)) => {
                if options.truncate {
                    self.edit(path, &file, 0, 0, &[])?;
                }
                Ok(Some(file))
            }
            Err(Fail::Errno(errno::NOENT)) if options.create => {
                if options.directory {
                    return Err(errno::INVAL.into());
                }
                let (parent, name) = self.parent(path)?;
                self.check(path, Operation::Write(&[]))?;
                let file = Rc::new(RefCell::new(File {
                    ino: self.ino(),
                    original: false,
                    content: Content::Loaded(Vec::new()),
                }));
                self.insert(&parent, name, Node::File(file.clone()))?;
                Ok(Some(file))
            }
            Err(fail) => Err(fail),
        }
    }

    fn entries(&mut self, path: &[String]) -> Outcome<Listing> {
        let Node::Directory(directory) = self.lookup(path)? else {
            return Err(errno::NOTDIR.into());
        };
        self.check(path, Operation::List)?;
        let mut entries = Vec::new();
        for (name, node) in self.children(&directory)? {
            let stat = node.stat();
            entries.push((name, stat.ino, stat.directory));
        }
        Ok(entries)
    }

    fn mkdir(&mut self, path: &[String]) -> Outcome<()> {
        if path.is_empty() {
            return Err(errno::EXIST.into());
        }
        let (parent, name) = self.parent(path)?;
        if self.child(&parent, &name)?.is_some() {
            return Err(errno::EXIST.into());
        }
        self.check(path, Operation::Mkdir)?;
        let directory = Rc::new(RefCell::new(Directory {
            ino: self.ino(),
            entries: Entries::Loaded(BTreeMap::new()),
        }));
        self.insert(&parent, name, Node::Directory(directory))
    }

    fn remove(&mut self, path: &[String], directory: bool) -> Outcome<()> {
        let (parent, name) = self.parent(path)?;
        match self.child(&parent, &name)? {
            None => return Err(errno::NOENT.into()),
            Some(Node::File(_)) if directory => return Err(errno::NOTDIR.into()),
            Some(Node::Directory(_)) if !directory => return Err(errno::ISDIR.into()),
            Some(Node::Directory(node)) if !self.children(&node)?.is_empty() => {
                return Err(errno::NOTEMPTY.into());
            }
            _ => {}
        }
        self.check(path, Operation::Delete)?;
        self.loaded(&parent)?.remove(&name);
        Ok(())
    }

    fn rename(&mut self, from: &[String], to: &[String]) -> Outcome<()> {
        if to.len() > from.len() && to.starts_with(from) {
            return Err(errno::INVAL.into());
        }
        let (from_parent, from_name) = self.parent(from)?;
        let node = self.child(&from_parent, &from_name)?.ok_or(errno::NOENT)?;
        if from == to {
            return Ok(());
        }
        let (to_parent, to_name) = self.parent(to)?;
        if let Some(existing) = self.child(&to_parent, &to_name)? {
            match (&node, &existing) {
                (Node::Directory(_), Node::File(_)) => return Err(errno::NOTDIR.into()),
                (Node::File(_), Node::Directory(_)) => return Err(errno::ISDIR.into()),
                (Node::Directory(_), Node::Directory(existing)) => {
                    if !self.children(existing)?.is_empty() {
                        return Err(errno::NOTEMPTY.into());
                    }
                }
                (Node::File(_), Node::File(_)) => {}
            }
            self.check(to, Operation::Delete)?;
        }
        self.check_move(from, to, &node)?;
        // Both parents are loaded. Only unlink after insertion succeeds.
        self.insert(&to_parent, to_name, node)?;
        self.loaded(&from_parent)?.remove(&from_name);
        Ok(())
    }

    fn read(
        &mut self,
        path: Option<&[String]>,
        file: &Self::File,
        offset: u64,
        len: usize,
    ) -> Outcome<Vec<u8>> {
        let path = path.ok_or(errno::ACCES)?;
        self.check(path, Operation::Read(file.borrow().content_len()))?;
        let contents = self.contents(file)?;
        let start = offset.min(contents.len() as u64) as usize;
        let end = start.saturating_add(len).min(contents.len());
        Ok(contents[start..end].to_vec())
    }

    fn write(
        &mut self,
        path: Option<&[String]>,
        file: &Self::File,
        offset: Option<u64>,
        data: &[u8],
    ) -> Outcome<(usize, u64)> {
        let path = path.ok_or(errno::ACCES)?;
        let len = file.borrow().content_len();
        let at = offset.unwrap_or(len);
        if data.is_empty() {
            return Ok((0, at));
        }
        let end = at.checked_add(data.len() as u64).ok_or(errno::INVAL)?;
        self.edit(path, file, len.max(end), at, data)?;
        Ok((data.len(), end))
    }

    fn resize(&mut self, path: Option<&[String]>, file: &Self::File, size: u64) -> Outcome<()> {
        self.edit(path.ok_or(errno::ACCES)?, file, size, 0, &[])
    }
}
