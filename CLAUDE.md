# aibox: instructions for Claude

aibox is a Bash CLI that runs AI coding agents inside an isolated OrbStack/Lima VM on macOS.
Code lives in `bin/aibox`, `lib/*.sh` and `templates/`. Tests are bats files in `tests/`.

## The wiki (read this first)

`wiki/` is this project's knowledge base. It follows the "LLM wiki" pattern: Claude writes and
maintains it, and humans read it. It holds what you can't get from one file: how the pieces fit
together, why things are the way they are, and the traps.

- **Before you work on aibox**, read `wiki/index.md`, then the pages for the area you're touching.
  Use them to answer questions about aibox before you grep the code.
- **The code is the source of truth.** If a wiki page and the code disagree, the code wins. Fix
  the page in the same change.

### Layout

| Path | What it is |
|------|------------|
| `wiki/index.md` | Catalog of every page with a one-line summary. Every page must be listed here. |
| `wiki/log.md` | Append-only changelog of the wiki, newest at the top. |
| `wiki/*.md` | Topic pages: one concept, subsystem or decision area per page. |
| `scripts/wiki-check.sh` | Lint and staleness checker (see below). |

Raw sources (the code, `specs/`, `README.md`, git history) are read, never rewritten by wiki
work. `specs/` is the original speckit design from March 2026 and has drifted. The wiki records
where it has drifted.

### Page format

Every page starts with frontmatter:

```yaml
---
title: Network isolation
sources: [lib/network.sh, lib/mcp.sh]   # repo-relative files this page describes
updated: 2026-12-04                     # last date the page was checked against its sources
---
```

`sources` is what the staleness check uses. List every file whose behavior the page describes.
Use one-line `[a, b]` syntax. Link between pages with relative markdown links (`[x](network-isolation.md)`).
Point to code as `lib/start.sh` → `_secure_vm`. Name the function, not the line number, because
line numbers rot.

Write for a future Claude or a human who has never seen the code. Say what the code does, why it
does it, and what breaks if you change it. Mark anything you inferred but did not verify with
**(unverified)**.

## Standard procedure: every change updates the wiki

This is part of the definition of done for any change to aibox. It is not optional.

1. **Before you change anything**, read the wiki pages whose `sources` include the files you
   will touch.
2. **Make the change.**
3. **Update the wiki in the same branch or PR**:
   - Update each affected page to match the new behavior and bump its `updated:` date.
   - If you add a new file under `bin/`, `lib/` or `templates/`, add it to some page's `sources`,
     or make a new page and list that page in `wiki/index.md`.
   - Record new decisions and their reasons in `wiki/decisions.md`. Record new traps in
     `wiki/gotchas.md`. Update `wiki/open-work.md` when work lands or starts.
   - Add a dated entry at the top of `wiki/log.md` that says what changed and which pages you touched.
   - If you reviewed a page and the change really doesn't affect it, still bump `updated:` and
     say "reviewed, no change" in the log entry.
4. **Run `scripts/wiki-check.sh --branch`** and fix everything it reports before you commit.
5. **Keep `README.md` in sync** when user-facing behavior changes, such as commands, config keys
   or defaults.

A Stop hook (`.claude/settings.json`) runs `scripts/wiki-check.sh --branch` when Claude finishes
a turn. It blocks the turn from ending while any page is stale relative to the current branch.

### Operations

The `/wiki` command (`.claude/commands/wiki.md`) wraps these:

- **ingest**: fold a change, a PR, a bug report or new knowledge into the wiki. This is the
  procedure above.
- **query**: answer a question from the wiki and cite pages. If the answer was worth working out,
  file it back into a page.
- **lint**: run `scripts/wiki-check.sh` (full history, not just the branch). Then check pages for
  contradictions, claims the code no longer supports, and missing cross-links. Fix what you find.

## Working conventions

- Never push to `main`. Use a feature branch and open a PR.
- The repo must stay Bash 3.2 compatible (it runs on stock macOS): no associative arrays, no `mapfile`.
- Don't read `.aibox-env`. It holds secrets.
