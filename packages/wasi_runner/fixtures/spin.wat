;; Never finishes, it can only be stopped by running out of fuel or time.
(module
  (memory (export "memory") 1)
  (func (export "_start") (loop $forever (br $forever))))
