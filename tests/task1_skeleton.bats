#!/usr/bin/env bats
# Task 1: the skeleton.
# Run from the project root:  bats tests/
# These tests describe what "done" means. Make them pass by writing ./socker.

bats_require_minimum_version 1.5.0

SOCKER="${SOCKER:-$BATS_TEST_DIRNAME/../socker}"

@test "the script exists and is executable" {
  [ -f "$SOCKER" ]
  [ -x "$SOCKER" ]
}

@test "the first line is a bash shebang that finds bash through env" {
  [ "$(head -n 1 "$SOCKER")" = '#!/usr/bin/env bash' ]
}

@test "strict mode is switched on near the top (errexit, nounset, pipefail)" {
  head -n 15 "$SOCKER" | grep -Eq 'errexit|set -[A-Za-z]*e'
  head -n 15 "$SOCKER" | grep -Eq 'nounset|set -[A-Za-z]*u'
  head -n 15 "$SOCKER" | grep -q 'pipefail'
}

@test "help prints usage on stdout and exits 0" {
  run "$SOCKER" help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage"* ]]
}

@test "-h and --help behave like help" {
  run "$SOCKER" -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage"* ]]
  run "$SOCKER" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage"* ]]
}

@test "the help text lists every planned command" {
  run "$SOCKER" help
  for cmd in run exec ps logs rm images pull help; do
    [[ "$output" == *"$cmd"* ]]
  done
}

@test "no arguments prints usage on stdout and exits 1" {
  run "$SOCKER"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Usage"* ]]
}

@test "an unknown command exits 1 and names the command on stderr" {
  run --separate-stderr "$SOCKER" frobnicate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"frobnicate"* ]]
  [ -z "$output" ]
}

# There were two tests here for the commands that were still stubs ("not implemented" on stderr, exit 1).
# "run" stopped being a stub in task 2, "ps", "logs" and "rm" in task 6, "images" and "pull" in task 7,
# and "exec", the last one, in task 10. No command is a stub any more, so the tests are gone.

@test "shellcheck finds nothing to complain about" {
  command -v shellcheck >/dev/null || skip "shellcheck is not installed"
  run shellcheck "$SOCKER"
  [ "$status" -eq 0 ]
}
