---
name: file resolution design rationale
description: Design rationale and future directions for import/path resolution, moved out of guides/file_resolution.md.
date: 2026-12-10
---

## Rational

Auto resolution of relative imports is a hidden side-effect.
It relies on the location of the caller in a file system without that being reflected in the type system.

EYG always favours explicitness.
Making the `CWD` effect explicit forces a program to disclose it if it relies on the concept of a location in the filesystem.
It is possible for systems to expose filesystem effects without a `CWD` effect.

Currently imports are resolved relative to source directory.
This behaviour is chosen because:

1. Relative references cannot be shared or published.
2. This matches expected behaviour locally.

A way to read source relative to the current project is needed for the usecase of an `entry.eyg` file publishing code.
As the CWD is now explicit and `entry.eyg` files are not expected to be shared then relative paths can be used for this source relative use case.

### Future directions

It's possible that even reading the source directory will become an explicit effect. i.e.

```eyg
let source = perform Source({})
{
  script: (_args) -> {
    let cwd = perform CWD({})
    0
  }
}
```

At the top level `CWD` is unavailable and in the script function `Source` is unavailable.
This might be better but doesn't increase expressive power at all.
It also doesn't match perfectly with imports because imports can be used in the script function but are still source relative.

Even further this makes `import` look like a compile time construct.
Maybe a specific `load` primitive allows import like behaviour, but returning the string.

The final state might be a replacement of import with load and eval.
Reimplementing a type safe eval is on the roadmap but currently a little way out.
