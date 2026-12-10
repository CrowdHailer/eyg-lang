---
name: vimeo
description: Call the Vimeo API from EYG programs running in the eyg.run web workspace.
updated: 2026-12-10
group: Integrations
order: 550
---

# Vimeo

The `Vimeo` effect calls the [Vimeo API](https://developer.vimeo.com/api)
with the OAuth token managed for you: the first use performs a
[spotless](https://hex.pm/packages/spotless) flow and the request is
rewritten to `api.vimeo.com` with the bearer token attached. You never see
or handle the token.

**Runtime:** this effect exists in the eyg.run web workspace. It is *not*
implemented by the CLI — from a script on your computer, call the API with
`Fetch` and your own token instead (see
[CLI effects reference](/guides/cli-effects-reference), "Authenticated services").

## Operations

An operation is a record `{method, path, query, headers, body}`:

| Field | Type | Notes |
|---|---|---|
| `method` | `GET({})`, `POST({})`, `PATCH({})`, `DELETE({})` | HTTP verb |
| `path` | `String` | API path, e.g. `/me/videos` |
| `query` | `None({})` or a query record | Optional |
| `headers` | `List({key, value})` | Usually empty; auth is automatic |
| `body` | `Binary` | `!string_to_binary("")` when there is no body |

The effect returns `Ok({status, headers, body}) | Error(reason)`; `body` is
a `Binary` (JSON text — decode it with the `@json` package or leave it as
text).

## Example

List the videos of the authenticated user:

```eyg
let get_user_videos = (_) -> {
  let operation = {
    method: GET({}),
    path: "/me/videos",
    query: None({}),
    headers: [],
    body: !string_to_binary("")
  }
  perform Vimeo(operation)
}
```

Fetch one video by id:

```eyg
let get_video_details = (video_id) -> {
  let operation = {
    method: GET({}),
    path: !string_append("/videos/", video_id),
    query: None({}),
    headers: [],
    body: !string_to_binary("")
  }
  match perform Vimeo(operation) {
    Ok({body: body}) -> {
      match !string_from_binary(body) {
        Ok(text) -> { text }
        Error(_) -> { "bad body" }
      }
    }
    Error(_) -> { "bad request" }
  }
}
```

## Where next

- [github](/guides/github) and [dnsimple](/guides/dnsimple) — the other spotless services.
- [http fetch](http-fetch) — building requests for services without an
  effect.
- [json](/guides/json) — decoding the JSON responses.