---
name: File resolution
description: How EYG resolves imports and filesystem paths in CLI programs.
group: Language
order: 100
---

# File Resolution

EYG uses two different directories when a program runs in the CLI.

**Source Directory** is the directory containing the file where the current
source expression was written.

**Current Working Directory (CWD)** is the directory where the `eyg` process was started.

## Relative paths

All filesystem effects and import statements with relative paths are resolved from the source directory.
The relative path is resolved from the source directory of the file containing the import or effect expression.

```eyg
// app/entry.eyg
let helper = import "helper.eyg"
let also_helper = import "./helper.eyg"
let nested = import "lib/nested.eyg"
```

All three paths are resolved from `app/`, no matter where the user runs
`eyg` from.

This behaviour is so imports and effects have matching behaviour.

**Only modules on the file system have a source directory, all imports and relative file system operations fail for published modules.**

## Modules are pure

Importing a module evaluates it without effects.
A module that performs an effect at the top level fails with `unhandled effect` at the import.
Export a function that performs the effect instead, e.g. `{read: (_) -> { perform ReadFile(...) }}`.

## Current working directory

For many applications, CLI tools in particular, relative paths should be resolved relative to the invocation directory.
Use the `CWD` effect to find the current working directory:

```eyg
let cwd = match perform CWD({}) {
  Ok(cwd) -> { cwd }
  Error(_) -> { !never(perform Abort("cannot read the current directory")) }
}
let path = !string_append(cwd, "/config.json")

match perform ReadFile({path, offset: 0, limit: 1000000}) {
  Ok(bytes) -> { bytes }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

This reads `config.json` relative to the current working directory.

## Where next

- [syntax](/guides/eyg-syntax-guide) — package references and named packages.
- [CLI effects reference](/guides/cli-effects-reference) — `CWD`, `ReadFile` and the
  path resolution rules for file effects.
