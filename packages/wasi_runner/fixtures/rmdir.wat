;; Return the errno from removing the only child of the mount.
(module
  (import "wasi_snapshot_preview1" "path_remove_directory"
    (func $rmdir (param i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "proc_exit" (func $exit (param i32)))
  (memory (export "memory") 1)
  (data (i32.const 0) "child")
  (func (export "_start")
    (call $exit (call $rmdir (i32.const 3) (i32.const 0) (i32.const 5)))))
