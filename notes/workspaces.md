---
name: Workspaces
description: The plan for starting the CLI in a project without trusting it with the computer, and what was explored and dismissed.
date: 2027-01-02
---

Start the CLI in a project and use its roles straight away, without trusting it with the rest of the computer.

## Who is trusted

The project is trusted to look after itself.
It knows everything in the project and writes its own roles, so losing or leaking project files is a mistake in its roles.

The workspace protects the host from the project and any agent in it, whatever either has been told to do.
The host is the other files, the environment, running programs, the local network and anything that makes the user's own tools run a program later.

## Agreed design

- A directory with a `.eyg` directory is a workspace. The nearest one to the current directory is used, `--host` leaves it.
- The workspace is the whole computer. Its root is `/` and there is no `Exec`.
- `.eyg/roles` are the roles. No role can use `.eyg/env`, and `.eyg` cannot be deleted.
- `.git` is for the host. Nothing in a workspace can use it.
- `Fetch` only reaches the public internet.
- The environment is empty except for `--env-file` and what the user grants.
- Grants are in the user's configuration, by the path of the workspace, and can include secrets that are sent but never read.

Confinement is of `system.Effect` and not EYG effects, so that it includes imports, roles and policy files.
The match is exhaustive, so a new effect does not compile until it has been decided what it does in a workspace.

## Steps

1. Stop the CLI running code from the directory it starts in.
2. Load roles and policies through system effects.
3. Confine system effects to a directory.
4. Keep git repositories out of it.
5. Keep it off the local network.
6. Start the CLI in the nearest workspace, with `--host` to leave it.
7. Set its environment with `--env-file`.
8. Make policies functions that can read the environment when they start.
9. Add an example workspace, with a role that hides an API key.
10. Grant variables from the host.
11. Grant local hosts.
12. Grant secrets, sent only to their hosts.
13. Add an install script to the example that suggests grants.

## Explored and dismissed

**Limits outside the language**

- Bubblewrap and similar: different on each operating system, and cannot apply roles or hide a key. Useful as a second layer if programs are ever run.
- Changing `HOME` and the XDG directories: absolute paths still work.
- Containers and virtual machines: the strongest limit but a separate project.
- Only policies: imports do not go through gates, and one wrong gate exposes everything.

**Running programs**

- Granting a program by name: `git -c alias.x='!cmd' x` runs anything.
- Granting exact commands: this worked, but every argument has to be limited.
  `git commit -F` reads any file and `git push --receive-pack` runs any program.
  Hooks and bare repositories can be files in the project, unless git is run with `core.hooksPath=/dev/null` and `safe.bareRepository=explicit`.
  `git add` can add `.eyg/env` after a change to `.gitignore`.
  Commands such as `npm test` run code that the workspace can change.
- Git written in EYG: possible for commit and push, as `Hash` has SHA-1 and the protocol is HTTP.
  It needs zlib, the index, pack files and to write in `.git`.
  If it is wanted, allow only `objects`, `refs`, `logs`, `index`, `HEAD` and `packed-refs` in repositories that exist.
  The config, hooks and a paused rebase can all run programs.

**Git repositories**

- Only refusing writes to `.git`: git uses any directory with a `HEAD`, whatever it is called.
- Letting `.git` be read: a remote in the config can contain a token.

**The network**

- Checking a host name and then fetching it: the name can have another address the second time.
  The address that was checked is the one connected to.
- Refusing redirects that carry a secret: every redirect is checked as a new request, so it is enough not to send the secret to other hosts.

**Secrets**

- Only hiding a key with a role: the project writes its roles, so this is only for a project you trust.
- Grants in the project: the project could then grant itself anything.

**Starting**

- `--workspace` only when asked for: forgetting it gives the project the whole computer.
- Every directory is a workspace: this breaks scripts, roles and starting in the home directory.
  The cost of needing a `.eyg` directory is that a project without one is not limited.
- Stopping a program changing `.eyg/roles`: that is for the project's roles to do.

## Not done

- Output can contain terminal control codes.
- On the host `DeleteFile` deletes a directory and everything in it.
- Policies in the cloud are still a record and not a function.
