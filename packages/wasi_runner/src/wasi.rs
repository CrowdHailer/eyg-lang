//! The `wasi_snapshot_preview1` imports, implemented over the content addressed file system.
//!
//! Nothing here reads the host: there is no host file system, clock, randomness, environment or network.
//! Clocks read zero, time never passes, random bytes come from a fixed seed,
//! and sockets, links and signals are not supported.

use crate::fs::{self, Directory, Fail, File, FileSystem, Node, Outcome, Shared, errno};
use anyhow::anyhow;
use std::collections::{BTreeMap, HashMap};
use wasmtime::{Caller, Linker, StoreLimits};

const MODULE: &str = "wasi_snapshot_preview1";

/// The module called `proc_exit`.
#[derive(Debug)]
pub struct Exit(pub i32);

impl std::fmt::Display for Exit {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "exit {}", self.0)
    }
}

impl std::error::Error for Exit {}

/// The host failed, the run has no answer.
#[derive(Debug)]
pub struct HostFailure(pub String);

impl std::fmt::Display for HostFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.0)
    }
}

impl std::error::Error for HostFailure {}

pub enum Fd {
    Stdin,
    Stdout,
    Stderr,
    Directory {
        path: Vec<String>,
        node: Shared<Directory>,
        preopen: bool,
    },
    File {
        path: Vec<String>,
        node: Shared<File>,
        at: u64,
        append: bool,
    },
}

pub struct State {
    pub fs: FileSystem,
    pub fds: BTreeMap<u32, Fd>,
    pub args: Vec<String>,
    pub stdin: Vec<u8>,
    pub stdin_at: usize,
    pub stdout: Vec<u8>,
    pub stderr: Vec<u8>,
    pub max_output: usize,
    pub random: u64,
    pub limits: StoreLimits,
    /// Answers from the host's policy, it is pure so each read is checked once.
    decisions: HashMap<Vec<u8>, bool>,
}

impl State {
    pub fn new(
        fs: FileSystem,
        args: Vec<String>,
        stdin: Vec<u8>,
        max_output: usize,
        limits: StoreLimits,
    ) -> Self {
        let root = fs.root.clone();
        let mut fds = BTreeMap::new();
        fds.insert(0, Fd::Stdin);
        fds.insert(1, Fd::Stdout);
        fds.insert(2, Fd::Stderr);
        fds.insert(
            3,
            Fd::Directory {
                path: vec![],
                node: root,
                preopen: true,
            },
        );
        State {
            fs,
            fds,
            args,
            stdin,
            stdin_at: 0,
            stdout: Vec::new(),
            stderr: Vec::new(),
            max_output,
            random: RANDOM_SEED,
            limits,
            decisions: HashMap::new(),
        }
    }

    fn insert_fd(&mut self, fd: Fd) -> u32 {
        // The lowest free number, as POSIX does.
        let number = (0..).find(|n| !self.fds.contains_key(n)).unwrap();
        self.fds.insert(number, fd);
        number
    }

    fn fd(&mut self, fd: i32) -> Outcome<&mut Fd> {
        self.fds
            .get_mut(&(fd as u32))
            .ok_or(Fail::Errno(errno::BADF))
    }

    /// The path of a directory descriptor, that paths in calls are relative to.
    fn base(&mut self, fd: i32) -> Outcome<Vec<String>> {
        match self.fd(fd)? {
            Fd::Directory { path, .. } => Ok(path.clone()),
            Fd::File { .. } => Err(errno::NOTDIR.into()),
            _ => Err(errno::BADF.into()),
        }
    }

    fn path(&mut self, mem: &[u8], fd: i32, ptr: i32, len: i32) -> Outcome<Vec<String>> {
        let base = self.base(fd)?;
        FileSystem::resolve(&base, bytes(mem, ptr, len)?)
    }

