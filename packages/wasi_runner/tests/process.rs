//! Exercise the actual wire protocol with the same binary as the CLI and Cloud.
use sha2::{Digest, Sha256};
use std::{
    io::{Read, Write},
    process::{Child, Command, Stdio},
};

fn send(child: &mut Child, frame: &[u8]) {
    let input = child.stdin.as_mut().unwrap();
    input
        .write_all(&(frame.len() as u32).to_be_bytes())
        .unwrap();
    input.write_all(frame).unwrap();
}

fn receive(child: &mut Child) -> Vec<u8> {
    let output = child.stdout.as_mut().unwrap();
    let mut size = [0; 4];
    output.read_exact(&mut size).unwrap();
    let mut frame = vec![0; u32::from_be_bytes(size) as usize];
    output.read_exact(&mut frame).unwrap();
    frame
}

fn start(bytes: &[u8], initial: &[u8]) -> Child {
    let root = format!("01701220{:x}", Sha256::digest([10, 2, 8, 1]));
    let mut child = Command::new(env!("CARGO_BIN_EXE_eyg-wasi-run"))
        .args([
            "--interactive",
            "--root",
            &root,
            "--fuel",
            "100000000000",
            "--max-memory",
            "1048576",
            "--max-write",
            "1024",
            "--max-output",
            "5",
            "--",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    send(&mut child, &[b"I", initial].concat());
    send(&mut child, &[b"M", bytes].concat());
    child
}

#[test]
fn streams_with_one_limit_and_no_replay() {
    let mut child = start(include_bytes!("../fixtures/interactive.wasm"), b"abc");
    assert_eq!(receive(&mut child), b"Y");
    assert_eq!(receive(&mut child), b"Oabc");
    assert_eq!(receive(&mut child), b"S");
    send(&mut child, b"Idef");
    assert_eq!(receive(&mut child), b"Ode");
    assert_eq!(receive(&mut child), b"S");
    send(&mut child, b"I");
    assert_eq!(receive(&mut child)[0], b'D');
    assert_eq!(receive(&mut child), b"Rexit 0");
    assert!(child.wait().unwrap().success());
}

#[cfg(unix)]
#[test]
fn control_pipe_closure_cancels_busy_guest() {
    let mut child = start(include_bytes!("../fixtures/spin.wasm"), b"");
    assert_eq!(receive(&mut child), b"Y");
    drop(child.stdin.take());
    for _ in 0..200 {
        if child.try_wait().unwrap().is_some() {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    let _ = child.kill();
    let _ = child.wait();
    panic!("guest survived control channel closure");
}

#[test]
fn interactive_does_not_grant_window_imports() {
    let mut child = start(include_bytes!("../fixtures/window.wasm"), b"");
    let outcome = receive(&mut child);
    assert!(outcome.starts_with(b"Rtrap "));
    assert!(String::from_utf8_lossy(&outcome).contains("eyg_window"));
    assert!(child.wait().unwrap().success());
}
