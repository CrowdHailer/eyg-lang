//! WASI Preview 1 imports. Each filesystem operation completes on the
//! selected volume before returning a result or an errno to the guest.
use crate::fs::{self, Fail, Open, Outcome, Stat, Volume, errno};
use std::collections::BTreeMap;
use wasmi::{Caller, Error, Linker, StoreLimits};

const MODULE: &str = "wasi_snapshot_preview1";

/// The host failed, the run has no answer.
#[derive(Debug)]
pub struct HostFailure(pub String);

impl std::fmt::Display for HostFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.0)
    }
}

impl wasmi::errors::HostError for HostFailure {}

enum Fd<T> {
    Stdin,
    Stdout,
    Stderr,
    Directory {
        path: Option<Vec<String>>,
        preopen: bool,
    },
    File {
        path: Option<Vec<String>>,
        node: T,
        at: u64,
        append: bool,
        read: bool,
        write: bool,
    },
}

pub struct State<B: Volume> {
    pub fs: B,
    fds: BTreeMap<u32, Fd<B::File>>,
    pub args: Vec<String>,
    pub stdin: Vec<u8>,
    pub stdin_at: usize,
    pub stdout: Vec<u8>,
    pub stderr: Vec<u8>,
    output_left: [usize; 2],
    interactive: bool,
    /// Start sections run before the host receives a usable process handle.
    pub ready: bool,
    pub window: crate::window::Slot,
    eof: bool,
    pub random: u64,
    pub limits: StoreLimits,
}

