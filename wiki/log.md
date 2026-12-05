---
title: Wiki log
sources: []
updated: 2026-12-04
---

# Wiki log

This log is append-only, newest entry first. Each entry has the date, what changed in the code or
the wiki, and the pages touched.

## 2026-12-04: wiki created

- Built the wiki from a full read of `bin/`, `lib/`, `templates/`, `tests/`, `specs/`, the README and git history up to `646b525` (PR #15).
- Ingested PR #15 (Claude Code auto-update on start), which landed during the build: [provisioning](provisioning.md), [configuration](configuration.md), [commands](commands.md), [architecture](architecture.md), [decisions](decisions.md), [open-work](open-work.md).
- Pages: all of them (initial ingest).
- Found during ingest and recorded in [gotchas](gotchas.md): IPv6 not default-denied, `network-defaults.yaml` unused, creds file mode 644, VM name collisions, spec drift.
- Added `CLAUDE.md` (schema + update procedure), `scripts/wiki-check.sh`, the `/wiki` command and a Stop hook.
