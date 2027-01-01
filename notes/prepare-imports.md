---
name: prepare imports
description: Discover imports eagerly, check types optionally, and defer import failures until use.
date: 2027-01-01
---

Imports remain immutable for the lifetime of running code; including in closures and shell scope.
All imports will be discovered and pinned to a fixed version at startup for any program.
They may not always be checked or evaluated at startup some invocations of EYG can proceed with errors.

When a program is run it can contain references that are not fully qualified, pinned.
While running the program changes in the world can change those references.
Files may be written to or new releases of a package published.

When running a program should references be resolved at runtime or up front.
Requiring them upfront might slow down startup.
Allowing them to be fetched on demand means different values might be fetch for checking and running.
This breaks the guarantee of EYG that it has a sound type system.

Closures increase the problem here.
For example a shell might define:

```eyg
// lib.eyg initially contains the integer 42.
let f = (_) -> { import "lib.eyg" }
let _ = perform WriteFile({
  path: "lib.eyg",
  contents: !string_to_binary("\"hello\"")
})
!int_add(f({}), 1)
```

if `f` is allowed to change then the function appears mutable.
And it might fail even if it was created without type errors.

There are certain situations where reloading of the source is desirable.
I.e. a long running server might import the router handlers from a file.
The best approach to solve this is that a server in the runtime supports it,
i.e. it's not a feature available to a server written in EYG, unless we add eval or dynamic imports.

In all cases imports are considered correct at the program starts.
This is not the case in all places.

- closures in shells do not keep 
- policy gates if they rely on imports are recalculated on every effect.
  This allows a program to change it's policy mid run.
- imports in shell config crash.
