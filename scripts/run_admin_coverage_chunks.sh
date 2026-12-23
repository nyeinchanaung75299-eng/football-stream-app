#!/usr/bin/env bash
# Admin coverage chunk runner (Q2-08/Q3-15), extracted from
# verify-apps.yml so the segfault-split logic is unit-testable
# (scripts/test_quality3_guards.py) instead of inline workflow bash.
#
# The Flutter tester segfaults deterministically partway through a
# single full-suite coverage run on CI runners (then hangs to the
# timeout). Run coverage in 4 fresh chunks and merge the lcov files;
# every test still runs with coverage. A chunk that segfaults is
# split in half and each half runs in a fresh tester; a single-file
# segfault retries once, then fails. Any non-segfault failure fails
# immediately -- this never falls back to running without coverage.
#
# Usage: run_admin_coverage_chunks.sh [app-dir]
# Env:   FLUTTER_BIN (default flutter), ADMIN_LCOV_DIR (default
#        /tmp/admin-lcov), CHUNK_TIMEOUT (default 5m)
set -o pipefail

app_dir="${1:-admin_app}"
flutter_bin="${FLUTTER_BIN:-flutter}"
lcov_dir="${ADMIN_LCOV_DIR:-/tmp/admin-lcov}"
chunk_timeout="${CHUNK_TIMEOUT:-5m}"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

cd "$app_dir" || exit 1
# Q-14: recursive -- a test in a subfolder must not silently skip.
mapfile -t test_files < <(find test -name '*_test.dart' | sort)
total=${#test_files[@]}
if [ "$total" -eq 0 ]; then
  echo "no *_test.dart files under $app_dir/test" >&2
  exit 1
fi
chunk=$(( (total + 3) / 4 ))
rm -rf "$lcov_dir" && mkdir -p "$lcov_dir"

run_part() {
  local label="$1"
  shift
  local files=("$@")
  local attempt
  for attempt in 1 2; do
    # Q3-15: a single-file segfault retry runs serially; parallel
    # tester shells are the prime suspect and serial removes them
    # without slowing the normal (passing) path.
    extra=()
    if [ "$attempt" = 2 ] && [ "${#files[@]}" -eq 1 ]; then
      extra=(--concurrency=1)
    fi
    if timeout --kill-after=20s "$chunk_timeout" "$flutter_bin" test \
        --coverage --reporter expanded "${extra[@]}" "${files[@]}" \
        > "$lcov_dir/part$label.log" 2>&1; then
      cat "$lcov_dir/part$label.log"
      cp coverage/lcov.info "$lcov_dir/part$label.info"
      return 0
    fi
    if ! grep -Fq 'Shell subprocess crashed with segmentation fault.' \
        "$lcov_dir/part$label.log"; then
      cat "$lcov_dir/part$label.log"
      return 1
    fi
    echo "::warning::Flutter tester crashed in chunk $label (${#files[@]} files, attempt $attempt): ${files[*]}"
    # Q3-15 diagnostics: last test the expanded reporter started, so
    # the root-cause file is named in the CI log, not guessed.
    grep -E '^\d+:\d+ \+[0-9]+' "$lcov_dir/part$label.log" | tail -n 3 || true
    [ "${#files[@]}" -gt 1 ] && break
  done
  cat "$lcov_dir/part$label.log"
  if [ "${#files[@]}" -gt 1 ]; then
    local mid=$(( (${#files[@]} + 1) / 2 ))
    run_part "${label}a" "${files[@]:0:mid}" &&
      run_part "${label}b" "${files[@]:mid}"
    return $?
  fi
  return 1
}

for part in 0 1 2 3; do
  files=("${test_files[@]:part*chunk:chunk}")
  [ "${#files[@]}" -eq 0 ] && continue
  run_part "$part" "${files[@]}" || exit 1
done
mkdir -p coverage
python3 "$script_dir/merge_lcov.py" "$lcov_dir"/part*.info coverage/lcov.info