    /// Check a read with the host's policy, as if EYG code had read the file or directory.
    /// A file is checked as a read of its whole contents, `r` then its size, a directory is `d`.
    fn check(&mut self, kind: u8, path: &[String], size: Option<u64>) -> Outcome<()> {
        let mut request = vec![kind];
        if let Some(size) = size {
            request.extend_from_slice(&size.to_be_bytes());
        }
        request.extend_from_slice(path.join("/").as_bytes());
        let allowed = match self.decisions.get(&request) {
            Some(allowed) => *allowed,
            None => {
                let allowed = self.fs.channel().check(&request).map_err(Fail::Host)?;
                self.decisions.insert(request, allowed);
                allowed
            }
        };
        if allowed {
            Ok(())
        } else {
            Err(errno::ACCES.into())
        }
    }

    fn next_random(&mut self) -> u64 {
        splitmix64(&mut self.random)
    }
}

/// The seed of the random bytes a module reads, the CLI's runner uses the same sequence.
pub const RANDOM_SEED: u64 = 0x4559_4721;

// splitmix64, any fixed sequence will do.
fn splitmix64(state: &mut u64) -> u64 {
    *state = state.wrapping_add(0x9e37_79b9_7f4a_7c15);
    let mut z = *state;
    z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    z ^ (z >> 31)
}

// --- Guest memory ---

fn range(mem: &[u8], ptr: i32, len: usize) -> Outcome<std::ops::Range<usize>> {
    let start = ptr as u32 as usize;
    let end = start.checked_add(len).ok_or(Fail::Errno(errno::FAULT))?;
    if end > mem.len() {
        return Err(errno::FAULT.into());
    }
    Ok(start..end)
}

fn bytes(mem: &[u8], ptr: i32, len: i32) -> Outcome<&[u8]> {
    Ok(&mem[range(mem, ptr, len as u32 as usize)?])
}

fn write(mem: &mut [u8], ptr: i32, value: &[u8]) -> Outcome<()> {
    let range = range(mem, ptr, value.len())?;
    mem[range].copy_from_slice(value);
    Ok(())
}

fn read_u32(mem: &[u8], ptr: i32) -> Outcome<u32> {
    Ok(u32::from_le_bytes(
        mem[range(mem, ptr, 4)?].try_into().unwrap(),
    ))
}

fn write_u32(mem: &mut [u8], ptr: i32, value: u32) -> Outcome<()> {
    write(mem, ptr, &value.to_le_bytes())
}

fn write_u64(mem: &mut [u8], ptr: i32, value: u64) -> Outcome<()> {
    write(mem, ptr, &value.to_le_bytes())
}

/// The (pointer, length) pairs of an iovec array.
fn iovecs(mem: &[u8], ptr: i32, count: i32) -> Outcome<Vec<(i32, usize)>> {
    (0..count)
        .map(|i| {
            let at = ptr.wrapping_add(i * 8);
            Ok((read_u32(mem, at)? as i32, read_u32(mem, at + 4)? as usize))
        })
        .collect()
}

fn gather(mem: &[u8], ptr: i32, count: i32) -> Outcome<Vec<u8>> {
    let mut data = Vec::new();
    for (buf, len) in iovecs(mem, ptr, count)? {
        data.extend_from_slice(&mem[range(mem, buf, len)?]);
    }
    Ok(data)
}

fn scatter(mem: &mut [u8], ptr: i32, count: i32, mut data: &[u8]) -> Outcome<usize> {
    let mut total = 0;
    for (buf, len) in iovecs(mem, ptr, count)? {
        let n = len.min(data.len());
        write(mem, buf, &data[..n])?;
        data = &data[n..];
        total += n;
    }
    Ok(total)
}

const FILETYPE_CHARACTER_DEVICE: u8 = 2;
const FILETYPE_DIRECTORY: u8 = 3;
const FILETYPE_REGULAR_FILE: u8 = 4;

fn write_filestat(mem: &mut [u8], ptr: i32, ino: u64, filetype: u8, size: u64) -> Outcome<()> {
    // dev, ino, filetype, nlink, size and three timestamps, which are always zero.
    let mut stat = [0u8; 64];
    stat[8..16].copy_from_slice(&ino.to_le_bytes());
    stat[16] = filetype;
    stat[24..32].copy_from_slice(&1u64.to_le_bytes());
    stat[32..40].copy_from_slice(&size.to_le_bytes());
    write(mem, ptr, &stat)
}

