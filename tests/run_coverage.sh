#!/usr/bin/env bash
set -u

nvim=${NVIM:-nvim}

if DIRECT_COVERAGE=1 COVERAGE_PLATFORM="${COVERAGE_PLATFORM:-local}" LUACOV_CONFIG=tests/luacov-collection.lua "$nvim" --headless -l tests/run.lua; then
  test_status=0
else
  test_status=$?
fi

if [[ -f coverage/luacov.stats.out ]]; then
  if "$nvim" --headless -l tests/coverage_report.lua; then
    report_status=0
  else
    report_status=$?
  fi
else
  echo 'coverage stats were not generated' >&2
  report_status=1
fi

if (( test_status != 0 )); then
  exit "$test_status"
fi
exit "$report_status"
