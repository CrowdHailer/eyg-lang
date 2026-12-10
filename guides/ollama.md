---
name: ollama
description: Talk to a locally running Ollama instance from EYG scripts using Fetch.
updated: 2026-12-10
group: Integrations
order: 530
---

# Ollama

[Ollama](https://docs.ollama.com/) serves language models over a local HTTP
API; the default address is `http://localhost:11434`. EYG calls it with the
`Fetch` effect — there is no managed Ollama effect.

These snippets assume an Ollama instance is running locally. Start one with
`ollama serve`, then verify with `eyg run -c '<code>'`.

## Check the server

The version endpoint is the cheapest health check:

```eyg
let request = {
  method: GET({}),
  scheme: HTTP({}),
  host: "localhost",
  port: Some(11434),
  path: "/api/version",
  query: None({}),
  headers: [],
  body: !string_to_binary("")
}

match perform Fetch(request) {
  Ok({status, body}) -> {
    let text = match !string_from_binary(body) {
      Ok(text) -> { text }
      Error(_) -> { !never(perform Abort("response is not utf-8")) }
    }
    let _ = perform StandardOut(
      !string_append(!string_append("status ", !int_to_string(status)), "\n")
    )
    text
  }
  // No server listening? Fetch fails with a network error; check the
  // address and port, or start Ollama with `ollama serve`.
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

A running server answers `200` with JSON like `{"version":"0.1.29"}`.

## List models

`GET /api/tags` returns the models pulled on the machine:

```eyg
let request = {
  method: GET({}),
  scheme: HTTP({}),
  host: "localhost",
  port: Some(11434),
  path: "/api/tags",
  query: None({}),
  headers: [],
  body: !string_to_binary("")
}
perform Fetch(request)
```

Decode the response with the [json package](/guides/json); the API documentation
lists the remaining endpoints (`/api/generate`, `/api/chat`, `/api/pull`).

## Where next

- [http fetch](http-fetch) — the request builder API that wraps `Fetch`.
- [json](/guides/json) — decoding the JSON responses.