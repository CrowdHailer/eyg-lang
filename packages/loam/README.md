# loam

The abstraction layer for an application running on a personal computer or server (not browser or embedded).
This package includes a `system.Effect` abstraction that models all side effects as data and allows for safe testing.

## Execution

`loam/execute` evaluates EYG and resolves imports using `system.Effect`.
Run the resulting effect with `system.run` or `sandbox.run`.
`loam/check` type checks EYG, loading references in the same way.
`loam/source.normalize_input` resolves file inputs against an explicit working directory.

## Workspaces

`loam/workspace.confine` turns an effect into one that can only use a directory of the computer.
Paths are found in that directory as if it was `/`.
Links out of it are refused, the environment is replaced and programs cannot be run.
Git repositories cannot be changed, as their config can run programs.
Requests only reach the public internet, or hosts listed as local.
A program can be given a variable to send to certain hosts, in a request header, without reading it.

## Development

```sh
gleam test
```
