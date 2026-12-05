#!/usr/bin/env bash
# wiki-stop-hook.sh — Claude Code Stop hook: block ending the turn while the wiki is stale.
# Exit 2 + stderr feeds the message back to Claude; stop_hook_active prevents loops.
input=$(cat)
if printf '%s' "${input}" | grep -q '"stop_hook_active" *: *true'; then
    exit 0
fi
dir="$(cd "$(dirname "$0")/.." && pwd)"
out=$("${dir}/scripts/wiki-check.sh" --branch --quiet 2>&1) && exit 0
{
    echo "aibox wiki is out of date with this branch's changes:"
    echo "${out}"
    echo "Update wiki/ per CLAUDE.md → 'Standard procedure', or tell the user why not."
} >&2
exit 2
