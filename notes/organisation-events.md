---
name: Organisation events
description: Trade-offs in keeping all of the service's data as events of an organisation's entities.
date: 2026-12-04
---

Everything is stored in one table, `organisation_events`, written as the typed events of `packages/cloud/src/cloud/storage/data.gleam`.
An event's kind is unprefixed, its entity type says what it belongs to.
Users and their sessions are kept by Identity in tables of their own, they are not in an organisation.
The members of an organisation are events of the organisation, its id is the organisation's.

Queries go through `cloud/storage`, its `Context` is one organisation's events and blocks, every query names its organisation, so tenants cannot see each other.
A function of Compute that only reads and writes them takes that `storage.Context`, Compute's own `Context` adds the processes of its boxes and terminals.
Only the `System` in `cloud/service.gleam` works across organisations: the schedules of every named box,
and the box of Discord's channels and of an artifact, which are named by the box's id, its organisation is looked up from it.

Each event extends the previous event of its entity and one event can extend an event, enforced by `entity_version_conflict`.
A writer that is the only one, such as the process of a box or a terminal, extends the event it last read, so a stale writer fails.
Entities with several writers, such as an organisation's secrets, extend whatever is latest and append again on a conflict.

Unique names are kept in a registry, an entity whose id is the organisation, such as the names of boxes.
A box is named after the version of the registry its caller read, from `names_version`,
so a name added since makes the new name `Outdated`, and the caller reads the names again.
A name lives only in the registry, not in the box's events, so renaming would be one registry event.
The keys that bind chats to channels outside the service are a registry too, binding retries on a conflict and then finds the key taken.

Some entities have ids made from what they belong to, so their first event conflicts if the entity exists.
A box's schedule is one entity per name, claiming a run appends the event that moves its next run, the claim and the history are one write.
A chat's tool call has one terminal, its id is made from the chat and the call.

A sequence is the table-wide `seq`, not a count per entity, so a box's sequence only orders its own events.

Secrets are events too, a value stays in the event that set it after it is replaced or deleted.

Tests do not roll back, each works in an organisation of its own, which is how tenants are kept apart in production.