fn node_filestat(mem: &mut [u8], ptr: i32, node: &Node) -> Outcome<()> {
    let stat = node.stat();
    let filetype = if stat.directory {
        FILETYPE_DIRECTORY
    } else {
        FILETYPE_REGULAR_FILE
    };
    write_filestat(mem, ptr, stat.ino, filetype, stat.size)
}

// --- Files ---

fn read_file(state: &mut State, file: &Shared<File>, at: u64, len: usize) -> Outcome<Vec<u8>> {
    let contents = state.fs.contents(file)?;
    let start = (at as usize).min(contents.len());
    let end = start.saturating_add(len).min(contents.len());
    Ok(contents[start..end].to_vec())
}

fn write_file(
    state: &mut State,
    file: &Shared<File>,
    at: Option<u64>,
    data: &[u8],
) -> Outcome<u64> {
    let len = state.fs.contents(file)?.len();
    let at = at.map(|at| at as usize).unwrap_or(len);
    let end = at
        .checked_add(data.len())
        .ok_or(Fail::Errno(errno::INVAL))?;
    state.fs.grow(len, end)?;
    let mut contents = state.fs.contents(file)?;
    if contents.len() < end {
        contents.resize(end, 0);
    }
    contents[at..end].copy_from_slice(data);
    Ok(end as u64)
}

fn output(buffer: &mut Vec<u8>, max: usize, data: &[u8]) {
    // Output past the limit is dropped, the module is told it was written either way.
    let room = max.saturating_sub(buffer.len());
    buffer.extend_from_slice(&data[..data.len().min(room)]);
}

fn read(
    mem: &mut [u8],
    state: &mut State,
    fd: i32,
    iovs: i32,
    count: i32,
    offset: Option<u64>,
) -> Outcome<usize> {
    let wanted: usize = iovecs(mem, iovs, count)?.iter().map(|(_, len)| len).sum();
    let data = match (state.fd(fd)?, offset) {
        (Fd::Stdin, None) => {
            let start = state.stdin_at.min(state.stdin.len());
            let end = start.saturating_add(wanted).min(state.stdin.len());
            state.stdin_at = end;
            state.stdin[start..end].to_vec()
        }
        (Fd::File { path, node, at, .. }, offset) => {
            let (path, node, from) = (path.clone(), node.clone(), offset.unwrap_or(*at));
            let size = node.borrow().content_len();
            state.check(b'r', &path, Some(size))?;
            let data = read_file(state, &node, from, wanted)?;
            if offset.is_none()
                && let Fd::File { at, .. } = state.fd(fd)?
            {
                *at = from + data.len() as u64;
            }
            data
        }
        (Fd::Directory { .. }, _) => return Err(errno::ISDIR.into()),
        (Fd::Stdin, Some(_)) => return Err(errno::SPIPE.into()),
        _ => return Err(errno::BADF.into()),
    };
    scatter(mem, iovs, count, &data)
}

fn write_fd(
    mem: &[u8],
    state: &mut State,
    fd: i32,
    iovs: i32,
    count: i32,
    offset: Option<u64>,
) -> Outcome<usize> {
    let data = gather(mem, iovs, count)?;
    let max = state.max_output;
    match (state.fd(fd)?, offset) {
        (Fd::Stdout, None) => output(&mut state.stdout, max, &data),
        (Fd::Stderr, None) => output(&mut state.stderr, max, &data),
        (
            Fd::File {
                node, at, append, ..
            },
            offset,
        ) => {
            let node = node.clone();
            let position = match (offset, *append) {
                (Some(offset), _) => Some(offset),
                (None, true) => None,
                (None, false) => Some(*at),
            };
            let end = write_file(state, &node, position, &data)?;
            if offset.is_none()
                && let Fd::File { at, .. } = state.fd(fd)?
            {
                *at = end;
            }
        }
        (Fd::Directory { .. }, _) => return Err(errno::ISDIR.into()),
        (Fd::Stdout | Fd::Stderr, Some(_)) => return Err(errno::SPIPE.into()),
        _ => return Err(errno::BADF.into()),
    }
    Ok(data.len())
}

