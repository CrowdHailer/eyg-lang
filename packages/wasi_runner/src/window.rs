//! Optional EYG extension for one guest-owned surface. The application
//! exchanges only pixels and local events. X11 stays in the trusted helper.
use crate::fs::{Outcome, errno};
use crate::wasi::{State, bytes, call, range};
use std::env;
use std::io::{self, Read, Write};
use std::process::{Child, Command, Stdio};
use wasmi::{Caller, Linker};

const MODULE: &str = "eyg_window";

pub enum Slot {
    Unused,
    Open(Window),
    Closed,
}

impl Slot {
    fn active(&mut self) -> Outcome<&mut Window> {
        match self {
            Slot::Open(window) => Ok(window),
            _ => Err(errno::BADF.into()),
        }
    }
}

pub struct Window {
    child: Child,
    size: usize,
}

impl Drop for Window {
    fn drop(&mut self) {
        // All exits, including traps, release the window before returning.
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

impl Window {
    fn open(bounds: [i32; 4], title: &[u8]) -> io::Result<Self> {
        let program = env::var_os("EYG_SCREEN").unwrap_or_else(|| "eyg-screen".into());
        let mut command = Command::new(program);
        command
            .arg("window")
            .env_clear()
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        for key in ["PATH", "DISPLAY", "XAUTHORITY"] {
            if let Some(value) = env::var_os(key) {
                command.env(key, value);
            }
        }
        let mut window = Self {
            child: command.spawn()?,
            size: bounds[2] as usize * bounds[3] as usize * 4,
        };
        let mut header = vec![b'O'];
        for n in bounds {
            header.extend(n.to_le_bytes());
        }
        header.extend((title.len() as u32).to_le_bytes());
        header.extend(title);
        window.request(&header, &[])?;
        Ok(window)
    }

    fn request(&mut self, header: &[u8], body: &[u8]) -> io::Result<()> {
        let writer = self.child.stdin.as_mut().unwrap();
        writer.write_all(header)?;
        writer.write_all(body)?;
        let mut status = [0];
        self.child
            .stdout
            .as_mut()
            .unwrap()
            .read_exact(&mut status)?;
        if status != [0] {
            return Err(io::Error::other("window operation failed"));
        }
        Ok(())
    }
}

pub fn add<B: crate::fs::Volume>(linker: &mut Linker<State<B>>) -> anyhow::Result<()> {
    linker.func_wrap(
        MODULE,
        "open",
        |mut caller: Caller<'_, State<B>>,
         x: i32,
         y: i32,
         width: i32,
         height: i32,
         ptr: i32,
         len: i32| {
            call(&mut caller, |mem, state| {
                if !state.ready || !matches!(state.window, Slot::Unused) {
                    return Err(errno::BUSY.into());
                }
                if !(0..=32767).contains(&x)
                    || !(0..=32767).contains(&y)
                    || !(1..=1280).contains(&width)
                    || !(1..=720).contains(&height)
                    || !(0..=128).contains(&len)
                {
                    return Err(errno::INVAL.into());
                }
                let title = bytes(mem, ptr, len)?;
                if std::str::from_utf8(title).is_err() {
                    return Err(errno::INVAL.into());
                }
                // At most one helper launch, even if opening the display fails.
                state.window = Slot::Closed;
                state.window = Slot::Open(
                    Window::open([x, y, width, height], title).map_err(|_| errno::NOTCAPABLE)?,
                );
                Ok(())
            })
        },
    )?;
    linker.func_wrap(
        MODULE,
        "present",
        |mut caller: Caller<'_, State<B>>, ptr: i32| {
            call(&mut caller, |mem, state| {
                let window = state.window.active()?;
                let frame = &mem[range(mem, ptr, window.size)?];
                window.request(b"P", frame).map_err(|_| errno::BADF)?;
                Ok(())
            })
        },
    )?;
    linker.func_wrap(
        MODULE,
        "next_event",
        |mut caller: Caller<'_, State<B>>, ptr: i32| {
            call(&mut caller, |mem, state| {
                let window = state.window.active()?;
                let out = range(mem, ptr, 16)?;
                window.request(b"E", &[]).map_err(|_| errno::BADF)?;
                window
                    .child
                    .stdout
                    .as_mut()
                    .unwrap()
                    .read_exact(&mut mem[out])
                    .map_err(|_| errno::BADF)?;
                Ok(())
            })
        },
    )?;
    linker.func_wrap(MODULE, "close", |mut caller: Caller<'_, State<B>>| {
        call(&mut caller, |_, state| {
            let window = state.window.active()?;
            let closed = window.request(b"C", &[]);
            state.window = Slot::Closed;
            closed.map_err(|_| errno::BADF)?;
            Ok(())
        })
    })?;
    Ok(())
}
