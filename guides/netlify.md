---
name: netlify
description: Call the Netlify API from EYG scripts using Fetch.
updated: 2026-12-10
group: Integrations
order: 520
---

# Netlify

The [Netlify API](https://docs.netlify.com/api/) is called with the `Fetch`
effect and a personal access token. EYG has no managed Netlify effect, so
the token is supplied by the script — read it from the environment and keep
it out of source code.

These examples run on the CLI: verify them with `eyg run -c '<code>'`.

## List sites

```eyg
let token = match perform Env("NETLIFY_AUTH_TOKEN") {
  Some(token) -> { token }
  None({}) -> { !never(perform Abort("NETLIFY_AUTH_TOKEN is not set")) }
}

let request = {
  method: GET({}),
  scheme: HTTPS({}),
  host: "api.netlify.com",
  port: None({}),
  path: "/api/v1/sites",
  query: None({}),
  headers: [{key: "authorization", value: !string_append("Bearer ", token)}],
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
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

With a valid token the response body is a JSON array of site objects; with
an invalid one the status is `401`.

## Where next

- [http fetch](http-fetch) — the request builder API (`http.get` and
  friends) that wraps `Fetch`.
- [locate me](/guides/locate-me) — a worked example decoding a JSON response.
- [json](/guides/json) — decoding JSON responses.