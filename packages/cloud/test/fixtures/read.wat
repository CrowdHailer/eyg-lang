;; Reads /in.txt and lists /, then writes the error number of each as a byte, then what was read.
(module
  (import "wasi_snapshot_preview1" "path_open"
    (func $path_open (param i32 i32 i32 i32 i32 i64 i64 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_read" (func $fd_read (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_readdir" (func $fd_readdir (param i32 i32 i32 i64 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_write" (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "proc_exit" (func $proc_exit (param i32)))
  (memory (export "memory") 1)
  (data (i32.const 100) "in.txt")
  (func (export "_start")
    ;; Open in.txt with only the fd_read right, the fd is written at 12.
    (drop (call $path_open
      (i32.const 3) (i32.const 0) (i32.const 100) (i32.const 6) (i32.const 0)
      (i64.const 2) (i64.const 0) (i32.const 0) (i32.const 12)))
    ;; iovec at 0 points to a 64 byte buffer at 1000, the count read is written at 8.
    (i32.store (i32.const 0) (i32.const 1000))
    (i32.store (i32.const 4) (i32.const 64))
    (i32.store8 (i32.const 500)
      (call $fd_read (i32.load (i32.const 12)) (i32.const 0) (i32.const 1) (i32.const 8)))
    (i32.store8 (i32.const 501)
      (call $fd_readdir (i32.const 3) (i32.const 2000) (i32.const 256) (i64.const 0) (i32.const 16)))
    (i32.store (i32.const 20) (i32.const 500))
    (i32.store (i32.const 24) (i32.const 2))
    (drop (call $fd_write (i32.const 1) (i32.const 20) (i32.const 1) (i32.const 28)))
    (i32.store (i32.const 20) (i32.const 1000))
    (i32.store (i32.const 24) (i32.load (i32.const 8)))
    (drop (call $fd_write (i32.const 1) (i32.const 20) (i32.const 1) (i32.const 28)))
    (call $proc_exit (i32.const 0))))
