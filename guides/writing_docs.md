---
name: Writing documentation
description: How EYG guides are structured, written, and kept honest.
group: Tooling
order: 320
---

# Writing documentation

EYG docs aim for *concise skeletons with honest content*: every page has one
job, every heading earns its place, and every example is real.

## Frontmatter

Every guide starts with frontmatter (required: `name`, `description`):

```
---
name: Writing documentation
description: One sentence, what the reader can do after reading.
group: Start here | Language | Effects | Tooling | Embedding | Integrations
order: 10-999 (reading order within a group; unlisted reads last)
slug: optional; derived from name when absent
---
```

## Structure

- **One job per page.** A guide that starts explaining a second topic belongs
  in its own page, linked from the first.
- **Headings are the skeleton.** A reader skimming headings should get the
  page's argument. If a section has no heading it is probably too small; if a
  heading has no content it is probably too big.
- **Short paragraphs, no filler.** Prefer trimming and linking over adding
  prose. Do not restate what adjacent guides already say.
- **Examples before explanation** where the example is short. Examples must be
  real EYG: pure examples run under `eyg eval -c '<code>'`; examples that
  perform effects run under `eyg run -c '<code>'` (and say so). Never
  pseudo-code. Note that `eyg check` does not accept top-level `perform
  Abort` — the runtime handles `Abort` outside the checked effect context.

## Voice

Plain, precise, second person. No marketing voice. State rules as rules
("http.send expects a binary"), not aspirations.

## Exercise-first guides

Learning guides (`Start here`, `Language`) follow the exercise-first
pattern (the praxis decision note records the verdict and the
preconditions for full praxis-style lessons):

1. **Show, then ask.** A short verified example, then an exercise that
   asks the reader to predict and verify the result.
2. **Answers next.** Each exercise carries its answer immediately below;
   no hidden answers, no separate answer key.
3. **Runnable feedback.** Where a set of exercises exists, offer an `aok`
   test file the reader can run (`eyg run exercise.eyg`) to check every
   answer. Keep it in the page and verify it like any other example.
4. **Verify every snippet.** Exercise answers are examples too: run them
   (`eval -c` when pure, `run -c` when they perform effects) before
   publishing. Quote real error messages — never paraphrase them.

## Reference pages

Reference pages (`builtins_reference`, `cli_effects_reference`) follow one
template. Every entry documents, in this order:

1. **Name** — the builtin or effect label.
2. **Signature** — argument and result types in EYG notation.
3. **Behaviour** — what it does, in one or two sentences.
4. **Failure modes** — how it fails: an `Error(reason)` result, an unrepresentable
   integer, an unhandled effect. Fallible builtins return
   `Ok(value) | Error(reason)`; say what `reason` is.
5. **Example** — a runnable snippet where the behaviour is not obvious from
   the signature.

## Keeping docs fresh

- Guide pages show a "Last updated" date derived from git history (the last
  commit touching the file). Never write an `updated:` frontmatter date: a
  hand-kept stamp goes stale and misleads readers about the project, not just
  the page. Review cadence is a team obligation, not a field in the file.
- Cross-link: every guide links to the guides a reader would visit next, so no
  two guides are more than two clicks apart.

## Where next

- [error index](/guides/error-index) — the corpus that keeps error messages honest.
- [syntax](/guides/eyg-syntax-guide) — the language the examples are written in.
