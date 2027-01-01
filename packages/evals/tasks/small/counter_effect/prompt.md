This function gets identifiers by performing an effect called `Fresh`, which replies with an integer:

```eyg
let work = (_) -> {
  let a = perform Fresh({})
  let b = perform Fresh({})
  let c = perform Fresh({})
  [a, b, c]
}
```

Copy `work` unchanged and run it with a handler for `Fresh` that replies with 100 first and one more each time after that.
Return a record `{ids, next}` with the list returned by `work` and the integer that the next `Fresh` would have replied with.