// --- Paths ---

const O_CREAT: i32 = 1;
const O_DIRECTORY: i32 = 2;
const O_EXCL: i32 = 4;
const O_TRUNC: i32 = 8;
const FD_APPEND: i32 = 1;

fn open(state: &mut State, path: Vec<String>, oflags: i32, fdflags: i32) -> Outcome<u32> {
    let node = match state.fs.lookup(&path) {
        Ok(_) if oflags & O_CREAT != 0 && oflags & O_EXCL != 0 => return Err(errno::EXIST.into()),
        Ok(node) => node,
        Err(Fail::Errno(errno::NOENT)) if oflags & O_CREAT != 0 => {
            if oflags & O_DIRECTORY != 0 {
                return Err(errno::INVAL.into());
            }
            let (parent, name) = state.fs.parent(&path)?;
            let file = state.fs.new_file();
            state.fs.insert(&parent, name, Node::File(file.clone()))?;
            Node::File(file)
        }
        Err(fail) => return Err(fail),
    };
    let fd = match node {
        Node::Directory(node) => {
            if oflags & O_TRUNC != 0 {
                return Err(errno::ISDIR.into());
            }
            Fd::Directory {
                path,
                node,
                preopen: false,
            }
        }
        Node::File(node) => {
            if oflags & O_DIRECTORY != 0 {
                return Err(errno::NOTDIR.into());
            }
            if oflags & O_TRUNC != 0 {
                state.fs.contents(&node)?.clear();
            }
            Fd::File {
                path,
                node,
                at: 0,
                append: fdflags & FD_APPEND != 0,
            }
        }
    };
    Ok(state.insert_fd(fd))
}

fn rename(state: &mut State, from: Vec<String>, to: Vec<String>) -> Outcome<()> {
    if to.len() > from.len() && to.starts_with(&from) {
        return Err(errno::INVAL.into());
    }
    let (from_parent, from_name) = state.fs.parent(&from)?;
    let node = state
        .fs
        .child(&from_parent, &from_name)?
        .ok_or(Fail::Errno(errno::NOENT))?;
    if from == to {
        return Ok(());
    }
    let (to_parent, to_name) = state.fs.parent(&to)?;
    if let Some(existing) = state.fs.child(&to_parent, &to_name)? {
        match (&node, &existing) {
            (Node::Directory(_), Node::File(_)) => return Err(errno::NOTDIR.into()),
            (Node::File(_), Node::Directory(_)) => return Err(errno::ISDIR.into()),
            (Node::Directory(_), Node::Directory(existing)) => {
                if !state.fs.entries(existing)?.is_empty() {
                    return Err(errno::NOTEMPTY.into());
                }
            }
            (Node::File(_), Node::File(_)) => {}
        }
    }
    state.fs.remove(&from_parent, &from_name)?;
    state.fs.insert(&to_parent, to_name, node)
}

fn readdir(
    mem: &mut [u8],
    state: &mut State,
    fd: i32,
    buf: i32,
    len: i32,
    cookie: u64,
) -> Outcome<usize> {
    let (path, directory) = match state.fd(fd)? {
        Fd::Directory { path, node, .. } => (path.clone(), node.clone()),
        _ => return Err(errno::NOTDIR.into()),
    };
    state.check(b'd', &path, None)?;
    let entries = state.fs.entries(&directory)?;
    let ino = directory.borrow().ino;
    let mut out = Vec::new();
    for (index, (name, ino, is_directory)) in fs::listing(ino, &entries)
        .into_iter()
        .enumerate()
        .skip(cookie as usize)
    {
        out.extend_from_slice(&(index as u64 + 1).to_le_bytes());
        out.extend_from_slice(&ino.to_le_bytes());
        out.extend_from_slice(&(name.len() as u32).to_le_bytes());
        out.push(if is_directory {
            FILETYPE_DIRECTORY
        } else {
            FILETYPE_REGULAR_FILE
        });
        out.extend_from_slice(&[0, 0, 0]);
        out.extend_from_slice(name.as_bytes());
        if out.len() >= len as u32 as usize {
            break;
        }
    }
    // A full buffer tells the caller to read again with a larger one.
    out.truncate(len as u32 as usize);
    write(mem, buf, &out)?;
    Ok(out.len())
}

