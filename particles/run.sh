#!/bin/sh
# Publish a self-contained result only after all requested checks have passed.
set -eu
if [ "$#" -lt 1 ] || [ "$#" -gt 2 ] || { [ "$#" -eq 2 ] && [ "$2" != "--faults" ]; }; then
    echo "usage: sh run.sh NEW_OUTPUT_DIRECTORY [--faults]" >&2
    exit 2
fi
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
case "$1" in
    /*) output=$1 ;;
    *) output=$PWD/$1 ;;
esac
if [ -e "$output" ] || [ -L "$output" ]; then
    echo "output path already exists: $output" >&2
    exit 2
fi
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Library/Developer/CommandLineTools ]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
mkdir -p "$(dirname "$output")"
work=$(mktemp -d "$(dirname "$output")/.particle-replay.XXXXXXXX")
build=$(mktemp -d /tmp/particle-check.XXXXXXXX)
cleanup() {
    rm -rf -- "$build" "$work"
}
trap cleanup EXIT
cd "$root"
make -j 3 BUILD_DIR="$build" check replay density check-report > "$work/test.log" 2>&1 || {
    cat "$work/test.log" >&2
    exit 1
}
cat "$work/test.log"
if [ "${2:-}" = "--faults" ]; then
    python3 -B tests/faults.py "$build" > "$work/faults.txt"
    cat "$work/faults.txt"
fi
"$build/particle-replay" . "$work/results"
"$build/density" . > "$work/results/density.csv"
cp "$work/test.log" "$work/results/run.txt"
if [ -f "$work/faults.txt" ]; then
    cp "$work/faults.txt" "$work/results/faults.txt"
fi
python3 -B tools/summarize.py "$work/results" --json > "$work/results/report.json"
python3 -B tools/summarize.py "$work/results" > "$work/results/report.txt"
cat "$work/results/report.txt"
# The output is a sibling of the temporary directory. Use an exclusive
# directory rename so concurrent invocations cannot nest or replace reports.
python3 - "$work/results" "$output" <<'PY'
import ctypes
import errno
import os
import sys

libc = ctypes.CDLL(None, use_errno=True)
rename = libc.renamex_np
rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
rename.restype = ctypes.c_int
RENAME_EXCL = 4
if rename(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), RENAME_EXCL):
    code = ctypes.get_errno()
    if code == errno.EEXIST:
        sys.exit("another run published this output first")
    raise OSError(code, os.strerror(code), sys.argv[2])
PY
