---
name: Exec effect
description: Why Exec on the CLI returns combined output, clears the environment around the call and has no timeout.
date: 2026-12-22
---

`Exec` is run with the shellout library, which decides some of its shape.

- Shellout returns standard error appended to standard output, so the result has one `output` field rather than RunWasm's `stdout` and `stderr`.
- Shellout adds the given variables to the CLI's environment and cannot remove one.
  The CLI's variables are unset for the synchronous call and restored after.
  Setting them to the empty string instead is not the same: gleam fails to build its HTTP client with `SSL_CERT_FILE=""`.
- Shellout blocks until the program ends, so there is no timeout.
- The program is looked up on the given `PATH`, not the CLI's, so which program runs depends only on the request.

`exec` is a required policy field. Policies saved before it existed, such as stored cloud policies, fail to load until it is added.
The overlay presets refuse it, even `allow_all`, as a program can read anything the user can, secret files included.
Cloud boxes and overlay execution answer `Error("Exec is unavailable")`.

Pinning programs by hash is not implemented.