// --- Linking ---

fn call(
    caller: &mut Caller<'_, State>,
    f: impl FnOnce(&mut [u8], &mut State) -> Outcome<()>,
) -> anyhow::Result<i32> {
    let memory = caller
        .get_export("memory")
        .and_then(|export| export.into_memory())
        .ok_or_else(|| anyhow!("module does not export its memory"))?;
    let (mem, state) = memory.data_and_store_mut(caller);
    match f(mem, state) {
        Ok(()) => Ok(0),
        Err(Fail::Errno(errno)) => Ok(errno as i32),
        Err(Fail::Host(error)) => Err(anyhow::Error::new(HostFailure(format!("{error:#}")))),
    }
}

macro_rules! wasi {
    ($linker:expr, $name:literal, |$mem:ident, $state:ident $(, $arg:ident : $ty:ty)*| $body:expr) => {
        $linker.func_wrap(MODULE, $name, |mut caller: Caller<'_, State>, $($arg: $ty),*| -> anyhow::Result<i32> {
            call(&mut caller, |$mem, $state| {
                let _ = (&$mem, &$state);
                $body
            })
        })?;
    };
}

macro_rules! unsupported {
    ($linker:expr, $name:literal, $errno:expr, ($($ty:ty),*)) => {
        $linker.func_wrap(MODULE, $name, |$(_: $ty),*| -> i32 { $errno as i32 })?;
    };
}

