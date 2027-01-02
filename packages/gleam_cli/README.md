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

`run`, `script`, `shell`, `tui` and `chat` accept either `--role <name>` or
`--policy <path>`.
The default is `user`, which is only limited by a [workspace](#workspaces).
Arguments after the script go to the script.

```sh
eyg run --role reader report.eyg
eyg run --policy ./reader.eyg report.eyg
eyg script --role reader entry.eyg first second
eyg shell --role reader
```

### Workspaces

Use a project without trusting it with the rest of your computer.

A workspace is a directory with a `.eyg` directory in it.
Start `run`, `script`, `shell`, `tui` or `chat` in one, or any directory below it, and that workspace is used.

```sh
cd project
eyg chat
eyg script --role client entry.eyg
eyg chat --host
```

`--host` leaves the workspace, programs can then do everything you can.
That is also the default outside a workspace, so **a project without a `.eyg` directory is not limited**.
`--workspace <path>` uses any other directory as the workspace.

Programs, and anything they import, see the workspace as the whole computer:

- It is the root of the filesystem, so `/` lists the project.
  The working directory is the one you start in, or `/` if that is outside the workspace.
  The program and `--policy` are found in the workspace, use `--host` to run a script from anywhere else.
  Links that lead out of it are refused.
- `/.eyg/roles/<name>.eyg` are the roles, your own roles are not available.
- `/.eyg/env` cannot be read or written by any role, including `user`.
- `Env` only has the variables from `--env-file <path>`.
- There is no `Exec`.
- `Fetch` only reaches the public internet, not your computer or the networks it is on.
- `.git` cannot be read or written, use git outside the workspace.
  The config of a repository can make the next `git status` on your computer run any program.
  So any other directory that git would use as a repository cannot be changed.

You can [grant](#workspace-grants) a workspace variables, secrets and local hosts from your computer.

The env file has a `KEY=value` on each line.
Its path is on your computer and not in the workspace, so it can be a file the project cannot read.

```sh
eyg tui --env-file .eyg/env/dev
```

The project can use and send these values anywhere, unless they are [secrets](#workspace-grants).
A role can also keep them from programs, as in the [example](../../examples/workspace/README.md), but a project writes its own roles.

A program that can write to the project can change its roles and any script in it.
Use a role to limit what is written, and run scripts from the project only if you trust it.

A directory that contains your EYG configuration, such as your home directory, cannot be a workspace.

The other commands do not perform effects and are not limited by a workspace.

#### Workspace grants

What a workspace can use from your computer is listed in your own configuration.
The file is found from the absolute path of the workspace, without links.
For `/home/me/project` it is `~/.config/eyg/workspace/home/me/project.json`.
On macOS `~/.config` is `~/Library/Application Support`, unless `XDG_CONFIG_HOME` is set.

```json
{
  "env": ["EDITOR"],
  "secrets": {"API_KEY": ["api.example.com"]},
  "local": ["localhost:3000"]
}
```

`env` lists variables the workspace can read.
Variables in an env file replace granted ones.

`secrets` lists variables that are only for sending to some hosts, they can also be in an env file.
No role can read the value, `Env` returns `<API_KEY>`.
That is replaced with the value in the headers of https requests to those hosts.
A redirect to any other host is followed without the value.
The hosts are trusted not to send the value back.

`local` lists hosts on your computer or its networks that `Fetch` can reach.
Each is written as it is in a URL, with the port unless it is the default.
List a host here if you need an HTTP proxy that does not accept IP addresses, as it is otherwise asked for the address that was checked.

#### Install scripts

A project can suggest grants with a script that writes them, such as [`install.eyg`](../../examples/workspace/install.eyg) in the example workspace.

```sh
cd project
eyg script --host install.eyg
```

It runs on your computer with all your permissions.
Read it first, including when you run it again because a program in the workspace can change it.

To write one for your project:

- Keep it short enough to read, without imports.
- Only write the grants, and do not replace ones that exist.
- Grant as little as possible, for example a secret for one host and not a variable.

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

Run `eyg shell` to start the line-based REPL. `eyg` is shorthand for `eyg shell`.
To load a shell configuration, run `eyg shell entry.eyg`.

Lines beginning with `/` are shell commands rather than EYG source:

| Command | Description |
|---|---|
| `/help` | show the available commands |
| `/scope` | list the variables in scope and their values |
| `/type <expr>`, `/t <expr>` | infer and show the type of an expression |

### TUI

`eyg tui` opens the structural shell. `eyg chat` opens the agent.
**By default, the shell and agent start as `user` with your full operating system permissions, unless they are in a [workspace](#workspaces).**
Pass `--role <name>` to choose a role from `/role` or `--policy <path>` to load
a [policy file](#agent-roles). The policy also applies to the optional shell configuration.

```sh
eyg tui --role reader entry.eyg
eyg tui --policy ./reader.eyg
eyg chat --role reader
```

Esc stops the agent and Ctrl+R asks again for a reply that failed.

Press `/` for commands.

| Command    | Description |
|------------|-------------|
| `/chat`    | chat with the agent |
| `/shell`   | write and run EYG in the structural shell |
| `/connect` | save a provider profile and start a fresh conversation with it |
| `/provider` | list provider files and start a fresh conversation with the selected provider |
| `/model` | discover models or enter an exact model ID, keeping history |
| `/check` | check access to the model list without a completion |
| `/role` | choose a role |
| `/clear` | cancel the turn, forget chat messages and reset usage |
| `/quit`    | leave the TUI, the same as Ctrl+Q |

Type the start of a command and Enter, or choose it with the arrow keys.
In a message, `/` is only a command when the message is empty.
In the shell, `/` is a command while navigating code.

Switch settings when idle. Press Esc to discard a failed turn first.

#### Agent roles

`/role` lists `~/.config/eyg/roles/<name>.eyg` files. Each returns `{colour, policy}`.
In a [workspace](#workspaces) they are in `/.eyg/roles`.
The policy is a function that is called once, when the role is chosen, and returns the gates.
It can perform `Env` and no other effect, the gates it returns are pure.
With `--policy <path>`, the file returns just the policy function. Imports resolve
relative to that file, and the role name is the path exactly as typed.
You can choose a role in the structural shell without configuring a chat provider.
Both screens show the active role. Changing it preserves the draft, bindings and
history. Functions you defined earlier use the active policy when called.

To migrate a policy that is a record wrap it in a function, `policy: (_) -> { <record> }`.
To migrate a project `.overlay.eyg`, put its policy in the `policy` field of a [role](../overlay/README.md#configuration).
Use fixed paths instead of `perform CWD({})` and resolve imports relative to the role file.

#### Provider profiles

Use `/connect` to choose Mistral, Ollama Cloud or OpenAI. Enter your API token
and press Enter to review the profile name, which defaults to the provider name.
The token is masked. Tab switches fields and Esc cancels.

Press Enter on the name to save. If the file already exists, a warning appears
below the name. Change the name to keep both profiles, or press Enter to replace
the existing file. Profiles store the token in a private file (mode `0600`).

`/provider` lists `~/.config/eyg/providers/<name>.json` files. The filename identifies the subscription.
Changing providers clears the conversation and keeps the active role.

In `/model`, press Space to toggle **Make default**. Press Enter to save the
selected or typed model as the active provider's default. Leave the box unchecked
to change the model for this session only.

### Session limits

Set preferences in `~/.config/eyg/eyg.json`:

```json
{
  "limits": { "contextTokens": 500000 },
  "replayThinking": true
}
```

When the latest chat reply's input plus output tokens reach `contextTokens`,
the TUI summarizes earlier messages before the next request. It keeps the pending
input and its tool calls together. The full conversation stays visible until cleared.

Set the threshold below the model's context window to leave room for new input,
tool results and the reply. Providers that omit usage cannot trigger automatic compaction.
The footer shows the latest reply's count against the limit, and `compacting…` while summarizing.
Set `replayThinking` to false only if your provider accepts omission of prior reasoning.

| Key under `limits` | Default | Scope |
| --- | ---: | --- |
| `contextTokens` | 500000 | compaction threshold for the latest chat request and reply |
| `outputChars` | 16000 | per tool for logs and separately for the returned value, keeping both ends of long results |
| `actionSeconds` | 120 | cooperative time limit for each tool or completion |
| `idleMs` | 30000 | provider response inactivity |

Three consecutive matching execution errors stop a run.
Esc aborts the provider request and discards pending work.
Synchronous code can block the timer and effects already started may finish.
Truncated streams require explicit retry. The TUI retries HTTP 429, 502, 503 or 504 once before streaming if the wait is at most three seconds.

### Structural shell

Run `eyg tui` and press `@` on an expression to choose a published package.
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
