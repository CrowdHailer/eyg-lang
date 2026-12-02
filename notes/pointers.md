---
name: Pointers
description: How terminals and boxes compare, and why a terminal keeps a box rather than its own root.
date: 2026-11-23
---

A terminal's history is its journal, a sequence of entries that is only appended to.
A file system root is an immutable DAG of blocks and a box is a pointer to a root, its events are where the pointer has been.

| Terminal | Box |
| --- | --- |
| journal entry | box event |
| fork a terminal | clone a box |
| terminal id | box id |

A named box is like a branch, a shared pointer that anyone can find by its name.
A box without a name is unnamed, only something that holds its id can reach it, as a terminal is only reached by its id.
Every terminal points at a box by id, whether that box has a name says if the terminal works on shared files or its own copy.

They move differently.
A terminal's journal only grows at its end, one process appends to it so it never conflicts.
A box's pointer moves to a merge of a change and its latest root, which can conflict and must type check.

Unnamed boxes record nothing about where they were cloned from, a terminal in one records the box events it started from.
Boxes and terminals are never deleted.

## Unnamed boxes or a file system reference

A terminal that does not share files could keep its own root, the latest root in its journal, instead of an unnamed box.
This was looked at and is not simpler, so terminals keep a box.

- Every terminal moves its files the same way, recorded then merged by its box. A terminal with its own root needs a second way in
  each place that reads or moves a terminal's files: starting a segment, settling its change, recovering, the files and artifacts
  of the web interface and the API.
- The box type checks each change before it moves. A terminal with its own root needs that check too.
- The box's process records a change in the same transaction as the terminal's output. Without a box the terminal would merge and record its own changes.

What an unnamed box costs is an event for each change and a process that stays running once it is used.
The processes are the real cost and every box and terminal has it: the registry never stops a process, stopping idle ones fixes both.

One difference is a choice rather than a cost. A fork of a terminal in an unnamed box shares the box, so the two merge their changes.
With their own roots they would diverge. If forks should diverge, fork into a clone of the box.

