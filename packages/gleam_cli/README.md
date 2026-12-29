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

Run `eyg shell` to start the line-based REPL. `eyg` is shorthand for `eyg shell`.
To load a shell configuration, run `eyg shell entry.eyg`.

Lines beginning with `/` are shell commands rather than EYG source:

| Command | Description |
|---|---|
| `/help` | show the available commands |
| `/scope` | list the variables in scope and their values |
| `/type <expr>`, `/t <expr>` | infer and show the type of an expression |


### TUI

`eyg tui` opens the structural shell directly, skipping `.overlay.eyg` and the provider picker.
Use `/chat` to switch to the agent and `/shell` to switch back.

`eyg chat` starts a chat with the agent.
If a project has `.overlay.eyg`, press **y** only if you trust it to run with your full user permissions.
The configuration runs before the agent policy applies. Any other key skips it.
No project file is required. Without a trusted project file the TUI uses your preferred model,
or opens the provider picker. Press Esc for local Ollama or to run `/connect`.
The default policy then permits project reads. The shell runs your own code outside the agent policy.

The TUI uses the terminal's alternate screen. Scroll through the conversation with the mouse wheel
or Page Up and Page Down. Press End to jump back to the latest message.
The draft stays visible, and quitting restores the shell screen.
The TUI keeps conversations in memory only. Provider services may have their own retention policies.

Enter sends a message, a message sent while the agent is working steers it.
Tab sends a follow up, it waits until the agent would otherwise stop.
Esc stops the agent and Ctrl+R asks again for a reply that failed.

Press `/` for commands.

| Command    | Description |
|------------|-------------|
| `/overlay` | chat with the agent |
| `/chat`    | the same as `/overlay` |
| `/shell`   | write and run EYG in the structural shell |
| `/connect` | choose a provider, enter a masked API key and switch to it, clearing chat |
| `/provider` | choose a provider and clear conversation history |
| `/model` | discover models or enter an exact model ID, keeping history |
| `/check` | check access to the model list without a completion |
| `/policy` | select read-only, project-write or the trusted project's custom policy |
| `/clear` | cancel the turn, forget chat messages and reset usage |
| `/quit`    | leave the TUI, the same as Ctrl+Q |

Type the start of a command and Enter, or choose it with the arrow keys.
In a message, `/` is only a command when the message is empty.
In the shell, `/` is a command while navigating code.

Switch settings when idle. Press Esc to discard a failed turn first.
To grant project writes or restore custom gates, choose `allow` on the confirmation screen.
Built-in policies exclude hidden paths, links, network requests, external programs and environment access.
Project-write allows writing and appending files. Both profiles still permit standard output and time effects.
Treat the gates as guardrails. They cannot isolate untrusted projects or prevent concurrent filesystem changes.

### Provider profiles

Run `eyg chat` in any directory. Choose `local` for Ollama on port 11434.
For a hosted provider use `/connect`, choose `ollama`, `mistral`, `openai` or a named provider,
then paste the key and press Enter. Use `/model` to select a model with tool support.
The picker shows capabilities when advertised. `/check` tests list access only.

The optional user file `~/.config/eyg/eyg.json` sets a default model with a `provider/model` identifier.
A model chosen in the TUI lasts for that session.
Use a separate provider ID for each OpenAI-compatible endpoint.
Only use a key intended for that endpoint. Use HTTPS for remote endpoints.

```json
{
  "model": "ollama/glm-5.4:cloud",
  "providers": {
    "local": { "model": "llama3.2" },
    "acme": {
      "settings": { "baseURL": "https://llm.example.org/v1" },
      "model": "example-model"
    }
  },
  "limits": { "contextTokens": 500000 },
  "replayThinking": true
}
```

Following [OpenCode's provider setup](https://opencode.ai/docs/providers/), credentials live separately.
EYG writes API keys as plaintext to `~/.local/share/eyg/auth.json` with mode `0600`.
The file maps each provider ID to an object with `type` set to `api` and a `key` string.
The paths above are Linux defaults. EYG uses the OS configuration and data directories.
It does not read OpenCode credentials or write keys to the project.
A trusted `.overlay.eyg` can supply its own initial provider and custom policy.

### Session limits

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
