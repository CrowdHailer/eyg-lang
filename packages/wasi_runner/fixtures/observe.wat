;; Writes everything a module could use to tell runs apart to stdout:
;; the wall clock (8 bytes), 8 random bytes, the filestat of / (64 bytes) and a listing of / (the rest).
(module
  (import "wasi_snapshot_preview1" "clock_time_get" (func $clock_time_get (param i32 i64 i32) (result i32)))
  (import "wasi_snapshot_preview1" "random_get" (func $random_get (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_filestat_get" (func $fd_filestat_get (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_readdir" (func $fd_readdir (param i32 i32 i32 i64 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_write" (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (memory (export "memory") 1)
  (func (export "_start")
    (drop (call $clock_time_get (i32.const 0) (i64.const 1) (i32.const 104)))
    (drop (call $random_get (i32.const 112) (i32.const 8)))
    (drop (call $fd_filestat_get (i32.const 3) (i32.const 120)))
    (drop (call $fd_readdir (i32.const 3) (i32.const 184) (i32.const 256) (i64.const 0) (i32.const 96)))
    (i32.store (i32.const 0) (i32.const 104))
    (i32.store (i32.const 4) (i32.add (i32.const 80) (i32.load (i32.const 96))))
    (drop (call $fd_write (i32.const 1) (i32.const 0) (i32.const 1) (i32.const 8)))))
