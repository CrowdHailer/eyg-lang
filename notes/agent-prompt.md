---
name: agent prompt
description: What makes a model write correct EYG, measured with packages/evals
date: 2027-01-02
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

Passes do not separate the later prompts, the cost of a solved task does. On the small tier deepseek-v4.1-flash passes 42 to 47 of 48 with all of the later prompts, while the output for a solved task went from 3700 tokens to 1400 to 1800. The prompt got longer at the same time, so read and written tokens together stayed between 6000 and 7600.

- The rows two to four can not be told apart by loops, output or tokens.
- The last row costs 1.12 (1.01 to 1.26) of the tokens of the fourth, so the check for renamed fields was removed. It showed the wrong code next to the right code. What is used now is the fourth row with `!never` added to the list of builtins, this exact text has not been measured.

With more than one loop, from 136 attempts that were all made with the last row:

| Model | Tiers | Solved | Loops | Output | Tokens |
|---|---|---|---|---|---|
| deepseek-v4.1-flash | medium, large, agent, api | 36/37 | 4.6 | 10500 | 87000 |
| deepseek-v4.1-flash | large, harder version | 12/14 | 10.8 | 58400 | 445000 |
| glm-5.4 | large, agent, api | 9/11 | 10.0 | 69000 | 421000 |
| gpt-oss:120b | medium, large, agent, api | 14/37 | 12.5 | 25100 | 259000 |

- The first instructions did not say that the last program has to be the answer. With this added the same 37 tasks took 0.77 (0.58 to 1.03) of the tokens, so one attempt for each of 37 tasks is not enough to show a difference of a quarter. Use `--samples 3`.
- About 90% of the tokens are read and not written. One loop is 19000 tokens for deepseek-v4.1-flash in the first row, a line of 100 tokens in the prompt is 500 to 600 tokens for each task. A line pays for itself when it saves one loop in about 35 tasks.
- Loops with a syntax or type error are 11% of the tokens of deepseek-v4.1-flash in the first row and 65% for gpt-oss:120b.
- gpt-oss:120b spends 23% on `_ ->` or a literal as a branch. The error now says what to write, see [error messages](./error-messages.md).

The exact text that is used now, with more than one loop on the 32 tasks of the tiers medium, function and api, one attempt each and the old error messages:

| Prompt | Model | Solved | Loops | Tokens |
|---|---|---|---|---|
| used now, 14.9 KB | deepseek-v4.1-flash | 32/32 | 2.84 | 37500 |
| used now and more examples | deepseek-v4.1-flash | 32/32 | 3.19 | 44600 |
| `short.md`, 1.2 KB | deepseek-v4.1-flash | 10/32 | 75 | 541000 |
| `original.md`, 1.1 KB | deepseek-v4.1-flash | 7/32 | 169 | 649000 |
| used now | gpt-oss:120b | 18/31 | 6.22 | 97500 |
| `original.md` | gpt-oss:120b | 2/32 | 76 | 555000 |

- More examples cost 1.13 (0.97 to 1.33) of the tokens, so they were not added.
- A long prompt is cheap. It is read in every loop, and still a solved task costs a fourteenth of the tokens with the short prompt.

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
- `_ -> { ... }` as the last branch, and a body without braces. Both are common and have only one meaning.
- `not`, `sort`, `modulo`, `range` and `split` in `@standard`, and the list first for every function.
- The guides use `!never(perform Abort(reason))` but the command line has no `Abort` effect, the agent can not run this.
