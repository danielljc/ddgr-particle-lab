#!/usr/bin/env bash

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MANIFEST_PATH="${1:-}"

if [[ -z "${MANIFEST_PATH}" ]]; then
  echo "usage: $0 submissions/<year>/<YYYY-MM-DD>/manifest.toml" >&2
  exit 2
fi

if [[ "${MANIFEST_PATH}" != /* ]]; then
  MANIFEST_PATH="${PROJECT_DIR}/${MANIFEST_PATH}"
fi

if [[ ! -f "${MANIFEST_PATH}" ]]; then
  echo "manifest not found: ${MANIFEST_PATH}" >&2
  exit 2
fi

read_scalar() {
  local key="$1"
  awk -v wanted="${key}" '
    $0 ~ "^" wanted "[[:space:]]*=" {
      value = $0
      sub(/^[^=]*=[[:space:]]*/, "", value)
      gsub(/^[[:space:]\"]+|[[:space:]\"]+$/, "", value)
      print value
      exit
    }
  ' "${MANIFEST_PATH}"
}

commit_rows() {
  awk '
    function field_value(line) {
      sub(/^[^=]*=[[:space:]]*/, "", line)
      gsub(/^[[:space:]\"]+|[[:space:]\"]+$/, "", line)
      return line
    }
    function emit() {
      if (sha != "") {
        print order "|" sha "|" commit_date "|" added_lines "|" subject
      }
    }
    /^\[\[commits\]\]$/ {
      emit()
      order = sha = commit_date = added_lines = subject = ""
      inside = 1
      next
    }
    inside && /^order[[:space:]]*=/ { order = field_value($0); next }
    inside && /^sha[[:space:]]*=/ { sha = field_value($0); next }
    inside && /^commit_date[[:space:]]*=/ { commit_date = field_value($0); next }
    inside && /^added_lines[[:space:]]*=/ { added_lines = field_value($0); next }
    inside && /^subject[[:space:]]*=/ { subject = field_value($0); next }
    END { emit() }
  ' "${MANIFEST_PATH}"
}

submission_date="$(read_scalar submission_date)"
base_commit="$(read_scalar base_commit)"
head_commit="$(read_scalar head_commit)"
target_min="$(read_scalar target_min_added_lines)"
target_max="$(read_scalar target_max_added_lines)"
per_commit_max="$(read_scalar max_added_lines_per_commit)"
expected_total="$(read_scalar actual_added_lines)"
status="$(read_scalar status)"
submission_period="$(read_scalar submission_period)"

for required in submission_date head_commit target_min target_max per_commit_max expected_total; do
  if [[ -z "${!required}" ]]; then
    echo "missing required field: ${required}" >&2
    exit 2
  fi
done

directory_date="$(basename "$(dirname "${MANIFEST_PATH}")")"
failure_count=0

fail() {
  echo "FAIL: $*" >&2
  failure_count=$((failure_count + 1))
}

for numeric in target_min target_max per_commit_max expected_total; do
  if [[ ! "${!numeric}" =~ ^[0-9]+$ ]]; then
    echo "invalid integer field: ${numeric}" >&2
    exit 2
  fi
done
[[ "${submission_date}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || fail "invalid submission date"
[[ "${submission_period}" == "${submission_date:0:7}" ]] || fail "period differs from date"
[[ "${status}" == "submitted" ]] || fail "submission is not finalized"
for evidence in validation_command validation_result; do
  evidence_value="$(read_scalar "${evidence}")"
  [[ -n "${evidence_value}" && "${evidence_value}" != "TODO" ]] || fail "missing ${evidence}"
done
(( per_commit_max < 2000 )) || fail "per-commit ceiling must be below 2000"

# A ledger cannot embed the SHA of the commit containing itself. Resolve the
# @ledger marker to the commit that first added this dated manifest. This remains
# stable when HEAD advances next month and avoids a self-referential SHA.
resolve_commit() {
  local reference="$1"
  if [[ "${reference}" == "@ledger" ]]; then
    local relative="${MANIFEST_PATH#"${PROJECT_DIR}/"}"
    git -C "${PROJECT_DIR}" log --diff-filter=A -1 --format=%H -- "${relative}"
  else
    git -C "${PROJECT_DIR}" rev-parse --verify "${reference}^{commit}" 2>/dev/null
  fi
}
head_commit="$(resolve_commit "${head_commit}" || true)"
if [[ -n "${base_commit}" ]]; then
  base_commit="$(resolve_commit "${base_commit}")"
fi

if [[ "${directory_date}" != "${submission_date}" ]]; then
  fail "directory date ${directory_date} differs from manifest date ${submission_date}"
fi

commit_count=0
total_added=0
previous_sha="${base_commit}"
last_sha=""

while IFS='|' read -r order sha expected_date expected_added expected_subject; do
  [[ -n "${sha}" ]] || continue
  commit_count=$((commit_count + 1))
  if [[ ! "${expected_added}" =~ ^[0-9]+$ ]]; then
    fail "invalid added line count for ${sha}"
    continue
  fi
  sha="$(resolve_commit "${sha}" || true)"

  if [[ "${order}" != "${commit_count}" ]]; then
    fail "commit ${sha} has order ${order}; expected ${commit_count}"
  fi

  if ! git -C "${PROJECT_DIR}" cat-file -e "${sha}^{commit}" 2>/dev/null; then
    fail "commit does not exist: ${sha}"
    continue
  fi

  actual_date="$(git -C "${PROJECT_DIR}" show -s --format=%ad --date=short "${sha}")"
  actual_subject="$(git -C "${PROJECT_DIR}" show -s --format=%s "${sha}")"
  actual_added="$(git -C "${PROJECT_DIR}" show --numstat --format= "${sha}" | awk '$1 ~ /^[0-9]+$/ { total += $1 } END { print total + 0 }')"
  binary_count="$(git -C "${PROJECT_DIR}" show --numstat --format= "${sha}" | awk '$1 == "-" || $2 == "-" { count++ } END { print count + 0 }')"

  [[ "${actual_date}" == "${expected_date}" ]] || fail "${sha}: date ${actual_date}, manifest ${expected_date}"
  [[ "${actual_date:0:7}" == "${submission_period}" ]] || fail "${sha}: commit belongs to another month"
  [[ "${actual_subject}" == "${expected_subject}" ]] || fail "${sha}: subject differs from manifest"
  [[ "${actual_added}" == "${expected_added}" ]] || fail "${sha}: ${actual_added} added lines, manifest ${expected_added}"
  (( actual_added <= per_commit_max )) || fail "${sha}: ${actual_added} exceeds per-commit limit ${per_commit_max}"
  (( binary_count == 0 )) || fail "${sha}: contains ${binary_count} binary file(s)"

  if [[ -n "${previous_sha}" ]]; then
    actual_parent="$(git -C "${PROJECT_DIR}" rev-parse "${sha}^" 2>/dev/null || true)"
    [[ "${actual_parent}" == "${previous_sha}" ]] || fail "${sha}: parent is not previous manifest commit ${previous_sha}"
  elif (( commit_count == 1 )); then
    parent_count="$(git -C "${PROJECT_DIR}" show -s --format=%P "${sha}" | wc -w | tr -d ' ')"
    (( parent_count == 0 )) || fail "empty base_commit requires a root commit"
  fi

  bad_paths="$(git -C "${PROJECT_DIR}" diff-tree --root --no-commit-id --name-only -r "${sha}" | awk '
    /(^|\/)(build[^\/]*|out)(\/|$)|\.(o|a|so|dylib|class|jar|bin|exe)$/ { print }
  ')"
  [[ -z "${bad_paths}" ]] || fail "${sha}: generated or binary-looking path detected: ${bad_paths}"

  total_added=$((total_added + actual_added))
  previous_sha="${sha}"
  last_sha="${sha}"
  echo "PASS commit ${order}: ${sha:0:8} ${actual_added} lines — ${actual_subject}"
done < <(commit_rows)

if [[ -n "${head_commit}" ]]; then
  if [[ -n "${base_commit}" ]]; then
    range_count="$(git -C "${PROJECT_DIR}" rev-list --count "${base_commit}..${head_commit}")"
  else
    range_count="$(git -C "${PROJECT_DIR}" rev-list --count "${head_commit}")"
  fi
  [[ "${range_count}" == "${commit_count}" ]] || fail "commit range contains unlisted commits"
fi

code_lines="$(read_scalar added_code_lines)"
if [[ -n "${code_lines}" ]]; then
  code_min="$(read_scalar target_min_code_lines)"
  code_max="$(read_scalar target_max_code_lines)"
  [[ "${code_lines}" =~ ^[0-9]+$ && "${code_min}" =~ ^[0-9]+$ && "${code_max}" =~ ^[0-9]+$ ]] || { echo "invalid CLOC fields" >&2; exit 2; }
  (( code_lines >= code_min && code_lines <= code_max )) || fail "CLOC ${code_lines} outside ${code_min}..${code_max}"
  report="$(dirname "${MANIFEST_PATH}")/cloc-diff.json"
  if [[ -f "${report}" ]]; then
    [[ "$(jq -r '.SUM.added.code' "${report}")" == "${code_lines}" ]] || fail "CLOC report differs from manifest"
    for category in modified removed; do
      [[ "$(jq -r ".SUM.${category}.code" "${report}")" == "$(read_scalar "${category}_code_lines")" ]] || fail "${category} CLOC differs from report"
    done
  else
    fail "missing cloc-diff.json"
  fi
fi

(( commit_count > 0 )) || fail "manifest contains no commits"
[[ "${last_sha}" == "${head_commit}" ]] || fail "head_commit ${head_commit} differs from final listed commit ${last_sha}"
[[ "${total_added}" == "${expected_total}" ]] || fail "total ${total_added}, manifest ${expected_total}"
(( total_added >= target_min )) || fail "total ${total_added} is below target ${target_min}"
(( total_added <= target_max )) || fail "total ${total_added} is above target ${target_max}"

if (( failure_count > 0 )); then
  echo "Submission verification failed with ${failure_count} issue(s)." >&2
  exit 1
fi

echo "PASS submission ${submission_date}: ${commit_count} commits, ${total_added} added lines, head ${head_commit:0:8}"
