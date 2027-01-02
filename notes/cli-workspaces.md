---
name: CLI workspace review
description: What EYG confines, how to choose an agent role, and when to use OS isolation.
date: 2027-01-02
---

# Should we ship workspaces?

**Yes, for a trusted project running EYG written by an agent that might be
prompt-injected.** Give the launcher control of the root, role and grants.
A project owner can bound filesystem changes and choose which services may
receive data. Use a separate checkout and OS isolation for hostile native
code, concurrent adversaries or strong confidentiality requirements.

The [CLI guide](../packages/gleam_cli/README.md#workspaces) has runnable examples.

## Selection and authority

A project can contain multiple workspaces. The nearest ancestor with a real
`.eyg` directory wins, including the current directory. This makes a nested
service convenient to use without inheriting the outer project's roles.
Automatic discovery retains your virtual working directory. An explicit
`--workspace` sets both root and working directory to the selected directory.

Discovery is a convenience for people. It can fail open if a checkout omits
the marker, or if a script is launched by path from outside its workspace.
Git does not track empty directories. Commit a role or another marker file
inside `.eyg`. A malformed or linked marker that is present stops startup.
If the search finds no marker, the CLI runs on the host.

`--escape` skips discovery for one invocation. It is memorable, though
`--host` would say more clearly which permissions return. Keep a single
spelling. An agent launcher should always supply `--workspace` and a fixed
role, pass generated code as data and prevent the agent from choosing CLI
options or driving the TUI. Anyone controlling those interfaces can choose
`user` or launch another process. A workspace role switch clears the draft,
bindings, history and file cache to avoid carrying privileged values forward.

## Trusting the checkout and protecting the person using it

Suppose you inspect a clone, click **Trust** in VS Code and start EYG.
You trust what arrived. The maintainers might quite reasonably choose a
convenient role with full file access and unrestricted HTTP. They have no way
to know about your SSH keys, local services, shell configuration, or an
editor task that runs on save. Now an otherwise useful agent follows a
malicious instruction from a web page, issue or file. The question is what
it can do **after** you trusted the original checkout.

There are three separate decisions.

1. **The host chooses what to expose.** Use the smallest practical root,
   keep host configuration outside every writable workspace, and start with
   no environment grants. Keep `Exec`, Git metadata, role changes and process
   launch options out of the agent's control. These limits must survive an
   overly permissive project role. EYG enforces the file and execution limits
   even for `user`. The launcher must enforce the choice of flags and role.
2. **The project chooses how to use that access.** A worker can edit code
   and contact approved services. A researcher can have wider network access
   with fewer file effects. If those permissions are too broad for you,
   narrow the root, withhold grants or enforce a network policy outside EYG.
   The current host does not impose a destination allowlist. An ordinary
   `.env`, credentials in test fixtures or a writable home config kept under
   the chosen root are exposed like other project files.
3. **You decide which changes to execute or publish.** Trusting the original
   project does not review future edits for you. A malicious edit can take
   effect before you open a diff if a watcher, development server or editor
   task reacts to a saved file. Stop automatic consumers of writable files
   or run them in the isolated environment too.

### What protecting Git buys you

A normal Git clone creates local metadata. A tracked file in the checkout
does not ordinarily install a local `.git/config` or a hook in `.git/hooks`.
An agent with ordinary unrestricted writes to that checkout could change
either after cloning. The next host Git operation could then run an external
helper or hook with your privileges. Denying reads and writes to every
`.git` component blocks that direct route, including a `.git` file pointing
to the metadata of a linked worktree or submodule. Keep bare repositories
and separately located Git directories outside the writable tree.

Git can still be configured to use hooks in an ordinary tracked directory.
A change to that directory, a build script, a package lifecycle script,
`.vscode/tasks.json` or a CI workflow can affect what happens later. Even
`.gitignore` can hide new files from routine status output. A fixed list of
special filenames cannot describe every file a project will execute.
Read-only `.eyg` protects the example policies because their helpers are
there too. Apply that same reasoning to anything your own tooling loads.

### Should a sandbox share files with the host?

**A writable mount is a live write to the host.** If the guest sees all of
the checkout, including writable `.git`, a VM alone does not prevent the
Git attack above. There is no later copy step at which to reject the write.
A sandbox can still restrict native execution, processes, credentials,
filesystem access elsewhere and network routes while the agent runs. EYG
relies on the interpreter and every host effect implementing its rules.

| Setup | Can I use host Git and see edits? | What needs checking? |
| --- | --- | --- |
| EYG over a live checkout | Yes, immediately | EYG checks paths. Review the edits before host tools consume them. |
| Sandbox with the whole checkout mounted writable | Yes, immediately | Protect Git data and other sensitive paths at the mount boundary first. Reviewing a diff afterwards can be too late. |
| Sandbox with read-only inputs and only selected subtrees writable | Yes, for those subtrees | Enforce destinations through mount layout. Review content that host tools may execute. |
| Disposable copy with reviewed export | Host Git sees edits only after export | Restrict exported destinations and file types, then review the changes before applying them. |

For live editing, keep Git on the host. Share only the needed inputs and
writable directories, for example `src/` or `plans/`. Exclude nested Git
metadata, credentials, hooks and policy directories from those shares too.
Keep host sockets, Git credentials and editor automation out of the guest.
You can inspect and commit changes without installing Git in the guest.

You need a rule for **every write destination**, but you can enforce it
mechanically. For a disposable copy, use a clean export of approved regular
files or a patch with a trusted importer. Check paths against the destination,
reject traversal, links and special entries, and account for deletions,
renames, modes and binary changes. Inspect untracked and ignored files too.
A plain `git diff` omits those and local Git metadata. If Git metadata was
writable by the agent, use a known-clean checkout to inspect the output.
No path check decides whether the new contents of a valid source file are
safe to run.

## File and network authority interact

* The host enforces the filesystem boundary after a policy passes or rewrites
  an operation, including after an asynchronous effect. Even `user` cannot
  run `Exec`, follow links, access `.git`, write `.eyg` or read `.eyg/env`.
  The same restrictions cover source loading, role discovery and the TUI.
* Role gates cover effects. **Imports are independent of role gates.** A
  researcher can import `/src/version.eyg` even when `ReadFile` there is
  denied. Treat every importable module in the workspace as readable.
  Put role definitions and their helpers under read-only `.eyg`. A writable
  dependency or an explicitly selected writable policy can change the next
  session's rules. Package and content references still use the EYG hub.
* Combining repository reads with unrestricted Fetch lets an agent send
  repository contents to an arbitrary endpoint. The example `worker` can
  edit normal project files but only sends plain HTTPS GET requests to two
  trusted hosts. Those services can still receive data in paths and queries,
  log it, or act as proxies. Trust the services, including their logging and
  forwarding policies. Redirects are returned to the caller.
* The `researcher` can browse the web and use file effects only in `/plans`.
  This limits writes. It cannot protect the confidentiality of importable
  source. For that, expose only a separate workspace with shareable files.
  HTTP also reaches local services. A local file server or command runner
  can undo filesystem restrictions indirectly. Use network isolation when
  that matters.
* Credentials granted through `allowEnv` or an ordinary `--env-file` are
  readable by the project. A policy initializer can capture a key and return
  a placeholder to the program. A different policy could disclose it. Grants
  apply to whatever occupies the exact path today. Keep host configuration
  outside every writable workspace and revoke grants before reusing paths.

### Should the host handle secrets automatically?

Use an explicit `headerSecrets` grant to authorize a single operation. The
host replaces a known placeholder only for a matching GET to one canonical
HTTPS URL with a single configured header. It constructs the request from
trusted configuration. Roles that can make this request can use the grant
even if their Env gate hides its name. An endpoint can echo the credential,
return private data, spend quota or have side effects. For broader operations,
consider a trusted service that enforces request and response policies.

## How we got to portable path checks

Resolving paths and comparing prefixes needs a component boundary. Otherwise
`/work/app2` matches `/work/app`. Even with that fix, `/work/app/docs/a` looks
safe when `docs` is a symlink to a host directory. Git can store a symlink
as mode `120000` with the target text as its contents. On a supporting
checkout Git creates the link. Its target can be absolute or contain `..`.
The target's contents need never have been committed. EYG has no symlink
creation effect, but links may already exist.

The first implementation pinned Linux directory handles with `O_PATH` and
`O_NOFOLLOW`. It checked mount IDs and used `/proc/self/fd` for operations
relative to opened objects. Renaming or replacing a pathname did not retarget
an already opened handle. Creation and deletion still required a name in an
opened parent. This approach improved race resistance and identified bind
mounts, at the cost of Linux-specific flags, procfs, descriptor cleanup and
extra system calls.

The agent we are confining has neither link creation nor subprocess access.
For this model we can walk each component using `lstat` before synchronous
I/O, including existing parents of new files. We reject symlinks even to
internal targets, multiply linked regular files, special files and device
changes. Deletion is limited to files and empty directories. This keeps one
implementation across platforms. The checks **do not** cover an external
process swapping a checked directory before I/O, or same-device bind mounts.
Revisit kernel-enforced resolution such as Linux `openat2` if that assumption
changes.

## Why Bun startup matters

A standalone Bun executable can load the working directory's `bunfig.toml`
and dotenv files before EYG parses any flags. An invalid log level in
`bunfig.toml` could prevent startup. A dotenv file could change which host
configuration directory EYG trusts. An EYG policy runs too late to prevent
either. Disable both autoloaders when compiling the CLI. This also affects
host mode. Export variables explicitly there. Inside a workspace use
`--env-file` or a host grant. The files themselves need no special read rule.

## Alternatives and remaining risks

| Approach | Benefit | Limit |
| --- | --- | --- |
| Change CWD or XDG home | Simple role discovery | Absolute paths, environment and subprocesses retain ambient authority. |
| Project policies alone | Flexible effect decisions | A role can be changed or removed. The host must enforce the minimum rules. |
| Portable EYG workspace | One implementation across platforms | Only confines operations mediated by the runtime. New host integrations need review. |
| Linux directory handles | Stronger protection against pathname swaps | Platform-specific packaging and filesystem assumptions. |
| Bubblewrap with carefully chosen namespaces and mounts | Can confine child processes | Linux configuration must account for mounts, descriptors, networking and credentials. |
| Disposable VM | Separate kernel for running native tools | More startup time, image management and file transfer work. |

Do not allowlist Git by executable name. Options, helpers and repository
configuration can trigger other programs. Protecting `.git` blocks direct
hook and config changes, but a modified build script, dependency file or
workflow may still run later. Review diffs before executing or publishing
changes. Terminal output and resource consumption also remain available.
