---
name: agent prompt
description: What makes a model write correct EYG, measured with packages/evals
date: 2027-01-01
---

The prompt in `packages/overlay/src/overlay/prompt.gleam` was changed one step at a time. Each step was measured with one program for each task, so differences of a few tasks are noise.

One shot, tiers small, medium, function and api. The old prompt was not run on the 3 api tasks.

| Prompt | deepseek-v4.1-flash | gpt-oss:120b | gpt-oss:20b |
|---|---|---|---|
| the prompt before, `packages/evals/prompts/original.md` | 6/77 | 0/77 | 0/77 |
| complete reference and checks | 69/80 | | |
| with `equal` | 72/80 | | |
| with one import line | 72/80 | | |
| with `!never` and a check for renamed fields | 63/80 | 35/80 | 10/80 |

The last row was lower, so the check for renamed fields was removed. It showed the wrong code next to the right code. What is used now is the fourth row with `!never` added to the list of builtins, this exact text has not been measured. Compare it with and without the check in one run before changing it again.

With more than one attempt (`--how agentic`) deepseek-v4.1-flash solved 36 of 37 tasks in the tiers medium, large, agent and api, so a syntax error costs a turn and not the task. This was with the last row. Three of the large tasks were made harder afterwards, it then solved 12 of 14 attempts at the large tier.

What helped:

- A complete reference: syntax, every builtin with its type and recipes for what is not there (`not`, `sort`, `modulo`, `range`, `split`). Models invent builtins when the list is not complete.
- A short list of things to check at the end of the prompt.
- Programs define `equal` and never use `!equal`. Models read `!equal(x, "")` as "not equal". This was the cause of most wrong answers, and saying that `!` is not a negation did not stop it.
- One line that imports all of the library. Models copied an example with only `list` and then used `string`.

What did not help or made it worse:

- Pairs of wrong and right code. The same rules without the wrong code did slightly better each time it was tried.
- Saying that there is no default branch, models then write `_ -> { ... }`. Show `| (_) -> { ... }`.
- Examples without code fences.
- `{"code": "..."}` as an example of the tool call, small models answer with this text.
- `[1, 2, ..[3, 4]]` as an example of a list, models write long lists with a spread for each item.

Changes to the language or library that would probably do more than a better prompt, none of them are tried:

- Another sign for builtins, or names such as `!is_equal`.
- `_ -> { ... }` as the last branch, and a hint in the error for it, for capitals in names and for literals in a branch.
- `not`, `sort`, `modulo`, `range` and `split` in `@standard`, and the list first for every function.
- The guides use `!never(perform Abort(reason))` but the command line has no `Abort` effect, the agent can not run this.
