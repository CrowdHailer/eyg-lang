---
name: Writing scripts
description: Write scripts to run on your computer.
group: Start here
order: 30
---

Make sure you have the CLI installed — see
[first program](/guides/first-program) or [install from source](/guides/install-from-source).

Save the hello world example below as `hello.eyg`:

```eyg
#!/usr/bin/env eyg
{
  script: (_) -> {
    let _ = perform StandardOut("Hello, World!\n")
    0
  }
}
```

Update permissions `chmod +x hello.eyg`, then run the script directly
`./hello.eyg`. It prints `Hello, World!` and exits with status `0`.

**Note:** running a script does not type check it.
Type check a script using the `eyg check` command.

## Scripts and modules

Any file containing valid source code is a module.
A file containing just `5` is a module.

An EYG script is a function from the list of script arguments to a returned
exit code. The inferred type of a script function is
`(List(String)) -> Integer`.

A valid script module has a script function as a field of a record.
The type of a script file/module is `{script: (List(String)) -> Integer, ..}`.
Records are extensible, so a script module may carry more fields.

Run a script using `eyg script path/to/script`.

### Entryfiles

An entryfile is the first module run.
Because records are extensible, an entryfile can be a valid script file
with other fields. For example a module with a `shell` field is a valid
shell config.

Top-level modules may be executable and have a shebang
(`#!/usr/bin/env eyg`).

This example works both as a script and as a shell config:

```eyg
// entry.eyg
{
  script: (arguments) -> {
    let _ = perform StandardOut("running with the script entrypoint\n")
    0
  },
  shell: (_) -> {
    // `Break` is a signal the shell recognises: performing it stops the
    // current input and returns to the prompt. A shell field that
    // performs nothing useful yet keeps `eyg shell` exit-free.
    perform Break({})
  }
}
```

Start the shell with `eyg shell entry.eyg`.
Run the script with `eyg script entry.eyg`.

EYG is a strongly typed replacement for `bash`, `make` and shell tools in
general. Type check your whole project, application and scripts with
`eyg check entry.eyg`.

## Where next

- [CLI effects reference](/guides/cli-effects-reference) — what scripts can do.
- [Writing tests with aok](/guides/writing-tests-with-aok) — test your scripts.