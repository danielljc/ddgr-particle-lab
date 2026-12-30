#!/usr/bin/env bash

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIMIT="${1:-1900}"
[[ "${LIMIT}" =~ ^[0-9]+$ ]] || { echo "limit must be an integer" >&2; exit 2; }
(( LIMIT > 0 && LIMIT < 2000 )) || { echo "limit must be within 1..1999" >&2; exit 2; }

git -C "${PROJECT_DIR}" diff --cached --check
added="$(git -C "${PROJECT_DIR}" diff --cached --numstat | awk '$1 ~ /^[0-9]+$/ { n += $1 } END { print n + 0 }')"
changed="$(git -C "${PROJECT_DIR}" diff --cached --name-only | wc -l | tr -d ' ')"
binary="$(git -C "${PROJECT_DIR}" diff --cached --numstat | awk '$1 == "-" { n++ } END { print n + 0 }')"
blocked="$(git -C "${PROJECT_DIR}" diff --cached --name-only | awk '
  /^(incubator|\.codex|\.aws|build[^\/]*|out)\// { print; next }
  /\.(o|a|so|dylib|exe|bin)$/ { print }
')"

(( changed > 0 )) || { echo "no staged changes" >&2; exit 1; }
(( added <= LIMIT )) || { echo "${added} added lines exceed limit ${LIMIT}" >&2; exit 1; }
(( binary == 0 )) || { echo "binary files are staged" >&2; exit 1; }
[[ -z "${blocked}" ]] || { echo "blocked staged paths: ${blocked}" >&2; exit 1; }
echo "PASS staged commit: ${changed} files, ${added} added lines, ceiling ${LIMIT}"
