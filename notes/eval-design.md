---
name: eval design
description: What was learnt from writing nine eval architectures on three SDKs
date: 2027-01-02
---

The graders in Gleam, Python and EYG were compared on programs written by models. Gleam and Python agreed on 264 of 267, the other three return the right value and have a type error, which only Gleam reports as `unchecked`. Gleam and EYG agreed on all 48 that were compared. Pick one for convenience. The agent, recordings and MCP are ways to get programs and use the same graders.

- Gleam with `loam/sandbox` is the default. It is the fastest, counts interpreter steps, and a recorded completion makes a change to grading free.
- Python over `eyg rpc` has the same steps and is best for mock servers and expected values, because libraries such as OpenAPI validators are there.
- EYG alone works but each program is a new process and there is no count of steps, only a limit in seconds. Files for a world are written in the program, which has to fit in one argument of a command. Use it to grade small expressions.

Things that made results wrong before they were noticed:

- Expected values must come from another language. Answers from EYG hide mistakes in the language and libraries.
- Small inputs invite a model to work out the answer and write it in the program, so there is a `hardcoded` verdict and a tier with hidden inputs. One model passed an interpreter task by translating the only program it was shown.
- A task has to say the shape of the result, a task that can be read in two ways looks like a failure of the model.
- Two mock servers written from one API document differed in four places. The test that compares them found these, not the models.
- An agent checks its work after it has the answer. Say which program is the answer, or have a tool to submit it as `python/mcp_server.py` does, otherwise a check is graded.
- A mock server that is stricter than HTTP fails programs that would work, for example with the query in the path.
- Several nested handlers can not each return a function of the same state, a resumed program would run outside of the handlers within it. Use one `State` effect for all of them, see `eyg/simulate.eyg`.
- One program for each task is not enough to choose between two good prompts. Two runs of 80 tasks differ by several tasks with no change. Give both prompts to one run with `--samples`, the attempts are then mixed and a change at the provider affects both.
- "Every task passes in one shot" can not be used to choose a prompt. In four runs of deepseek-v4.1-flash, with small changes to the prompt between them, each of the 80 tasks outside the large tier passed at least once, and no run passed more than 72. The failures are in different tasks each time. 274 of 318 programs passed, and a run of 80 has even odds to pass completely only when 99.1% of programs do. Use the cost of a solved task with loops.
- A second run with the same prompt replays the recordings of the first and is not new evidence.
- Providers limit concurrent requests. Use one process for all models and retry, otherwise failures of the provider look like failures of the model.
