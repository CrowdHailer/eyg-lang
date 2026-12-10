---
name: signatory CLI roadmap
description: Proposed signatory management commands (selection, backup, key rotation), moved out of guides/managing_signatories.md.
date: 2026-12-10
---

## Roadmap

Signatory management should be possible without reading or moving credential
files directly. The complete proposed user-facing command set is:

| Command | Purpose | Status |
|---|---|---|
| `eyg signatory initial <name>` | Create and register a signatory, refusing to replace an existing alias. | Available; collision check required |
| `eyg publish --signatory <name> <package> <file>` | Explicitly choose the signer when publishing. | Required |
| `eyg signatory rename <name> <new-name>` | Change the local alias without changing the principal. | Required |
| `eyg signatory backup <name> <file>` | Create a protected, portable credential backup. | Required |
| `eyg signatory restore <file> [<name>]` | Restore a backup, optionally under a new local alias. | Required |
| `eyg signatory remove <name>` | Remove local credentials after warning about the last copy. | Required |
| `eyg signatory key add <name>` | Add and store a new signing key in the signatory history. | Required |
| `eyg signatory key list <name>` | List key identifiers and their status without private data. | Required |
| `eyg signatory key revoke <name> <key>` | Revoke a signing key while another authorised key remains. | Required |
| `eyg signatory key rotate <name>` | Add a replacement key and revoke the previous key safely. | Required |

Backup and restore commands must avoid writing private keys to standard output,
must create files with owner-only permissions, and should support encrypted
backups. Removal and key revocation must clearly distinguish local credential
changes from persistent hub history.
