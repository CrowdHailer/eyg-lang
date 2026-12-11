---
name: EYG for Gleam users
description: What is different when you already know Gleam.
group: Start here
order: 25
---

# EYG for Gleam users

This page is a delta, not a tutorial. If you write Gleam, you already know
the shape of most of EYG: static types, expressions everywhere, immutable
data. Start with [first program](/guides/first-program) for the mechanics, then use
this page to unlearn the few things that differ.

## There is no official syntax

Gleam's surface syntax is the public interface. EYG's is the opposite: the
[IR](https://github.com/CrowdHailer/eyg-lang/tree/main/spec) is the stable
interface, stored as content-addressed JSON. The curly-brace text you type is
a convenience parsed into that IR — tools can target the IR directly without
parsing anything.

## Builtins are not modules

Gleam groups functions into modules (`list.map`). EYG marks runtime-provided
functionality with a bang:

```sh
eyg eval -c '!int_add(1, 2)'
```

Every builtin is catalogued in [builtins reference](/guides/builtins-reference).
User code lives in packages, imported by reference (`@package` or `#cid`),
resolved through the hub — see [file resolution](/guides/file-resolution).

## Effects replace capabilities and actors

Gleam separates process boundaries with actors and capabilities. EYG programs
declare what they need by performing effects:

```sh
eyg run -c 'perform StandardOut("hello\n")'
```

A program only runs where its effects exist. The CLI's effects are in
[cli effects reference](/guides/cli-effects-reference); a different runtime (browser,
game, server) offers a different set, and the same program text either runs
there or is rejected before it runs.

## Type inference is the same family

EYG infers types the way Gleam does — Hindley-Milner with levels — but
extends the effect row with every `perform`. You do not annotate; if the
types do not line up, [check](/guides/eyg-syntax-guide) tells you where.

## Packages are content-addressed

Publishing to the hub pins a module by CID: a release is immutable and a
reference `@pkg:version:cid` verifies against it. There is no version range
resolution at runtime — references resolve during checking, not execution.

## Where to go next

- [Syntax](/guides/eyg-syntax-guide) — the text form, in full.
- [Writing scripts](/guides/writing-scripts) — what EYG scripts look like in practice.
- [Embedding in Gleam](/guides/embedding-eyg-in-gleam-programs) — run EYG from your Gleam code.