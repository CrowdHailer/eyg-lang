# EYG CLI

CLI for running EYG programs and interacting with the EYG hub.

## Usage

*The CLI supports running EYG IR files, saved as `.eyg.json` and textual code file, saved as `.eyg`.*

*Set the remote to use with env variable `EYG_ORIGIN`.*

### Which subcommand do I want?

The three "execute" subcommands are close but not interchangeable.
Pick the one that matches what you're doing:

| Subcommand   | Runs effects? | Prints final value? | Source must be... | Exit code |
|--------------|---------------|---------------------|-------------------|-----------|
| `eyg script` | yes           | no — the `script` function's `Int` return value is the exit code | a record with a `script: (List(String)) -> Int` field | the returned `Int` |
| `eyg run`    | yes           | no                  | any expression    | 0 on success, 1 on error |
| `eyg eval`   | **no** (pure) | yes — prints the evaluated value | any expression | 0 on success, 1 on error |

Rules of thumb:

- **Production scripts** with command-line args and an exit code → `script`.
- **One-liner with side effects** ("read this file and print it") → `run`.
- **Pure computation you want to see the result of** ("what does this expression evaluate to?") → `eval`.

All accept the source as a file argument, as inline source `-c <code>` or from `-` / `--stdin`.

### Run a script

The `script` command will execute the a `script` function.
Command line args are passed as a list of strings and the return value should be a integer, that will be the final exit code.

A valid script file has the type `{script: (List(String)) -> Int, ..}`.

The `script` command accepts a source file containing text syntax or JSON encoded IR.

```sh
eyg script path/to/file
```

A shared script can be referenced by it's hash, or if published it's release.

```sh
eyg script #baguqee...
eyg script @myscript
```

### Start the REPL

Starting the REPL is the default command for the CLI, so run as follows.

```sh
eyg
```

Lines beginning with `/` are shell commands rather than EYG source:

| Command | Description |
|---|---|
| `/help` | show the available commands |
| `/scope` | list the variables in scope and their values |
| `/type <expr>`, `/t <expr>` | infer and show the type of an expression |


### TUI

`eyg tui` starts a chat with the agent.
The agent is configured by `.overlay.eyg` in the working directory.
The agent's code runs under the policy in that file.

Enter sends a message, a message sent while the agent is working steers it.
Tab sends a follow up, it waits until the agent would otherwise stop.
Esc stops the agent, Ctrl+R asks again for a reply that failed and Page Up and Page Down scroll.

Press `/` for commands, they are named after the CLI commands that do the same.

| Command    | Description |
|------------|-------------|
| `/overlay` | chat with the agent |
| `/chat`    | the same as `/overlay` |
| `/shell`   | write and run EYG in the structural shell |
| `/quit`    | leave the TUI, the same as Ctrl+Q |

Type the start of a command and Enter, or choose it with the arrow keys.
In a message, `/` is only a command when the message is empty.
In the shell, `/` is a command while navigating code.

### Structural shell

Run `eyg tui`, then `/shell`, and press `@` on an expression to choose a published package.
Type its name, use Tab to complete, and Enter to insert its latest release pinned
to a version and module CID. Esc cancels the picker.

The package list is fetched at startup. Module contents are fetched only when a
reference is inserted into the draft; its type is updated when the module arrives.
If you press Enter to run while references are loading, the draft is kept so you
can run it once they are ready.

Press `q` to import a file relative to the working directory. Type a path, use
Tab to complete file or directory names, and Enter to insert it. Hidden entries
appear when their name starts with a dot. Esc cancels the picker.

### Evaluate an expression

To evaluate a file, without running any effects, pass in the file to the CLI `eval` command.

```sh
eyg eval path/to/file.eyg
```

The `eval` command accepts EYG source as a text file or a JSON file.
The evaluated value will printed.
To evaluate inline source, pass `-c` or `--code`.

```sh
eyg eval -c '!int_add(1, 1)'
```

To evaluate source from stdin, pass `-` or `--stdin`.

```sh
printf '@standard.integer.add(1, 1)' | eyg eval -
```

### Run a file

**Prefer running a script, instead of running a file.**

The `run` command will execute the file and run any valid effects found.

```sh
eyg run path/to/file.eyg
```

The `run` command accepts EYG source as a text file or a JSON file.
To run inline source, pass `-c` or `--code`.

```sh
eyg run -c '!print("hello")'
```

To run source from stdin, pass `-` or `--stdin`.

```sh
printf 'perform StandardOut("hello")' | eyg run -
```


### Compile inline source

The `compile` command also accepts inline source.

```sh
eyg compile -c '!int_add(1, 1)'
```

Compile source from stdin with `-` or `--stdin`.

```sh
printf '@standard.integer.add(1, 1)' | eyg compile -
```

### Manage signatories

```sh
eyg signatory initial <name>
eyg signatory list
eyg signatory show <name>
```

The name is a local alias for the principal. `list` displays safe local metadata
and current hub status for each immediate `.json` credential. `show` displays
the same metadata followed by the principal's complete hub event history.
Neither inspection command prints private keys or modifies local files.

See the
[Managing signatories](../../guides/managing_signatories.md) guide for storage,
security, backup, publishing, and planned management commands.

### Share

```sh
eyg share path/to/file.eyg
```

Shares the module and its local import dependencies as a bundle.

All release references must be fully pinned as `@name:version:<module-cid>`.

### Publish

```sh
eyg publish package-name path/to/file.eyg
```

The package name must first be granted to your signatory by a hub administrator.
Use `eyg signatory list` to inspect your local identity and its status on the hub.

## Contributing

Much TUI code is agent generated, so that I can dog food the end product of using the TUI.
To improve code quality components are being periodically moved to dependency libraries.
