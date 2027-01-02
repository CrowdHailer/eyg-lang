# Controlling effects

Otherwise:
- Effect guardrails, but is the term guardrails too overloaded in current AI parlance.
- Effect governance, very enterprise sounding when there are lite versions of this.
- Effect based access control, sounds good but the effect is not a substitution for role in RBAC so it is misleading.
- Effect policies, good but we've define policy to be a smaller term in this space.
- Capabilities, a technical term that is well specified as something else in the security literature
- Sandboxing, relevant but conotes no external effects.

## Terms

- Policy: A collection of gates managing all the effects of an EYG execution.
- Gate: A function from the effect input to a decision to `Pass` or `Mock` the effect.
- Rule: Used internally to map an effect name to a policy gate. May also specify an effect as unchecked.
- Role: A named policy that a user may run, identified on most platforms by a name and color.
- Grant: The permission for a user to adopt a role and run code with it's policy.
- Workspace: A directory that is the whole computer for the code running in it. It has a `.eyg` directory and may contain any number of projects.
- Host: The computer outside of any workspace.

### Example policies

- `user`: access everything
- `reader`: read any file in a directory
- `worker`: read and write in a directory but no git access
- `explorer` `snooper` read everything on your machine
- `agent` read everything no internet access

## Personal Computer

On your personal device you allways have the ability to use EYG with full access.
This is the `user` role has the same access to the machine as shell that started it.
Starting a shell with `eyg tui` or `eyg chat` will default to the `user` role.
In a workspace the `user` can only access the workspace, start with `--host` to leave it.

The chat welcome message warns when the agent has unrestricted access.

Roles are defined in `~/.config/eyg/roles/<name>.eyg`, alongside provider configuration.
Each file returns `{colour, policy}`. The filename gives the role its name. A role can import shared policy modules.
The policy is a function that is started once when the role is chosen.
Starting it can read environment variables with `Env`, so that its gates can use a secret without showing it.
No other effects can be performed, including `CWD`.

## EYG cloud

Roles and policies in the cloud are specified in the `/_box/policies` directory.

### Project policies

Projects cannot select or install roles for your computer. The CLI ignores `.overlay.eyg`.

A project can have its own roles in `.eyg/roles`.
They are used when you start the CLI in the project.

## Design notes

### Policies are code

Policies are EYG functions.
A policy can be shared by hash references or published as a package.
Gates are pure. On the CLI the policy itself is a function that can read the environment when it starts.
In the cloud a policy is still the record of gates.

### Trust

Direct and nested imports can load modules from anywhere the operating system allows.
Neither checking nor evaluation consults a policy gate to load a module.
Effects performed by imported code still use the active policy.

If a gate allows a file read, follow symbolic links even when the target is outside the allowed directory.
If a gate allows an HTTP request, trust the server's redirects even to another host.
Neither destination needs a second gate check.

A [workspace](../packages/gleam_cli/README.md#workspaces) is the limit that does not rely on trusting a policy.
It applies to imports, roles and policy files as well as effects.
Links out of the workspace, and redirects to your own network, are not followed.

### Agents vs Humans

Policies can be applied equally to shell sessions and agents chats.
The guarantees in each case are the same.
A human user can adopt a role that doesn't have production access for their daily work.

Run `eyg tui` or `eyg chat` and select a role using `/role`. The structural shell
and agent share that role. Switching screens or providers keeps the policy in effect.

Pass `--role <name>` or `--policy <path>` immediately after `eyg run`, `eyg script`,
`eyg shell`, `eyg tui` or `eyg chat`.
The default is `user`.
The policy applies to shell configuration and subsequent commands.
The `eyg eval` command is pure regardless.

### Policies vs handlers

Any EYG program can write a handler to capture effects before they reach the platform.
This can be used to contain functions.
However, the handler approach fails open.
That means that if any handler is miss spelled then inner effects will reach the platform.
This error will not be caught by the type checker because the function is using a valid effect.

The policy fails closed.
If a gate is not part of the policy then raising the effect will fail.
In fact it will be a type error and runtime error.
