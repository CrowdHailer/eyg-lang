;; Functions for testing WasmCall.
;; Compile with `wat2wasm calls.wat` after any change.
(module
  (memory (export "memory") 1)
  (global $calls (mut i32) (i32.const 0))
  ;; Input is always written at 1024, memory grows if it does not fit.
  (func (export "alloc") (param $len i32) (result i32)
    (drop (memory.grow (i32.shr_u (local.get $len) (i32.const 16))))
    (i32.const 1024))
  (func (export "echo") (param $ptr i32) (param $len i32) (result i64)
    (i64.or
      (i64.shl (i64.extend_i32_u (local.get $ptr)) (i64.const 32))
      (i64.extend_i32_u (local.get $len))))
  ;; One byte, the number of times it has been called on this instance.
  (func (export "count") (param i32 i32) (result i64)
    (global.set $calls (i32.add (global.get $calls) (i32.const 1)))
    (i32.store8 (i32.const 0) (global.get $calls))
    (i64.const 1))
  (func (export "trap") (param i32 i32) (result i64) unreachable)
  (func (export "spin") (param i32 i32) (result i64) (loop $l (br $l)) unreachable)
  (func (export "outside") (param i32 i32) (result i64) (i64.const -1))
  (func (export "number") (param i32 i32) (result i32) (i32.const 1)))
