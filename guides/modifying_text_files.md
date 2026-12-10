---
name: modifying text files
description: How to write, append to, and patch file contents using the edit module.
group: Effects
order: 240
---

The guide describes modifying plain text files using the `edit` module.

This basic functions can be built on to provide tools to update markdown todo's, replace markdown sections or other semantic edits to textual files.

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

Find and replace all occurances of a string within a file.

```eyg
let edit = import "../eyg_packages/edit/index.eyg"

match edit.patch({path: "./config.json", find: "\"debug\": false", replace: "\"debug\": true"}) {
  Ok(_) -> { perform StandardOut("config updated\n") }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

## Grep file content

Return the lines of a file which contain at least one of the provided patterns.

```eyg
let edit = import "../../eyg_packages/edit/index.eyg"
let fs = import "../../eyg_packages/fs/index.eyg"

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

Use the `append_line` function for appending whole lines.

```eyg
let edit = import "../eyg_packages/edit/index.eyg"

let _ = edit.append_line({path: "./log.txt", text: "step one complete"})
let _ = edit.append_line({path: "./log.txt", text: "step two complete"})
```

## Composing edits

Because `write_text`, `append_text`, and `patch` are ordinary functions they compose freely.
The example below reads a list of source files, patches a version string in each one, and records what was changed.

```eyg
let fs   = import "../eyg_packages/fs/index.eyg"
let edit = import "../eyg_packages/edit/index.eyg"
let {list} = @standard

let files = fs.list_files({root: ".", ignore: [".git"]})
let source_files = list.filter((path) -> { string.ends_with(path, ".gleam") }, files)

list.each((path) -> {
  match edit.patch({path, find: "version = \"1.0\"", replace: "version = \"2.0\""}) {
    Ok(_) -> { perform StandardOut(!string_append("patched: ", path)) }
    Error(_) -> { perform StandardOut(!string_append("skipped: ", path)) }
  }
}, source_files)
```
