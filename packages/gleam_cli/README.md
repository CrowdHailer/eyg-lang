# EYG CLI

CLI for running EYG programs and interacting with the EYG hub.

## Usage

*The CLI supports running EYG IR files, saved as `.eyg.json` and textual code file, saved as `.eyg`.*

*Set the remote to use with env variable `EYG_ORIGIN`.*

The standalone CLI ignores local `.env` and `bunfig.toml` files at startup. Export environment variables explicitly.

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
The default role is `user`. It has all the permissions of the selected host.
Arguments after the script go to the script.

```sh
eyg run --role reader report.eyg
eyg run --policy ./reader.eyg report.eyg
eyg script --role reader entry.eyg first second
eyg shell --role reader
```

### Workspaces

EYG looks for a real `.eyg` directory in the current directory, then its
parents. The nearest match selects the workspace. Only that workspace's
`.eyg/roles/*.eyg` files appear in `/role`. A linked, unreadable or malformed
marker stops startup. With no marker EYG runs on the host.

| Starting in `repo/src` with `repo/.eyg` | What EYG sees |
| --- | --- |
| `eyg run main.eyg` | `/` is `repo`, CWD is `/src` and the program is `/src/main.eyg`. |
| `eyg run --workspace .. /src/main.eyg` | `/` is `repo` and CWD is `/`. The explicit choice wins even if `src/.eyg` exists. |
| `eyg run --escape main.eyg` | Host files, environment, roles and Exec are available, subject to the chosen host role. |

**For agent launchers, always set `--workspace` and choose the role yourself.**
Discovery starts from the process directory. Running a script by path from
outside its project does not select its workspace. Pass generated code after
`-c` as a single argument. Keep launch flags and TUI controls in human hands.
`--escape` conflicts with `--workspace` and `--env-file`.

Try the [example](../../examples/workspace) from the repository root.

```sh
eyg run --workspace examples/workspace demo.eyg
# unset
eyg run --workspace examples/workspace --env-file .eyg/env/example.env demo.eyg
# demo-only
eyg run --workspace examples/workspace --env-file .eyg/env/example.env --role client demo.eyg
# API_KEY
eyg run --workspace examples/workspace --env-file .eyg/env/example.env --policy /.eyg/policies/client.eyg demo.eyg
# API_KEY
eyg tui --workspace examples/workspace --env-file .eyg/env/example.env
```

In the TUI, enter `/role`, press Enter, type `client` and press Enter.
Paste `perform Env("API_KEY")` and run it. Repeat with `user`. The footer
shows the role and workspace mode. Changing workspace roles clears the shell
draft, bindings, history and cached file imports.

- Absolute paths start at the workspace root. Relative paths in source files
  resolve from the source directory, including imports in roles and policies.
- Imports are independent of role gates. They can load source from anywhere
  in the selected tree, subject to the same filesystem boundary as `user`.
  Keep role dependencies under `.eyg` so file writes cannot change them.
- At every depth, `.git` is inaccessible and `.eyg` is read-only.
  Every `.eyg/env` subtree is hidden from file operations, even as `user`.
  The host can read one explicitly selected dotenv file at startup.
  Use `.eyg/env/<file>` relative to the workspace, or specify a host file
  outside it. Other relative env file paths start at the caller's directory.
  Values are literal, with no shell expansion. Keep real env files out of Git.
- Use ordinary directories and files. EYG rejects symlinks at every level,
  multiply linked files, special files, device changes and recursive deletion.
  Keep other processes from changing links or mounts while EYG runs.
  `Exec` is unavailable. Chat, provider management, publishing and signatory
  commands that depend on host credentials are unavailable.
- HTTP and HTTPS remain available. Workspace requests return redirects to the
  caller. Read the [security review](../../notes/cli-workspaces.md) before
  running untrusted code or granting access to data.

#### Example roles for agents

| Role | File effects | Fetch |
| --- | --- | --- |
| [worker](../../examples/workspace/.eyg/policies/worker.eyg) | Ordinary workspace files | HTTPS GET to `docs.example.com` or `search.example.com`, no custom headers, port or body |
| [researcher](../../examples/workspace/.eyg/policies/researcher.eyg) | Only `/plans` and its descendants | Any HTTP or HTTPS destination |
| `user` | All operations within workspace limits | Any HTTP or HTTPS destination |

Replace the example hosts with services you trust to receive project data.
Both example agent roles hide Env and deny standard input. A researcher
can import EYG modules outside `/plans`. To keep those modules private,
give the researcher a separate workspace with only shareable material.

```sh
eyg run --workspace examples/workspace --role worker -c 'perform ReadDirectory("/")'
eyg run --workspace examples/workspace --role researcher -c 'perform MakeDirectory("/plans")'
```

#### Policies and environment grants

A policy can be a record of pure gates, or a function from `{}` to that record.
EYG calls the function when you select the role or policy. It can perform
`Env` during initialization. The [client policy](../../examples/workspace/.eyg/policies/client.eyg)
captures a dummy key, shows its name to the program and substitutes the value
on one exact request. The example endpoint is a placeholder.

**Treat ordinary environment grants as disclosure to the workspace.**
A project can change its own policy. Only grant values you would let it read.
The workspace starts empty. To pass selected shell variables on every launch,
mirror the absolute workspace path under `$XDG_CONFIG_HOME/eyg/workspace`
(default `~/.config/eyg/workspace`). For `/home/sam/project`, create
`~/.config/eyg/workspace/home/sam/project/config.json` outside the workspace.
On macOS the fallback config directory is `~/Library/Application Support`.
On Windows, `C:\work\app` maps to `%APPDATA%\eyg\workspace\C\work\app\config.json`.

```json
{"allowEnv": ["LANG", "API_REGION"]}
```

Only the exact path receives these grants. A value supplied by `--env-file`
takes precedence. Revoke grants before reusing the directory for another checkout.

#### Host-managed credentials

Use `headerSecrets` in the same **host** config to let a workspace call
a specific endpoint without giving the project the raw credential.

```json
{
  "headerSecrets": [
    {"env": "API_KEY", "url": "https://api.example.com/example", "header": "x-api-key"}
  ]
}
```

The host looks up the named variable in the shell or explicit env file.
No separate `allowEnv` entry is needed. If present, the host provides
`Some("API_KEY")` to `user` and to policy initialization. A role can hide
this value. Any role allowed to make the matching request can still use the
grant by supplying the known placeholder. Only the host sees the raw value.

For the rule above, send a GET to the exact canonical HTTPS URL with a single
`x-api-key` header whose value is `API_KEY`. Other `X-` headers work the same
way. For `Authorization`, use `Bearer API_KEY`. The host builds the approved
request from its own configuration. Other requests receive no substitution.
The example's [fetch.eyg](../../examples/workspace/fetch.eyg) works as
`user` with this rule, without a project policy.

Grant only endpoints whose responses the workspace may read. A server that
echoes request headers could reveal the key. This feature does not restrict
other network access.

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
**Outside a workspace, the shell and agent start as `user` with your full operating system permissions.**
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
With `--policy <path>`, the file returns just the policy. Imports resolve
relative to that file, and the role name is the path exactly as typed.
You can choose a role in the structural shell without configuring a chat provider.
Both screens show the active role. In host mode, changing roles preserves the
draft, bindings and history. Functions you defined earlier use the active
policy when called. In [workspaces](#workspaces), switching roles clears shell state.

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
