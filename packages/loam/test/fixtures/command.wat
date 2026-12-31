;; A WASI command for testing WasiCall, the first letter of its first argument selects what it does.
;; Compile with `wat2wasm command.wat` after any change.
(module
  (import "wasi_snapshot_preview1" "args_sizes_get" (func $args_sizes_get (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "args_get" (func $args_get (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_read" (func $fd_read (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_write" (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_prestat_get" (func $fd_prestat_get (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "random_get" (func $random_get (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "clock_time_get" (func $clock_time_get (param i32 i64 i32) (result i32)))
  (import "wasi_snapshot_preview1" "path_open"
    (func $path_open (param i32 i32 i32 i32 i32 i64 i64 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "proc_exit" (func $proc_exit (param i32)))
  (memory (export "memory") 1)
  (data (i32.const 512) "problem")

  ;; 0 count, 4 size, 8 buffer list, 24 total, 32 argument pointers, 1024 argument text, 4096 data
  (func $write (param $fd i32) (param $at i32) (param $length i32)
    (i32.store (i32.const 8) (local.get $at))
    (i32.store (i32.const 12) (local.get $length))
    (drop (call $fd_write (local.get $fd) (i32.const 8) (i32.const 1) (i32.const 24))))

  (func $is (param $letter i32) (result i32)
    (i32.eq (i32.load8_u (i32.load (i32.const 36))) (local.get $letter)))

  (func (export "_start")
    (drop (call $args_sizes_get (i32.const 0) (i32.const 4)))
    (drop (call $args_get (i32.const 32) (i32.const 1024)))
    ;; arguments: write all the argument text
    (if (call $is (i32.const 97)) (then
      (call $write (i32.const 1) (i32.const 1024) (i32.load (i32.const 4)))))
    ;; echo: copy stdin to stdout, using two buffers of 3 and 4 bytes, then exit 3
    (if (call $is (i32.const 101)) (then
      (loop $next
        (i32.store (i32.const 8) (i32.const 4096))
        (i32.store (i32.const 12) (i32.const 3))
        (i32.store (i32.const 16) (i32.const 4099))
        (i32.store (i32.const 20) (i32.const 4))
        (drop (call $fd_read (i32.const 0) (i32.const 8) (i32.const 2) (i32.const 24)))
        (if (i32.load (i32.const 24)) (then
          (call $write (i32.const 1) (i32.const 4096) (i32.load (i32.const 24)))
          (br $next))))
      (call $write (i32.const 2) (i32.const 512) (i32.const 7))
      (call $proc_exit (i32.const 3))))
    ;; host: random bytes and the time
    (if (call $is (i32.const 104)) (then
      (i64.store (i32.const 4104) (i64.const -1))
      (drop (call $random_get (i32.const 4096) (i32.const 8)))
      (drop (call $clock_time_get (i32.const 0) (i64.const 0) (i32.const 4104)))
      (call $write (i32.const 1) (i32.const 4096) (i32.const 16))))
    ;; files: exit with the error from opening a file
    (if (call $is (i32.const 102)) (then
      (call $proc_exit (call $path_open (i32.const 3) (i32.const 0) (i32.const 512) (i32.const 7)
        (i32.const 0) (i64.const 0) (i64.const 0) (i32.const 0) (i32.const 24)))))
    ;; directories: exit with the error from looking for the first directory
    (if (call $is (i32.const 100)) (then
      (call $proc_exit (call $fd_prestat_get (i32.const 3) (i32.const 24)))))
    ;; panic: describe a problem and trap
    (if (call $is (i32.const 112)) (then
      (call $write (i32.const 2) (i32.const 512) (i32.const 7))
      unreachable))
    ;; outside: write from outside of memory
    (if (call $is (i32.const 111)) (then
      (call $write (i32.const 1) (i32.const -8) (i32.const 8))))))
