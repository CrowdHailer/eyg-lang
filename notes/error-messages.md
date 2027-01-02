---
name: error messages
description: What makes an error message useful to a model, and how it changes the prompt that is needed
date: 2027-01-02
---

Old and new messages were compared from the same first program, 32 tasks with one attempt each. Numbers are tokens for a solved task, with the 95% interval of new divided by old.

| Model | Prompt | Solved | Tokens | New / old |
|---|---|---|---|---|
| deepseek-v4.1-flash | original 1.1 KB | 7 to 14 | 649000 to 280000 | 0.43 (0.19 to 0.74) |
| deepseek-v4.1-flash | short 1.2 KB | 10 to 26 | 541000 to 157000 | 0.29 (0.14 to 0.48) |
| deepseek-v4.1-flash | used now 14.9 KB | 32 to 32 | 37500 to 37100 | 0.99 (0.76 to 1.25) |
| gpt-oss:120b | original | 2 to 1 | 555000 to 737000 | 1.33 (0.47 to 4.1) |
| gpt-oss:120b | short | 2 to 2 | 464000 to 331000 | 0.71 (0.44 to 1.19) |
| gpt-oss:120b | used now | 18 to 20 | 97500 to 50300 | 0.52 (0.37 to 0.71) |

- Better errors replace part of the prompt for a model that tries until it has an answer. Without the long prompt a task costs deepseek-v4.1-flash 14.4 times more with the old messages and 4.2 times more with the new ones. gpt-oss:120b stops after one to three programs when the prompt is short, so messages can not teach it.
- They do not replace all of it. Do not remove rules from the prompt because there is an error for them.

What to do when a message is changed:

- Write the code that has to be there, with the names of the program. Only removing "view the syntax guide" and naming the rule made no difference, 0.96 (0.55 to 1.65) in the repair eval.
- Point to the smallest wrong part. "a branch uses the value as another type" without the types and place was followed by the same message 14 of 25 times.
- Report more than the first mistake. The parser corrects a mistake and goes on until one it can not correct, so a wrong correction hides or invents the next mistakes. A rule has no edit when there is more than one way to read the program.
- Types written as `[Ok: {} | Error: String]` are copied as `Ok: {}` into programs, when the prompt does not show `Ok({})` as well.

Running the corrected program in place of showing the error was tried and removed. Of 343 programs that the rules were not written from, 221 could be corrected and 13 of these passed the task.

These runs used the first version of the messages. Changes after it were checked on recorded programs and in a part of the repair eval. Attempts that did not finish at a usage limit are the long ones, so a build that was cut off looks better than it is.
