---
name: tavily
description: Run web searches from EYG scripts against the Tavily API using Fetch.
updated: 2026-12-10
group: Integrations
order: 540
---

# Tavily

[Tavily](https://docs.tavily.com/) is a search API for agents and scripts.
EYG has no managed Tavily effect, so the API key is supplied by the script —
read it from the environment and keep it out of source code.

These examples run on the CLI: verify them with `eyg run -c '<code>'`.

## Search

```eyg
let key = match perform Env("TAVILY_API_KEY") {
  Some(key) -> { key }
  None({}) -> { !never(perform Abort("TAVILY_API_KEY is not set")) }
}

let body = "{\"query\": \"what is EYG\", \"max_results\": 3}"

let request = {
  method: POST({}),
  scheme: HTTPS({}),
  host: "api.tavily.com",
  port: None({}),
  path: "/search",
  query: None({}),
  headers: [
    {key: "content-type", value: "application/json"},
    {key: "authorization", value: !string_append("Bearer ", key)}
  ],
  body: !string_to_binary(body)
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
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

With a valid key the response is a JSON object with a `results` array; with
an invalid key the status is `401`.

For richer queries, extend the JSON body — Tavily accepts `query`,
`search_depth` (`"basic"` or `"advanced"`), `max_results`, and
`include_answer`. Build the body with
[json encoding](/guides/json) rather than string concatenation once the query is
dynamic.

## Where next

- [http fetch](http-fetch) — the request builder API (`http.post` and
  friends) that wraps `Fetch`.
- [json](/guides/json) — decoding the JSON response.