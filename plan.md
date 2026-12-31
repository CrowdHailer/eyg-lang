# Run a WebAssembly command from the EYG CLI

Read a WebAssembly command from a file or use bytes already in your program.

With `WasiExec`, choose a working folder, pass arguments and input, then
wait for the exit status and output. File changes take effect as the
command runs. The command can handle a failed operation and continue.

Try it by formatting and compiling a small Gleam project, then run the
generated JavaScript.
