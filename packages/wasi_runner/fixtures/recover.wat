;; Report the first open's errno as one byte, then write to a different file.
(module
  (import "wasi_snapshot_preview1" "path_open"
    (func $open (param i32 i32 i32 i32 i32 i64 i64 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_write"
    (func $write (param i32 i32 i32 i32) (result i32)))
  (memory (export "memory") 1)
  (data (i32.const 32) "denied.txt")
  (data (i32.const 48) "allowed.txt")
  (data (i32.const 64) "ok")
  (func $create (param $name i32) (param $len i32) (result i32)
    (call $open (i32.const 3) (i32.const 0) (local.get $name) (local.get $len)
      (i32.const 9) (i64.const 64) (i64.const 0) (i32.const 0) (i32.const 12)))
  (func $send (param $fd i32) (param $data i32) (param $len i32)
    (i32.store (i32.const 0) (local.get $data))
    (i32.store (i32.const 4) (local.get $len))
    (if (call $write (local.get $fd) (i32.const 0) (i32.const 1) (i32.const 8))
      (then unreachable)))
  (func (export "_start")
    (i32.store8 (i32.const 16) (call $create (i32.const 32) (i32.const 10)))
    (call $send (i32.const 1) (i32.const 16) (i32.const 1))
    (if (call $create (i32.const 48) (i32.const 11)) (then unreachable))
    (call $send (i32.load (i32.const 12)) (i32.const 64) (i32.const 2))))