impl<B: Volume> State<B> {
    pub fn new(
        fs: B,
        args: Vec<String>,
        stdin: Vec<u8>,
        max_output: usize,
        limits: StoreLimits,
        interactive: bool,
    ) -> Self {
        let mut fds = BTreeMap::new();
        fds.insert(0, Fd::Stdin);
        fds.insert(1, Fd::Stdout);
        fds.insert(2, Fd::Stderr);
        fds.insert(
            3,
            Fd::Directory {
                path: Some(vec![]),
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
            output_left: [max_output; 2],
            interactive,
            ready: !interactive,
            window: crate::window::Slot::Unused,
            eof: !interactive,
            random: RANDOM_SEED,
            limits,
        }
    }

    fn insert_fd(&mut self, fd: Fd<B::File>) -> u32 {
        // The lowest free number, as POSIX does.
        let number = (0..).find(|n| !self.fds.contains_key(n)).unwrap();
        self.fds.insert(number, fd);
        number
    }

    fn fd(&mut self, fd: i32) -> Outcome<&mut Fd<B::File>> {
        self.fds
            .get_mut(&(fd as u32))
            .ok_or(Fail::Errno(errno::BADF))
    }

    /// The path of a directory descriptor, that paths in calls are relative to.
    fn base(&mut self, fd: i32) -> Outcome<Vec<String>> {
        match self.fd(fd)? {
            Fd::Directory { path, .. } => path.clone().ok_or(errno::BADF.into()),
            Fd::File { .. } => Err(errno::NOTDIR.into()),
            _ => Err(errno::BADF.into()),
        }
    }

    fn path(&mut self, mem: &[u8], fd: i32, ptr: i32, len: i32) -> Outcome<Vec<String>> {
        let base = self.base(fd)?;
        fs::resolve(&base, bytes(mem, ptr, len)?)
    }

    // A writable descriptor follows the opened file. Never authorize or
    // write through its old name after a rename, unlink or replacement.
    fn moved(&mut self, from: &[String], to: Option<&[String]>) {
        for fd in self.fds.values_mut() {
            let (Fd::Directory { path, .. } | Fd::File { path, .. }) = fd else {
                continue;
            };
            let Some(current) = path else { continue };
            if let Some(tail) = current.strip_prefix(from) {
                *path = to.map(|base| [base, tail].concat());
            } else if to.is_some_and(|dst| current.starts_with(dst)) {
                *path = None;
            }
        }
    }

    fn remove(&mut self, path: &[String], directory: bool) -> Outcome<()> {
        self.fs.remove(path, directory)?;
        self.moved(path, None);
        Ok(())
    }

    fn sync(&mut self, fd: i32, data_only: bool) -> Outcome<()> {
        match self.fd(fd)? {
            Fd::File { node, .. } => {
                let file = node.clone();
                self.fs.sync(&file, data_only)
            }
            _ => Ok(()),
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

pub(crate) fn range(mem: &[u8], ptr: i32, len: usize) -> Outcome<std::ops::Range<usize>> {
    let start = ptr as u32 as usize;
    let end = start.checked_add(len).ok_or(Fail::Errno(errno::FAULT))?;
    if end > mem.len() {
        return Err(errno::FAULT.into());
    }
    Ok(start..end)
}

pub(crate) fn bytes(mem: &[u8], ptr: i32, len: i32) -> Outcome<&[u8]> {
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
    if !(0..=1024).contains(&count) {
        return Err(errno::INVAL.into());
    }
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
        // Overlapping guest buffers must not multiply the allocation.
        if len > mem.len() - data.len() {
            return Err(errno::INVAL.into());
        }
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

fn node_filestat(mem: &mut [u8], ptr: i32, stat: Stat) -> Outcome<()> {
    let filetype = if stat.directory {
        FILETYPE_DIRECTORY
    } else {
        FILETYPE_REGULAR_FILE
    };
    write_filestat(mem, ptr, stat.ino, filetype, stat.size)
}

// --- Files ---

fn output<B: Volume>(state: &mut State<B>, tag: u8, data: &[u8]) -> Outcome<()> {
    if !state.ready {
        return Err(errno::BUSY.into());
    }
    // Preserve the same output limit across all writes, including live ones.
    let left = &mut state.output_left[usize::from(tag == b'E')];
    let data = &data[..data.len().min(*left)];
    *left -= data.len();
    if !data.is_empty() {
        if state.interactive {
            state.fs.channel().send(tag, data).map_err(Fail::Host)?;
        } else if tag == b'O' {
            state.stdout.extend_from_slice(data);
        } else {
            state.stderr.extend_from_slice(data);
        }
    }
    Ok(())
}

fn read<B: Volume>(
    mem: &mut [u8],
    state: &mut State<B>,
    fd: i32,
    iovs: i32,
    count: i32,
    offset: Option<u64>,
) -> Outcome<usize> {
    let mut wanted = 0usize;
    for (ptr, len) in iovecs(mem, iovs, count)? {
        range(mem, ptr, len)?;
        wanted = wanted.saturating_add(len).min(mem.len());
    }
    let data = match (state.fd(fd)?, offset) {
        (Fd::Stdin, None) => {
            if !state.ready {
                return Err(errno::BUSY.into());
            }
            if wanted > 0 && !state.eof && state.stdin_at == state.stdin.len() {
                let host = state.fs.channel();
                host.send(b'S', &[]).map_err(Fail::Host)?;
                state.stdin = host.stdin().map_err(Fail::Host)?;
                state.stdin_at = 0;
                state.eof = state.stdin.is_empty();
            }
            let start = state.stdin_at.min(state.stdin.len());
            let end = start.saturating_add(wanted).min(state.stdin.len());
            state.stdin_at = end;
            state.stdin[start..end].to_vec()
        }
        (Fd::File { read: false, .. }, _) => return Err(errno::BADF.into()),
        (Fd::File { path, node, at, .. }, offset) => {
            let (path, node, from) = (path.clone(), node.clone(), offset.unwrap_or(*at));
            let data = state.fs.read(path.as_deref(), &node, from, wanted)?;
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

fn write_fd<B: Volume>(
    mem: &[u8],
    state: &mut State<B>,
    fd: i32,
    iovs: i32,
    count: i32,
    offset: Option<u64>,
) -> Outcome<usize> {
    let data = gather(mem, iovs, count)?;
    match (state.fd(fd)?, offset) {
        (Fd::Stdout, None) => output(state, b'O', &data)?,
        (Fd::Stderr, None) => output(state, b'E', &data)?,
        (Fd::File { write: false, .. }, _) => return Err(errno::BADF.into()),
        (
            Fd::File {
                path,
                node,
                at,
                append,
                ..
            },
            offset,
        ) => {
            let (path, node) = (path.clone(), node.clone());
            let position = match (offset, *append) {
                (Some(offset), _) => Some(offset),
                (None, true) => None,
                (None, false) => Some(*at),
            };
            let (written, end) = state.fs.write(path.as_deref(), &node, position, &data)?;
            if offset.is_none()
                && let Fd::File { at, .. } = state.fd(fd)?
            {
                *at = end;
            }
            return Ok(written);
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
const FD_READ: i64 = 1 << 1;
const FD_WRITE: i64 = 1 << 6;
const FD_FILESTAT_GET: i64 = 1 << 21;
const FD_FILESTAT_SET_SIZE: i64 = 1 << 22;

fn open<B: Volume>(
    state: &mut State<B>,
    path: Vec<String>,
    oflags: i32,
    rights: i64,
    fdflags: i32,
) -> Outcome<u32> {
    if state.fds.len() >= 1024 {
        return Err(errno::NOSPC.into());
    }
    let read = rights & FD_READ != 0;
    let write = rights & FD_WRITE != 0;
    let options = Open {
        read,
        write,
        create: oflags & O_CREAT != 0,
        exclusive: oflags & O_EXCL != 0,
        truncate: oflags & O_TRUNC != 0,
        directory: oflags & O_DIRECTORY != 0,
    };
    if options.truncate && !write {
        return Err(errno::NOTCAPABLE.into());
    }
    let fd = match state.fs.open(&path, options)? {
        None => Fd::Directory {
            path: Some(path),
            preopen: false,
        },
        Some(node) => Fd::File {
            path: Some(path),
            node,
            at: 0,
            append: fdflags & FD_APPEND != 0,
            read,
            write,
        },
    };
    Ok(state.insert_fd(fd))
}

fn readdir<B: Volume>(
    mem: &mut [u8],
    state: &mut State<B>,
    fd: i32,
    buf: i32,
    len: i32,
    cookie: u64,
) -> Outcome<usize> {
    let path = state.base(fd)?;
    let ino = state.fs.stat(&path)?.ino;
    let mut entries = vec![(".".to_string(), ino, true), ("..".to_string(), ino, true)];
    entries.extend(state.fs.entries(&path)?);
    let mut out = Vec::new();
    for (index, (name, ino, is_directory)) in entries.into_iter().enumerate().skip(cookie as usize)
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

pub(crate) fn call<B: Volume>(
    caller: &mut Caller<'_, State<B>>,
    f: impl FnOnce(&mut [u8], &mut State<B>) -> Outcome<()>,
) -> Result<i32, Error> {
    let memory = caller
        .get_export("memory")
        .and_then(|export| export.into_memory())
        .ok_or_else(|| Error::new("module does not export its memory"))?;
    let (mem, state) = memory.data_and_store_mut(caller);
    match f(mem, state) {
        Ok(()) => Ok(0),
        Err(Fail::Errno(errno)) => Ok(errno as i32),
        Err(Fail::Host(error)) => Err(Error::host(HostFailure(format!("{error:#}")))),
    }
}

macro_rules! wasi {
    ($linker:expr, $name:literal, |$mem:ident, $state:ident $(, $arg:ident : $ty:ty)*| $body:expr) => {
        $linker.func_wrap(MODULE, $name, |mut caller: Caller<'_, State<B>>, $($arg: $ty),*| -> Result<i32, Error> {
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

pub fn add<B: Volume>(linker: &mut Linker<State<B>>) -> anyhow::Result<()> {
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
        let bounds = range(mem, buf, len as u32 as usize)?;
        for chunk in mem[bounds].chunks_mut(8) {
            chunk.copy_from_slice(&state.next_random().to_le_bytes()[..chunk.len()]);
        }
        Ok(())
    });
    linker.func_wrap(MODULE, "proc_exit", |code: i32| -> Result<(), Error> {
        Err(Error::i32_exit(code))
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
        let (filetype, flags, base, inheriting) = match state.fd(fd)? {
            Fd::Stdin => (
                FILETYPE_CHARACTER_DEVICE,
                0u16,
                FD_READ | FD_FILESTAT_GET,
                0i64,
            ),
            Fd::Stdout | Fd::Stderr => {
                (FILETYPE_CHARACTER_DEVICE, 0, FD_WRITE | FD_FILESTAT_GET, 0)
            }
            Fd::Directory { .. } => {
                let all = (1 << 30) - 1;
                (FILETYPE_DIRECTORY, 0, all, all)
            }
            Fd::File {
                append,
                read,
                write,
                ..
            } => {
                // datasync, seek, set_flags, sync, tell, advise and filestat_get
                let mut rights = 0xff & !(FD_READ | FD_WRITE) | FD_FILESTAT_GET;
                if *read {
                    rights |= FD_READ;
                }
                if *write {
                    rights |= FD_WRITE | FD_FILESTAT_SET_SIZE;
                }
                (FILETYPE_REGULAR_FILE, u16::from(*append), rights, 0)
            }
        };
        let mut stat = [0u8; 24];
        stat[0] = filetype;
        stat[2..4].copy_from_slice(&flags.to_le_bytes());
        stat[8..16].copy_from_slice(&base.to_le_bytes());
        stat[16..24].copy_from_slice(&inheriting.to_le_bytes());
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
        "fd_filestat_get",
        |mem, state, fd: i32, ptr: i32| {
            let stat = match state.fd(fd)? {
                Fd::Directory { path, .. } => {
                    let path = path.clone().ok_or(errno::BADF)?;
                    state.fs.stat(&path)?
                }
                Fd::File { node, .. } => {
                    let node = node.clone();
                    state.fs.file_stat(&node)?
                }
                _ => return write_filestat(mem, ptr, 0, FILETYPE_CHARACTER_DEVICE, 0),
            };
            node_filestat(mem, ptr, stat)
        }
    );
    wasi!(
        linker,
        "fd_filestat_set_size",
        |mem, state, fd: i32, size: i64| {
            let Fd::File {
                path,
                node,
                write: true,
                ..
            } = state.fd(fd)?
            else {
                return Err(errno::BADF.into());
            };
            let (path, node) = (path.clone(), node.clone());
            state.fs.resize(path.as_deref(), &node, size as u64)
        }
    );
    wasi!(
        linker,
        "fd_advise",
        |mem, state, fd: i32, _offset: i64, _len: i64, _advice: i32| state.fd(fd).map(|_| ())
    );
    wasi!(linker, "fd_datasync", |mem, state, fd: i32| state
        .sync(fd, true));
    wasi!(linker, "fd_sync", |mem, state, fd: i32| state
        .sync(fd, false));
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
            range(mem, nread, 4)?;
            let n = read(mem, state, fd, iovs, count, None)?;
            write_u32(mem, nread, n as u32)
        }
    );
    wasi!(
        linker,
        "fd_pread",
        |mem, state, fd: i32, iovs: i32, count: i32, offset: i64, nread: i32| {
            range(mem, nread, 4)?;
            let n = read(mem, state, fd, iovs, count, Some(offset as u64))?;
            write_u32(mem, nread, n as u32)
        }
    );
    wasi!(
        linker,
        "fd_write",
        |mem, state, fd: i32, iovs: i32, count: i32, nwritten: i32| {
            range(mem, nwritten, 4)?;
            let n = write_fd(mem, state, fd, iovs, count, None)?;
            write_u32(mem, nwritten, n as u32)
        }
    );
    wasi!(
        linker,
        "fd_pwrite",
        |mem, state, fd: i32, iovs: i32, count: i32, offset: i64, nwritten: i32| {
            range(mem, nwritten, 4)?;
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
                2 => state.fs.file_stat(&node)?.size as i64,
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
         rights: i64,
         _inheriting: i64,
         fdflags: i32,
         opened: i32| {
            let path = state.path(mem, fd, path, len)?;
            range(mem, opened, 4)?;
            let number = open(state, path, oflags, rights, fdflags)?;
            write_u32(mem, opened, number)
        }
    );
    wasi!(
        linker,
        "path_create_directory",
        |mem, state, fd: i32, path: i32, len: i32| {
            let path = state.path(mem, fd, path, len)?;
            state.fs.mkdir(&path)
        }
    );
    wasi!(
        linker,
        "path_filestat_get",
        |mem, state, fd: i32, _flags: i32, path: i32, len: i32, ptr: i32| {
            let path = state.path(mem, fd, path, len)?;
            node_filestat(mem, ptr, state.fs.stat(&path)?)
        }
    );
    wasi!(
        linker,
        "path_readlink",
        |mem, state, fd: i32, path: i32, len: i32, _buf: i32, _buf_len: i32, _used: i32| {
            // There are no symbolic links, reading anything else as one is invalid.
            let path = state.path(mem, fd, path, len)?;
            state.fs.stat(&path)?;
            Err(errno::INVAL.into())
        }
    );
    wasi!(
        linker,
        "path_remove_directory",
        |mem, state, fd: i32, path: i32, len: i32| {
            let path = state.path(mem, fd, path, len)?;
            state.remove(&path, true)
        }
    );
    wasi!(
        linker,
        "path_unlink_file",
        |mem, state, fd: i32, path: i32, len: i32| {
            let path = state.path(mem, fd, path, len)?;
            state.remove(&path, false)
        }
    );
    wasi!(
        linker,
        "path_rename",
        |mem, state, fd: i32, old: i32, old_len: i32, new_fd: i32, new: i32, new_len: i32| {
            let from = state.path(mem, fd, old, old_len)?;
            let to = state.path(mem, new_fd, new, new_len)?;
            state.fs.rename(&from, &to)?;
            state.moved(&from, Some(&to));
            Ok(())
        }
    );

    unsupported!(
        linker,
        "fd_fdstat_set_rights",
        errno::NOTSUP,
        (i32, i64, i64)
    );
    unsupported!(linker, "fd_allocate", errno::NOTSUP, (i32, i64, i64));
    unsupported!(
        linker,
        "fd_filestat_set_times",
        errno::NOTSUP,
        (i32, i64, i64, i32)
    );
    unsupported!(
        linker,
        "path_filestat_set_times",
        errno::NOTSUP,
        (i32, i32, i32, i32, i64, i64, i32)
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

    #[test]
    fn invalid_buffers_are_rejected_before_allocation() {
        let mut mem = [0u8; 16];
        assert!(iovecs(&mem, 0, i32::MAX).is_err());
        mem[4] = 16;
        mem[12] = 16;
        assert!(gather(&mem, 0, 2).is_err());
        assert_eq!(gather(&mem, 0, 1).unwrap(), mem);
    }

    #[test]
    fn paths_stay_under_the_preopen() {
        assert!(fs::resolve(&[], b"foo/../../secret").is_err());
        assert!(fs::resolve(&[], b"foo\0bar").is_err());
        assert!(fs::resolve(&[], &[b'a'; 256]).is_err());
        assert!(fs::resolve(&[], &b"a/".repeat(129)).is_err());
        assert_eq!(
            fs::resolve(&[], b"/foo/./bar/../file").unwrap(),
            ["foo", "file"]
        );
    }

    #[test]
    fn random_bytes_are_fixed() {
        let mut state = RANDOM_SEED;
        assert_eq!(
            splitmix64(&mut state).to_le_bytes(),
            [73, 86, 90, 98, 58, 142, 124, 218]
        );
    }
}