pub fn add(linker: &mut Linker<State>) -> anyhow::Result<()> {
    wasi!(
        linker,
        "args_sizes_get",
        |mem, state, count: i32, size: i32| {
            write_u32(mem, count, state.args.len() as u32)?;
            write_u32(
                mem,
                size,
                state.args.iter().map(|a| a.len() as u32 + 1).sum(),
            )
        }
    );
    wasi!(linker, "args_get", |mem, state, argv: i32, buf: i32| {
        let mut at = buf;
        for (i, arg) in state.args.iter().enumerate() {
            write_u32(mem, argv + 4 * i as i32, at as u32)?;
            write(mem, at, arg.as_bytes())?;
            write(mem, at + arg.len() as i32, &[0])?;
            at += arg.len() as i32 + 1;
        }
        Ok(())
    });
    wasi!(
        linker,
        "environ_sizes_get",
        |mem, state, count: i32, size: i32| {
            write_u32(mem, count, 0)?;
            write_u32(mem, size, 0)
        }
    );
    wasi!(
        linker,
        "environ_get",
        |mem, state, _environ: i32, _buf: i32| Ok(())
    );
    wasi!(linker, "clock_res_get", |mem, state, _id: i32, res: i32| {
        write_u64(mem, res, 1)
    });
    wasi!(
        linker,
        "clock_time_get",
        |mem, state, _id: i32, _precision: i64, time: i32| write_u64(mem, time, 0)
    );
    wasi!(linker, "random_get", |mem, state, buf: i32, len: i32| {
        let mut data = Vec::with_capacity(len as u32 as usize + 8);
        while data.len() < len as u32 as usize {
            data.extend_from_slice(&state.next_random().to_le_bytes());
        }
        data.truncate(len as u32 as usize);
        write(mem, buf, &data)
    });
    linker.func_wrap(MODULE, "proc_exit", |code: i32| -> anyhow::Result<()> {
        Err(anyhow::Error::new(Exit(code)))
    })?;
    linker.func_wrap(MODULE, "sched_yield", || -> i32 { 0 })?;
    wasi!(
        linker,
        "poll_oneoff",
        |mem, state, subscriptions: i32, events: i32, count: i32, nevents: i32| {
            // Time never passes, so every clock has expired and every stream is ready.
            if count == 0 {
                return Err(errno::INVAL.into());
            }
            for i in 0..count {
                let subscription = bytes(mem, subscriptions + 48 * i, 48)?.to_vec();
                let mut event = [0u8; 32];
                event[0..8].copy_from_slice(&subscription[0..8]);
                event[10] = subscription[8];
                write(mem, events + 32 * i, &event)?;
            }
            write_u32(mem, nevents, count as u32)
        }
    );

    wasi!(linker, "fd_close", |mem, state, fd: i32| {
        state
            .fds
            .remove(&(fd as u32))
            .map(|_| ())
            .ok_or(Fail::Errno(errno::BADF))
    });
    wasi!(linker, "fd_fdstat_get", |mem, state, fd: i32, ptr: i32| {
        let (filetype, flags) = match state.fd(fd)? {
            Fd::Stdin | Fd::Stdout | Fd::Stderr => (FILETYPE_CHARACTER_DEVICE, 0u16),
            Fd::Directory { .. } => (FILETYPE_DIRECTORY, 0),
            Fd::File { append, .. } => (FILETYPE_REGULAR_FILE, if *append { 1 } else { 0 }),
        };
        let mut stat = [0u8; 24];
        stat[0] = filetype;
        stat[2..4].copy_from_slice(&flags.to_le_bytes());
        stat[8..16].copy_from_slice(&((1u64 << 30) - 1).to_le_bytes());
        stat[16..24].copy_from_slice(&((1u64 << 30) - 1).to_le_bytes());
        write(mem, ptr, &stat)
    });
    wasi!(
        linker,
        "fd_fdstat_set_flags",
        |mem, state, fd: i32, flags: i32| {
            if let Fd::File { append, .. } = state.fd(fd)? {
                *append = flags & FD_APPEND != 0;
            }
            Ok(())
        }
    );
    wasi!(
        linker,
        "fd_fdstat_set_rights",
        |mem, state, fd: i32, _base: i64, _inheriting: i64| state.fd(fd).map(|_| ())
    );
    wasi!(
        linker,
        "fd_filestat_get",
        |mem, state, fd: i32, ptr: i32| {
            let node = match state.fd(fd)? {
                Fd::Directory { node, .. } => Node::Directory(node.clone()),
                Fd::File { node, .. } => Node::File(node.clone()),
                _ => return write_filestat(mem, ptr, 0, FILETYPE_CHARACTER_DEVICE, 0),
            };
            node_filestat(mem, ptr, &node)
        }
    );
    wasi!(
        linker,
        "fd_filestat_set_size",
        |mem, state, fd: i32, size: i64| {
            let Fd::File { node, .. } = state.fd(fd)? else {
                return Err(errno::BADF.into());
            };
            let node = node.clone();
            let len = state.fs.contents(&node)?.len();
            state.fs.grow(len, size as usize)?;
            state.fs.contents(&node)?.resize(size as usize, 0);
            Ok(())
        }
    );
    wasi!(
        linker,
        "fd_filestat_set_times",
        |mem, state, fd: i32, _atim: i64, _mtim: i64, _flags: i32| state.fd(fd).map(|_| ())
    );
    wasi!(
        linker,
        "fd_advise",
        |mem, state, fd: i32, _offset: i64, _len: i64, _advice: i32| state.fd(fd).map(|_| ())
    );
    wasi!(
        linker,
        "fd_allocate",
        |mem, state, fd: i32, _offset: i64, _len: i64| state.fd(fd).map(|_| ())
    );
    wasi!(linker, "fd_datasync", |mem, state, fd: i32| state
        .fd(fd)
        .map(|_| ()));
    wasi!(linker, "fd_sync", |mem, state, fd: i32| state
        .fd(fd)
        .map(|_| ()));
    wasi!(linker, "fd_prestat_get", |mem, state, fd: i32, ptr: i32| {
        match state.fd(fd)? {
            Fd::Directory { preopen: true, .. } => {
                write(mem, ptr, &[0, 0, 0, 0])?;
                write_u32(mem, ptr + 4, 1)
            }
            _ => Err(errno::BADF.into()),
        }
    });
    wasi!(
        linker,
        "fd_prestat_dir_name",
        |mem, state, fd: i32, ptr: i32, len: i32| {
            match state.fd(fd)? {
                Fd::Directory { preopen: true, .. } if len >= 1 => write(mem, ptr, b"/"),
                Fd::Directory { preopen: true, .. } => Err(errno::INVAL.into()),
                _ => Err(errno::BADF.into()),
            }
        }
    );
    wasi!(
        linker,
        "fd_read",
        |mem, state, fd: i32, iovs: i32, count: i32, nread: i32| {
            let n = read(mem, state, fd, iovs, count, None)?;
            write_u32(mem, nread, n as u32)
        }
    );
    wasi!(
        linker,
        "fd_pread",
        |mem, state, fd: i32, iovs: i32, count: i32, offset: i64, nread: i32| {
            let n = read(mem, state, fd, iovs, count, Some(offset as u64))?;
            write_u32(mem, nread, n as u32)
        }
    );
    wasi!(
        linker,
        "fd_write",
        |mem, state, fd: i32, iovs: i32, count: i32, nwritten: i32| {
            let n = write_fd(mem, state, fd, iovs, count, None)?;
            write_u32(mem, nwritten, n as u32)
        }
    );
    wasi!(
        linker,
        "fd_pwrite",
        |mem, state, fd: i32, iovs: i32, count: i32, offset: i64, nwritten: i32| {
            let n = write_fd(mem, state, fd, iovs, count, Some(offset as u64))?;
            write_u32(mem, nwritten, n as u32)
        }
    );
    wasi!(
        linker,
        "fd_seek",
        |mem, state, fd: i32, offset: i64, whence: i32, new_offset: i32| {
            let (node, at) = match state.fd(fd)? {
                Fd::File { node, at, .. } => (node.clone(), *at),
                Fd::Directory { .. } => return Err(errno::BADF.into()),
                _ => return Err(errno::SPIPE.into()),
            };
            let base = match whence {
                0 => 0,
                1 => at as i64,
                2 => node.borrow().content_len() as i64,
                _ => return Err(errno::INVAL.into()),
            };
            let position = base
                .checked_add(offset)
                .filter(|p| *p >= 0)
                .ok_or(Fail::Errno(errno::INVAL))? as u64;
            if let Fd::File { at, .. } = state.fd(fd)? {
                *at = position;
            }
            write_u64(mem, new_offset, position)
        }
    );
    wasi!(linker, "fd_tell", |mem, state, fd: i32, ptr: i32| {
        match state.fd(fd)? {
            Fd::File { at, .. } => {
                let at = *at;
                write_u64(mem, ptr, at)
            }
            Fd::Directory { .. } => Err(errno::BADF.into()),
            _ => Err(errno::SPIPE.into()),
        }
    });
    wasi!(
        linker,
        "fd_readdir",
        |mem, state, fd: i32, buf: i32, len: i32, cookie: i64, used: i32| {
            let n = readdir(mem, state, fd, buf, len, cookie as u64)?;
            write_u32(mem, used, n as u32)
        }
    );
    wasi!(linker, "fd_renumber", |mem, state, from: i32, to: i32| {
        let fd = state
            .fds
            .remove(&(from as u32))
            .ok_or(Fail::Errno(errno::BADF))?;
        state.fds.insert(to as u32, fd);
        Ok(())
    });

    wasi!(
        linker,
        "path_open",
        |mem,
         state,
         fd: i32,
         _dirflags: i32,
         path: i32,
         len: i32,
         oflags: i32,
         _base: i64,
         _inheriting: i64,
         fdflags: i32,
         opened: i32| {
            let path = state.path(mem, fd, path, len)?;
            let number = open(state, path, oflags, fdflags)?;
            write_u32(mem, opened, number)
        }
    );
    wasi!(
        linker,
        "path_create_directory",
        |mem, state, fd: i32, path: i32, len: i32| {
            let path = state.path(mem, fd, path, len)?;
            let (parent, name) = state.fs.parent(&path).map_err(|fail| match fail {
                Fail::Errno(errno::BUSY) => Fail::Errno(errno::EXIST),
                fail => fail,
            })?;
            if state.fs.child(&parent, &name)?.is_some() {
                return Err(errno::EXIST.into());
            }
            let directory = state.fs.new_directory();
            state.fs.insert(&parent, name, Node::Directory(directory))
        }
    );
    wasi!(
        linker,
        "path_filestat_get",
        |mem, state, fd: i32, _flags: i32, path: i32, len: i32, ptr: i32| {
            let path = state.path(mem, fd, path, len)?;
            let node = state.fs.lookup(&path)?;
            node_filestat(mem, ptr, &node)
        }
    );
    wasi!(
        linker,
        "path_filestat_set_times",
        |mem,
         state,
         fd: i32,
         _flags: i32,
         path: i32,
         len: i32,
         _atim: i64,
         _mtim: i64,
         _fst: i32| {
            let path = state.path(mem, fd, path, len)?;
            state.fs.lookup(&path).map(|_| ())
        }
    );
    wasi!(
        linker,
        "path_readlink",
        |mem, state, fd: i32, path: i32, len: i32, _buf: i32, _buf_len: i32, _used: i32| {
            // There are no symbolic links, reading anything else as one is invalid.
            let path = state.path(mem, fd, path, len)?;
            state.fs.lookup(&path)?;
            Err(errno::INVAL.into())
        }
    );
    wasi!(
        linker,
        "path_remove_directory",
        |mem, state, fd: i32, path: i32, len: i32| {
            let path = state.path(mem, fd, path, len)?;
            let (parent, name) = state.fs.parent(&path)?;
            match state.fs.child(&parent, &name)? {
                None => Err(errno::NOENT.into()),
                Some(Node::File(_)) => Err(errno::NOTDIR.into()),
                Some(Node::Directory(directory)) => {
                    if !state.fs.entries(&directory)?.is_empty() {
                        return Err(errno::NOTEMPTY.into());
                    }
                    state.fs.remove(&parent, &name).map(|_| ())
                }
            }
        }
    );
    wasi!(
        linker,
        "path_unlink_file",
        |mem, state, fd: i32, path: i32, len: i32| {
            let path = state.path(mem, fd, path, len)?;
            let (parent, name) = state.fs.parent(&path)?;
            match state.fs.child(&parent, &name)? {
                None => Err(errno::NOENT.into()),
                Some(Node::Directory(_)) => Err(errno::ISDIR.into()),
                Some(Node::File(_)) => state.fs.remove(&parent, &name).map(|_| ()),
            }
        }
    );
    wasi!(
        linker,
        "path_rename",
        |mem, state, fd: i32, old: i32, old_len: i32, new_fd: i32, new: i32, new_len: i32| {
            let from = state.path(mem, fd, old, old_len)?;
            let to = state.path(mem, new_fd, new, new_len)?;
            rename(state, from, to)
        }
    );

    unsupported!(
        linker,
        "path_link",
        errno::NOTSUP,
        (i32, i32, i32, i32, i32, i32, i32)
    );
    unsupported!(
        linker,
        "path_symlink",
        errno::NOTSUP,
        (i32, i32, i32, i32, i32)
    );
    unsupported!(linker, "proc_raise", errno::NOSYS, (i32));
    unsupported!(linker, "sock_accept", errno::NOSYS, (i32, i32, i32));
    unsupported!(
        linker,
        "sock_recv",
        errno::NOSYS,
        (i32, i32, i32, i32, i32, i32)
    );
    unsupported!(linker, "sock_send", errno::NOSYS, (i32, i32, i32, i32, i32));
    unsupported!(linker, "sock_shutdown", errno::NOSYS, (i32, i32));
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    // The same bytes are expected by `packages/loam/test/loam/wasm_test.gleam`.
    #[test]
    fn random_bytes_are_fixed() {
        let mut state = RANDOM_SEED;
        assert_eq!(
            splitmix64(&mut state).to_le_bytes(),
            [73, 86, 90, 98, 58, 142, 124, 218]
        );
    }
}
