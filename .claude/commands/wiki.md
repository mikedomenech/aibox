---
description: Maintain the aibox wiki. Usage /wiki [ingest <what>|query <question>|lint]
argument-hint: ingest <change/PR/topic> | query <question> | lint
---

You are maintaining the LLM wiki in `wiki/`. Follow the schema and procedure in `CLAUDE.md`.

Request: $ARGUMENTS

Pick the operation from the first word (default to **ingest** of the current branch's changes if
empty):

- **ingest**: fold the named change into the wiki. If it's empty, use the current branch: run
  `git diff --name-only $(git merge-base HEAD origin/main)` plus untracked files. Read the changed
  code, then update every page whose `sources` include the changed files. Create pages for new
  areas and list them in `wiki/index.md`. Record decisions in `wiki/decisions.md` and traps in
  `wiki/gotchas.md`. Bump `updated:` on each page you touch and add a dated entry to the top of
  `wiki/log.md`.
- **query**: read `wiki/index.md` and then the relevant pages, and answer with links to those
  pages. Check claims against the code when it matters. If the answer took real work to find, add it
  to the right page and log it.
- **lint**: run `scripts/wiki-check.sh` in full-history mode, and fix every problem it reports.
  Then read each page against its sources and fix contradictions, claims the code no longer
  supports, stale **(unverified)** notes you can now confirm, and missing cross-links. Log what you
  fixed.

Finish by running `scripts/wiki-check.sh --branch` and reporting the result.
