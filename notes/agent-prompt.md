---
name: agent prompt
description: What makes a model write correct EYG, measured with packages/evals
date: 2027-01-01
---

The prompt in `packages/overlay/src/overlay/prompt.gleam` was changed one step at a time, each step was measured with one program for each task.

What helped:

- A complete reference: syntax, every builtin with its type and recipes for what is not there (`not`, `sort`, `modulo`, `range`, `split`). Models invent builtins when the list is not complete.
- A short list of things to check at the end of the prompt.
- Programs define `equal` and never use `!equal`. Models read `!equal(x, "")` as "not equal". This was the cause of most wrong answers, and saying that `!` is not a negation did not stop it.
- One line that imports all of the library. Models copied an example with only `list` and then used `string`.

What did not help or made it worse:

- Pairs of wrong and right code, the same rules without the wrong code were better for every model.
- Saying that there is no default branch, models then write `_ -> { ... }`. Show `| (_) -> { ... }`.
- Examples without code fences.
- `{"code": "..."}` as an example of the tool call, small models answer with this text.
- `[1, 2, ..[3, 4]]` as an example of a list, models write long lists with a spread for each item.

Changes to the language or library that would do more than a better prompt:

- Another sign for builtins, or names such as `!is_equal`.
- `_ -> { ... }` as the last branch, and a hint in the error for it, for capitals in names and for literals in a branch.
- `not`, `sort`, `modulo`, `range` and `split` in `@standard`, and the list first for every function.
- The guides use `!never(perform Abort(reason))` but the command line has no `Abort` effect, the agent can not run this.
