#!/usr/bin/env bash
# wiki-check.sh — Lint the LLM wiki in wiki/ and detect pages that are stale vs their sources.
#
# Usage:
#   scripts/wiki-check.sh            # full: structure + staleness over all git history
#   scripts/wiki-check.sh --branch   # structure + staleness for changes on this branch
#                                    # (vs merge-base with main, incl. uncommitted/untracked)
#   scripts/wiki-check.sh --quiet    # print only problems (combine with either mode)
#
# A page is stale when a file in its frontmatter `sources:` changed but the page did not.
# Exit 0 = clean, 1 = problems found. Bash 3.2 compatible (stock macOS).

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 2
WIKI="wiki"
MODE="full"
QUIET=false

for arg in "$@"; do
    case "${arg}" in
        --branch) MODE="branch" ;;
        --quiet|-q) QUIET=true ;;
        -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
        *) echo "unknown option: ${arg}" >&2; exit 2 ;;
    esac
done

[[ -f "${WIKI}/index.md" ]] || { echo "no ${WIKI}/index.md — nothing to check" >&2; exit 0; }

PROBLEMS=0
problem() { echo "  ✗ $*"; PROBLEMS=$((PROBLEMS + 1)); }
info()    { [[ "${QUIET}" == true ]] || echo "$*"; }

# Frontmatter field from the first --- block
fm_field() {
    awk -v k="$2" 'NR==1 && $0!="---" {exit} NR>1 && $0=="---" {exit} NR>1 && index($0, k": ")==1 {sub(k": *", ""); print; exit}' "$1"
}

# Sources of a page, one per line
page_sources() {
    fm_field "$1" sources | sed 's/^\[//; s/\]$//' | tr ',' '\n' | sed 's/^ *//; s/ *$//' | grep -v '^$' || true
}

PAGES=$(ls "${WIKI}"/*.md 2>/dev/null)

# ---------- structure ----------
info "Structure"
for page in ${PAGES}; do
    name="$(basename "${page}")"
    for field in title sources updated; do
        if [[ -z "$(fm_field "${page}" "${field}")" && "${field}" != sources ]]; then
            problem "${page}: missing frontmatter '${field}'"
        fi
    done
    if ! grep -q '^sources:' "${page}"; then
        problem "${page}: missing frontmatter 'sources'"
    fi

    # Every page (except index/log) must be listed in the index
    if [[ "${name}" != index.md && "${name}" != log.md ]] && ! grep -q "(${name})" "${WIKI}/index.md"; then
        problem "${page}: not listed in ${WIKI}/index.md"
    fi

    # Declared sources must exist
    while IFS= read -r src; do
        [[ -z "${src}" ]] && continue
        [[ -e "${src}" ]] || problem "${page}: source '${src}' does not exist"
    done <<< "$(page_sources "${page}")"

    # Relative links must resolve
    while IFS= read -r link; do
        [[ -z "${link}" ]] && continue
        case "${link}" in http*|mailto:*|\#*) continue ;; esac
        target="${link%%#*}"
        [[ -e "${WIKI}/${target}" ]] || problem "${page}: broken link '${link}'"
    done <<< "$(grep -o '](\([^)]*\))' "${page}" | sed 's/^](//; s/)$//')"
done

# Code files no page claims as a source
ALL_SOURCES=$(for p in ${PAGES}; do page_sources "${p}"; done | sort -u)
for f in bin/* lib/*.sh templates/* install.sh; do
    [[ -f "${f}" ]] || continue
    echo "${ALL_SOURCES}" | grep -qxF "${f}" || problem "${f}: not covered by any wiki page's sources"
done

# ---------- staleness ----------
if ! git rev-parse --git-dir >/dev/null 2>&1; then
    info "Not a git repo — skipping staleness"
elif [[ "${MODE}" == branch ]]; then
    base_ref=""
    for ref in "${AIBOX_WIKI_BASE:-}" origin/main main; do
        [[ -n "${ref}" ]] && git rev-parse --verify -q "${ref}" >/dev/null && { base_ref="${ref}"; break; }
    done
    base=$(git merge-base HEAD "${base_ref:-HEAD}" 2>/dev/null || git rev-parse HEAD)
    # Changed on this branch: committed since base + uncommitted + untracked
    CHANGED=$( { git diff --name-only "${base}"; git ls-files --others --exclude-standard; } | sort -u)
    info "Staleness (branch vs ${base_ref:-HEAD} @ ${base:0:7})"
    for page in ${PAGES}; do
        echo "${CHANGED}" | grep -qxF "${page}" && continue
        stale_srcs=""
        while IFS= read -r src; do
            [[ -z "${src}" ]] && continue
            echo "${CHANGED}" | grep -qxF "${src}" && stale_srcs+="${stale_srcs:+, }${src}"
        done <<< "$(page_sources "${page}")"
        [[ -n "${stale_srcs}" ]] && problem "${page}: stale — sources changed on this branch (${stale_srcs}) but page was not updated"
    done
    if echo "${CHANGED}" | grep -qE '^(bin/|lib/|templates/|install\.sh)' && ! echo "${CHANGED}" | grep -qxF "${WIKI}/log.md"; then
        problem "${WIKI}/log.md: code changed on this branch but no log entry was added"
    fi
else
    info "Staleness (full history)"
    DIRTY=$(git status --porcelain | awk '{print $NF}')
    for page in ${PAGES}; do
        page_ts=$(git log -1 --format=%ct -- "${page}" 2>/dev/null)
        page_dirty=false
        echo "${DIRTY}" | grep -qxF "${page}" && page_dirty=true
        [[ -z "${page_ts}" ]] && page_dirty=true   # new, uncommitted page counts as fresh
        stale_srcs=""
        while IFS= read -r src; do
            [[ -z "${src}" ]] && continue
            if echo "${DIRTY}" | grep -qxF "${src}"; then
                [[ "${page_dirty}" == true ]] || stale_srcs+="${stale_srcs:+, }${src} (uncommitted)"
                continue
            fi
            [[ "${page_dirty}" == true ]] && continue
            src_ts=$(git log -1 --format=%ct -- "${src}" 2>/dev/null)
            [[ -n "${src_ts}" && "${src_ts}" -gt "${page_ts}" ]] && stale_srcs+="${stale_srcs:+, }${src}"
        done <<< "$(page_sources "${page}")"
        [[ -n "${stale_srcs}" ]] && problem "${page}: stale — newer changes in ${stale_srcs}"
    done
fi

if [[ "${PROBLEMS}" -eq 0 ]]; then
    info "✓ wiki OK"
    exit 0
fi
echo "${PROBLEMS} wiki problem(s). Update the pages (see CLAUDE.md → 'Standard procedure')."
exit 1
