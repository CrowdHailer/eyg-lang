This function reports progress by performing an effect called `Note`:

```eyg
let work = (_) -> {
  let _ = perform Note("start")
  let total = !list_fold([1, 2, 3], 0, (item, total) -> {
    let _ = perform Note(!string_append("item ", !int_to_string(item)))
    !int_add(total, item)
  })
  let _ = perform Note("end")
  total
}
```

Copy `work` unchanged and run it with a handler for `Note` that collects the notes without writing them anywhere.
Return a record `{lines, value}` with the notes in the order they were performed and the value returned by `work`.
