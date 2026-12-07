//! A file system over a UnixFS tree, loaded block by block from the host as it is used.
//!
//! Everything a module can observe is decided by the tree and what the module did:
//! inode numbers are given in the order nodes are first seen, every timestamp is zero,
//! and directory entries are listed in name order, as they are stored.
//! There are no symbolic or hard links.

use crate::channel::Channel;
use crate::dag::{self, Cid, Link};
use anyhow::Result;
use std::cell::RefCell;
use std::collections::{BTreeMap, HashSet};
use std::rc::Rc;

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

fn host(error: anyhow::Error) -> Fail {
    Fail::Host(error)
}

pub type Shared<T> = Rc<RefCell<T>>;

#[derive(Clone)]
pub enum Node {
    File(Shared<File>),
    Directory(Shared<Directory>),
}

pub struct File {
    pub ino: u64,
    pub content: Content,
}

impl File {
    pub fn content_len(&self) -> u64 {
        match &self.content {
            Content::Stored { size, .. } => *size,
            Content::Loaded(bytes) => bytes.len() as u64,
        }
    }
}

pub enum Content {
    Stored { cid: Cid, size: u64 },
    Loaded(Vec<u8>),
}

pub struct Directory {
    pub ino: u64,
    pub entries: Entries,
}

pub enum Entries {
    Stored { cid: Cid, size: u64 },
    Loaded(BTreeMap<String, Node>),
}

pub struct Stat {
    pub ino: u64,
    pub directory: bool,
    pub size: u64,
}

pub struct FileSystem {
    pub root: Shared<Directory>,
    channel: Channel,
    next_ino: u64,
    /// Blocks read from the host, the host has them already.
    known: HashSet<Cid>,
    /// Bytes files may still grow by, so a module cannot exhaust the host's memory.
    pub write_allowance: u64,
}

impl Node {
    pub fn stat(&self) -> Stat {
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

impl FileSystem {
    pub fn new(channel: Channel, root: Cid, write_allowance: u64) -> Self {
        let root = Rc::new(RefCell::new(Directory {
            ino: 1,
            entries: Entries::Stored { cid: root, size: 0 },
        }));
        FileSystem {
            root,
            channel,
            next_ino: 2,
            known: HashSet::new(),
            write_allowance,
        }
    }

    pub fn channel(&mut self) -> &mut Channel {
        &mut self.channel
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
    pub fn entries(&mut self, directory: &Shared<Directory>) -> Outcome<Vec<(String, Node)>> {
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
        self.entries(directory)
    }

    fn loaded<'a>(
        &mut self,
        directory: &'a Shared<Directory>,
    ) -> Outcome<std::cell::RefMut<'a, BTreeMap<String, Node>>> {
        self.entries(directory)?;
        Ok(std::cell::RefMut::map(
            directory.borrow_mut(),
            |d| match &mut d.entries {
                Entries::Loaded(entries) => entries,
                Entries::Stored { .. } => unreachable!("entries were loaded"),
            },
        ))
    }

    /// The contents of a file, loading them if needed.
    pub fn contents<'a>(
        &mut self,
        file: &'a Shared<File>,
    ) -> Outcome<std::cell::RefMut<'a, Vec<u8>>> {
        let stored = match &file.borrow().content {
            Content::Loaded(_) => None,
            Content::Stored { cid, .. } => Some(cid.clone()),
        };
        if let Some(cid) = stored {
            let block = self.fetch(&cid)?;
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

    /// Account for a file growing to `size`.
    pub fn grow(&mut self, from: usize, to: usize) -> Outcome<()> {
        let growth = to.saturating_sub(from) as u64;
        if growth > self.write_allowance {
            return Err(errno::NOSPC.into());
        }
        self.write_allowance -= growth;
        Ok(())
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
                name => parts.push(name.to_string()),
            }
        }
        Ok(parts)
    }

    pub fn lookup(&mut self, path: &[String]) -> Outcome<Node> {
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
    pub fn parent(&mut self, path: &[String]) -> Outcome<(Shared<Directory>, String)> {
        let Some((name, parent)) = path.split_last() else {
            return Err(errno::BUSY.into());
        };
        match self.lookup(parent)? {
            Node::Directory(directory) => Ok((directory, name.clone())),
            Node::File(_) => Err(errno::NOTDIR.into()),
        }
    }

    pub fn child(&mut self, directory: &Shared<Directory>, name: &str) -> Outcome<Option<Node>> {
        Ok(self.loaded(directory)?.get(name).cloned())
    }

    pub fn insert(
        &mut self,
        directory: &Shared<Directory>,
        name: String,
        node: Node,
    ) -> Outcome<()> {
        self.loaded(directory)?.insert(name, node);
        Ok(())
    }

    pub fn remove(&mut self, directory: &Shared<Directory>, name: &str) -> Outcome<Option<Node>> {
        Ok(self.loaded(directory)?.remove(name))
    }

    pub fn new_file(&mut self) -> Shared<File> {
        Rc::new(RefCell::new(File {
            ino: self.ino(),
            content: Content::Loaded(Vec::new()),
        }))
    }

    pub fn new_directory(&mut self) -> Shared<Directory> {
        Rc::new(RefCell::new(Directory {
            ino: self.ino(),
            entries: Entries::Loaded(BTreeMap::new()),
        }))
    }

    /// Store everything that changed, sending new blocks to the host, and return the CID of the root.
    pub fn store(&mut self) -> Result<Cid> {
        let root = self.root.clone();
        let (cid, _) = self.store_directory(&root)?;
        Ok(cid)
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
}

/// The entries a module sees when it reads a directory: `.`, `..`, then each entry in name order.
pub fn listing(ino: u64, entries: &[(String, Node)]) -> Vec<(String, u64, bool)> {
    let mut listing = vec![(".".to_string(), ino, true), ("..".to_string(), ino, true)];
    for (name, node) in entries {
        let stat = node.stat();
        listing.push((name.clone(), stat.ino, stat.directory));
    }
    listing
}
