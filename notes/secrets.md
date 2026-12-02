---
name: Secrets
description: Trade-offs in keeping secrets per organisation.
date: 2026-11-28
---

Secrets belong to an organisation, code in any of its boxes reads them with the `Env` effect.
Terminals do not see the secrets the service was started with, only those of the organisation.

A box does not have secrets of its own, so a clone can do what the box can without copying anything.

Values are stored as they are in Postgres, they are not encrypted.
Values are never returned by the API or shown in the terminal interface, only names are.
