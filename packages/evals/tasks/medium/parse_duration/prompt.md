Write a parser for durations such as `1h30m15s`. The units are `h`, `m` and `s`, each is optional but at least one is needed, they must be in that order and each has a whole number before it.
Return a list with the result for `1h30m15s`, `45m`, `2h5s`, `90`, `5m1h` and the empty string, in that order. Each result is `Ok(seconds)` or `Error({})`.
