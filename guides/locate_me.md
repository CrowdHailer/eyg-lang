---
name: locate me
description: Get the requester's approximate location from their IP address.
updated: 2026-12-10
group: Effects
order: 250
---

# Locate me

Some queries are location-specific ("what is the weather tomorrow?").
The [ipinfo.io](https://ipinfo.io/developers) service resolves the
requester's public IP address to a city, region, country and coordinates.
No API key is required for basic usage (limited to 1000 requests/day).

Requests are built with the standard package's HTTP API and the response
is decoded with `@json`. The example below type checks with `eyg check`;
run it with `eyg run` (it performs an HTTP fetch).

## Getting the location

```eyg
let http = @standard.http
let string = @standard.string
let {parse: parse, decode: decode} = @json

let get_location = (_) -> {
  let request = http.path(http.get("ipinfo.io"), "/json")
  match http.send(request) {
    Ok({body: body}) -> {
      match string.from_binary(body) {
        Ok(json_string) -> {
          let decoder = decode.object((decoded) -> {
            let city = decode.field("city", decode.string, decoded)
            let region = decode.field("region", decode.string, decoded)
            let country = decode.field("country", decode.string, decoded)
            let ip = decode.field("ip", decode.string, decoded)
            let loc = decode.field("loc", decode.string, decoded)
            {city: city, region: region, country: country, ip: ip, loc: loc}
          })
          parse(json_string, decoder)
        }
        Error(_) -> { Error("failed to read response body") }
      }
    }
    Error(err) -> { Error("failed to fetch location") }
  }
}
```

`get_location` returns `Ok({city, region, country, ip, loc}) | Error(reason)`:

- `city` — the city name.
- `region` — the region/state/province.
- `country` — the country code (e.g. `"US"`, `"GB"`).
- `ip` — the public IP address.
- `loc` — latitude and longitude as `"lat,lon"`.

## Using the city

```eyg
let get_city = (_) -> {
  match get_location({}) {
    Ok(location) -> { location.city }
    Error(_) -> { "Unknown" }
  }
}
```

`get_city` returns the city name, or `"Unknown"` when the lookup fails.
Feed the city into a weather request or any other location-aware step.

## Response format

The `/json` endpoint returns:

```json
{
  "ip": "123.45.67.89",
  "city": "San Francisco",
  "region": "California",
  "country": "US",
  "loc": "37.7749,-122.4194",
  "postal": "94102",
  "timezone": "America/Los_Angeles"
}
```

Only the fields listed above are decoded; unknown fields are ignored.

## Where next

- [http fetch](http-fetch) — the request builder API used above.
- [json](/guides/json) — decoding JSON responses in detail.