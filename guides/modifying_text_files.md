---
name: modifying text files
description: How to write, append to, and patch file contents using the edit module.
updated: 2026-12-10
group: Effects
order: 240
---

# Modifying text files

This guide modifies plain text files using the `edit` module
([`eyg_packages/edit`](https://github.com/CrowdHailer/eyg-lang/tree/main/eyg_packages/edit)).
These basic functions can be built on to provide tools to update markdown
todo's, replace markdown sections or other semantic edits to textual files.

The examples import `../eyg_packages/...`. Relative imports resolve from the
directory of the source expression, so run these snippets from a directory one
level below the repository root (for example `packages/`), or replace the
paths with hub references. See [file resolution](/guides/file-resolution).

## Write text

Write the complete contents of a file

```eyg
let edit = import "../eyg_packages/edit/index.eyg"

match edit.write_text({path: "./notes.txt", text: "first draft\n"}) {
  Ok(_) -> { perform StandardOut("written\n") }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

## Patch a file

Find and replace all occurrences of a string within a file.

```eyg
let edit = import "../eyg_packages/edit/index.eyg"

match edit.patch({path: "./config.json", find: "\"debug\": false", replace: "\"debug\": true"}) {
  Ok(_) -> { perform StandardOut("config updated\n") }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

## Grep file content

Return `[{content, line}]` for the lines of a file which contain at least one
of the provided patterns.

```eyg
let edit = import "../eyg_packages/edit/index.eyg"
let fs = import "../eyg_packages/fs/index.eyg"

let text = match fs.read("README.md") {
  Ok(text) -> {
    match !string_from_binary(text) {
      Ok(text) -> { text }
      Error(_) -> { todo }
    }
  }
  Error(_) -> { todo }
}
edit.grep({text, patterns: ["example"]})
```

## Append text to a file

Add text to the end of an existing file.
If the file does not exist it is created.

```eyg
let edit = import "../eyg_packages/edit/index.eyg"

let _ = edit.append_text({path: "./log.txt", text: "ping"})
let _ = edit.append_text({path: "./log.txt", text: "ping"})
```

Use `append_line` for appending whole lines; note the field is `line`, not
`text`.

```eyg
let edit = import "../eyg_packages/edit/index.eyg"

let _ = edit.append_line({path: "./log.txt", line: "step one complete"})
let _ = edit.append_line({path: "./log.txt", line: "step two complete"})
```

## Composing edits

Because `write_text`, `append_text`, and `patch` are ordinary functions they
compose freely. The example below walks a source tree, patches a version
string in each `.gleam` file, and records what was changed.

```eyg
let fs   = import "../eyg_packages/fs/index.eyg"
let edit = import "../eyg_packages/edit/index.eyg"
let {list, string} = @standard

let files = fs.list_files({root: ".", ignore: [".git"]})
let source_files = list.filter((path) -> { string.ends_with(path, ".gleam") })(files)

let _ = list.fold(source_files, {}, (path, _) -> {
  match edit.patch({path, find: "version = \"1.0\"", replace: "version = \"2.0\""}) {
    Ok(_) -> { perform StandardOut(!string_append("patched: ", path)) }
    Error(_) -> { perform StandardOut(!string_append("skipped: ", path)) }
  }
})
```

`list.filter` is partial: `list.filter(predicate)(list)`. There is no `each`
helper — fold with a discarded accumulator for side effects (see
[builtins reference](/guides/builtins-reference), "Common idioms").

## Where next

- [explore the file system](/guides/explore-the-file-system) — the `fs` module used above.
- [file resolution](/guides/file-resolution) — how import and file paths resolve.