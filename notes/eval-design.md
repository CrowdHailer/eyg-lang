---
name: eval design
description: What was learnt from writing nine eval architectures on three SDKs
date: 2027-01-01
---

All nine architectures in `packages/evals` gave the same verdict for the same programs, so pick one for convenience.

- Gleam with `loam/sandbox` is the default. It is the fastest, counts interpreter steps, and a recorded completion makes a change to grading free.
- Python over `eyg rpc` has the same steps and is best for mock servers and expected values, because libraries such as OpenAPI validators are there.
- EYG alone works but each program is a new process and there is no count of steps, only a limit in seconds. Use it to grade small expressions.

Things that made results wrong before they were noticed:

- Expected values must come from another language. Answers from EYG hide mistakes in the language and libraries.
- Small inputs invite a model to work out the answer and write it in the program, so there is a `hardcoded` verdict and a tier with hidden inputs. One model passed an interpreter task by translating the only program it was shown.
- A task has to say the shape of the result, a task that can be read in two ways looks like a failure of the model.
- Two mock servers written from one API document differed in four places. The test that compares them found these, not the models.
- An agent checks its work after it has the answer. Say which program is the answer, or have a tool to submit it as `python/mcp_server.py` does, otherwise a check is graded.
- A mock server that is stricter than HTTP fails programs that would work, for example with the query in the path.
- Several nested handlers can not each return a function of the same state, a resumed program would run outside of the handlers within it. Use one `State` effect for all of them, see `eyg/simulate.eyg`.
- Providers limit concurrent requests. Use one process for all models and retry, otherwise failures of the provider look like failures of the model.
