# Workspace

A project with its own role, see [workspaces](../../packages/gleam_cli/README.md#workspaces).

```sh
cd examples/workspace
eyg script --env-file .eyg/env/example --role client entry.eyg
```

Use the same options with `eyg chat` or `eyg tui` and change role with `/role`.

- `user` can do anything in the project. It can read the value of `API_KEY` and send it anywhere.
- [`client`](.eyg/roles/client.eyg) can only read the project and fetch from `https://api.example.com`.
  A program gets `<API_KEY>` from `Env`, the role replaces it with the key in headers.

The key is hidden from the program, not from the API.
A program can see the key if the API repeats request headers in a response.

Use a role like this for your own projects.
In a project you do not trust make the key a [secret](../../packages/gleam_cli/README.md#workspace-grants), then no role can read it.

`api.example.com` is a placeholder, there is no API there.
