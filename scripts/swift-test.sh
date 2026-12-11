#!/bin/bash
# `swift test`, and every run it started finished.
#
# The exit code is not enough on its own. A test can end its process with status 0 halfway
# through the suite: a synthetic double-click sent to a window holding the timetable does.
# `swift test` passes that status on, so whatever had not run yet, and whatever had already
# failed, is reported as a pass.
#
# One test at a time. They share a main thread, which some of them hold for seconds, and one
# count of how often a grid has been drawn. Swift 6.4 runs each target in a process of its own
# and hides most of that; CI's 6.3 runs all three in one.
#
# Runs are counted rather than test targets, because how many runs a toolchain makes of three
# targets is its own business.
set -uo pipefail

cd "$(dirname "$0")/.."
LOG=$(mktemp)
trap 'rm -f "$LOG"' EXIT

swift test --package-path client --no-parallel "$@" 2>&1 | tee "$LOG"
STATUS=${PIPESTATUS[0]}
[ "$STATUS" -eq 0 ] || exit "$STATUS"

STARTED=$(grep -c 'Test run started' "$LOG")
PASSED=$(grep -c 'Test run with .* passed' "$LOG")
if [ "$STARTED" -eq 0 ] || [ "$STARTED" -ne "$PASSED" ]; then
    echo "swift test exited 0, but $STARTED test run(s) started and $PASSED finished and passed"
    exit 1
fi
