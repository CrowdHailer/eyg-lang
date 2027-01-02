---
name: CLI workspace implementation plan
description: Build the host boundary first, then expose project roles and explicit grants.
date: 2027-01-02
---

# CLI workspace implementation plan

A developer trusts the checkout they opened in their editor. The project
might favour convenience over protecting the developer, and an agent might
follow an instruction hidden in a document. Let the project supply roles
while keeping the minimum protections in the EYG host, even for `user`.

A project can contain several workspaces. Each invocation selects one root.
The launcher owns that choice, the role and any grants. For an agent, pin
`--workspace` and `--role` and pass generated code as data. Keep process
arguments and TUI role selection under the operator's control.

## Implementation order

1. **Secure startup.** Disable Bun's automatic `bunfig.toml` and dotenv
   loading in the compiled CLI. Test this from a directory containing both
   files. They take effect before EYG can select a workspace.
2. **Unify source loading.** Read role and policy files through the same
   Loam operations as program sources and imports.
3. **Initialize policies.** Keep existing policy records valid. Also accept
   a function that runs once per selection, can read `Env` and returns pure gates.
4. **Define the filesystem boundary.** Map virtual `/` to a real directory.
   Walk path components before I/O. Reject symlinks, multiply linked files,
   special files and device changes. At every depth hide `.git`, make `.eyg`
   read-only and hide `.eyg/env`. Permit deletion of files and empty
   directories only.
5. **Carry the host through execution.** Preserve it across checks, imports,
   asynchronous effects, streams and the TUI. Start with an empty environment,
   remove `Exec` and return redirects to the caller. Keep imports independent
   of role gates while enforcing the workspace filesystem rules.
6. **Select the workspace.** Discover the nearest real `.eyg` from the
   process directory and preserve the relative working directory. An invalid
   marker stops startup. No marker means host mode. Explicit `--workspace`
   starts at `/`. Explicit `--escape` selects the host. Load `--env-file`
   only from `.eyg/env` or outside the root. Use workspace roles for `--role`
   and `/role`, and resolve `--policy` inside the root. Clear prior shell
   state on workspace role changes.
7. **Exercise a client role.** Mask a dummy key and restore it on one exact
   HTTPS request. Keep policy helpers under read-only `.eyg`. Check nested
   selection, both startup flags and interactive role changes.
8. **Separate editing from research.** Give `worker` ordinary file access
   and HTTPS GETs to approved documentation and search hosts. Give
   `researcher` unrestricted HTTP(S) and file effects only under `/plans`.
   Test refused writes and actual network traffic against a local server.
9. **Add persistent host grants.** Mirror the exact root under the host's
   `eyg/workspace` config directory. Copy only names in `allowEnv`. Let an
   explicit env file take precedence. Never inherit parent grants.
10. **Exercise the compiled CLI on Linux, macOS and Windows.** Include a
    real checkout containing a symlink to a file outside the workspace in
    the manual review.
11. **Document how to operate it.** Record the security review, including
    what a writable mount exposes and when to isolate native tools.
12. **Keep host-managed credentials optional.** Add `headerSecrets` last so
    a host can authorize a single configured HTTPS GET without handing the
    raw key to a project initializer. Test mismatches and redirects.

## Alternatives considered

| Approach | Decision |
| --- | --- |
| Change CWD or XDG home, or rely on project roles alone | Useful for discovery. Absolute paths, ambient credentials and a permissive role still expose the host. |
| Require `--workspace` on every launch | Easy to reason about in automation. For people, discover the nearest marker. Keep one explicit opt-out, `--escape`, with help describing host access. We also considered `--host`. |
| Resolve paths and compare prefixes | A sibling can share a prefix. Even a component-aware check misses links already in the checkout. New files have no final real path to check. |
| Pin Linux directory handles through procfs | The prototype resisted path swaps and detected bind mounts. Portable checks suffice when EYG cannot create links or run processes and no external writer races I/O. Revisit kernel enforcement if those assumptions change. |
| Apply role read gates to imports | This would couple module loading to file effects. Keep the workspace as the import boundary. A researcher can disclose importable source, so use a smaller root for sensitive projects. |
| Allow selected commands such as Git | Helpers, hooks and configuration can run other programs. Keep Git on the host. |
| Use Bubblewrap or a Firecracker VM | Useful for native execution. A writable mount still lets guest edits reach host tools. Prefer selective mounts or reviewed export if stronger isolation is needed. |
| Block every potentially executable filename | A watcher, editor, build tool or Git can consume ordinary source. Protect Git and policy metadata, limit writes and review changes before running them. Deletion and corruption can cause harm immediately. |
| Inherit shell variables or substitute credentials on arbitrary requests | Broad grants can disclose secrets. Keep ordinary values explicit and credential use bound to a host-approved request. |

## Acceptance checks

Build and test each step independently. Run the repository's EYG suite,
exercise the TUI, and verify that a real Git checkout retains its configuration
and external link target after denied writes. Check that unrestricted Fetch
can reach local services and that the worker cannot. A role that can read
and transmit data can disclose it to any allowed service.
