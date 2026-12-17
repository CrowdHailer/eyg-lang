---
name: streaming-with-httpc
description: The cloud streams responses with a fork of gleam_httpc until streaming is released
date: 2026-12-23
---

The cloud reads llm completions as they arrive with `gleam_httpc` from the `main` branch of
[adkelley/httpc](https://github.com/adkelley/httpc), which exposes httpc's `{stream, {self, once}}`.
An issue is open for the branch, use the released `gleam_httpc` once it has streaming.

`cloud/system/stream` covers what the branch does not:

- httpc only streams an OK response, any other arrives as one message that the branch's stream messages do not match.
- httpc's handler outlives the process reading the response, the request is cancelled when the reader stops.

httpc's timeout is for the whole response, the reader times out when a part does not arrive in time.
