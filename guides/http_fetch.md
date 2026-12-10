---
name: http fetch
description: Create and dispatch HTTP requests.
updated: 2026-12-10
group: Effects
order: 260
---

# Fetch resources via HTTP

HTTP functionality is built into the standard package.
The package separates building requests from sending them to a server.
A client should create pure functions for building requests for each server operation.
All the builder functions create requests that use https.

## Example 1: fetching a page

```eyg
let http = @standard.http
let result = @standard.result

let get_page = (path) -> {
  let request = http.get("bbc.co.uk")
  http.path(request, path)
}

// used to fetch the homepage
let response = result.expect(http.send(get_page("/")), "failed to fetch from BBC")
```

Example 2. Posting JSON to an example API.
NOTE http.send expects the body to be a binary, as JSON is a string it needs converting.

## Example 2
```eyg
let http = @standard.http
let string = @standard.string
let result = @standard.result

let post_to_example = (path, body) -> {
  let request = http.post("example.com")
  let request = http.path(request, path)
  let request = http.header(request, "content-type", "application/json")
  let request = http.body(request, string.to_binary(body))
  request
}

let response = result.expect(http.send(post_to_example("/comment", "EYG is great!")), "failed to submit comment")
```

## Where next

- [CLI effects reference](/guides/cli-effects-reference) — `Fetch` is the runtime
effect `http.send` builds on; this page documents the package API.
- [locate me](/guides/locate-me) — a worked example decoding a JSON response.
