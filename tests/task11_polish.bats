#!/usr/bin/env bats
# Task 11: polish. The repository looks finished, and what it says is true.
# Run from the project root:  bats tests/task11_polish.bats
# These tests only read files. They need no root and no namespaces.
#
# What "done" means:
#   - LICENSE names a copyright holder: no "<your name>" placeholder is left.
#   - README.md shows every command that "socker --help" lists (as "socker COMMAND", in a code block or span),
#     and every long option that the help of a command lists (--detach, --all, --force and so on, except
#     --help). So when a command or an option is added to the script, the README has to follow.
#   - Every local link and image of README.md points to a file that exists.
#   - README.md starts with the logo: within its first 12 lines there is an image file of the repository
#     (png, svg, jpg or webp), and the file exists. The address of an image on the web does not count.
#   - README.md has the badge of the CI workflow:
#       https://github.com/OWNER/REPO/actions/workflows/ci.yml/badge.svg
#   - .github/workflows/ci.yml runs shellcheck on the script and all the tests, and every action it uses is
#     pinned to a full commit SHA (uses: owner/name@40-hex-digits), as the repository settings in
#     infra/github require.
# The tests check the facts. The words, the layout and the look are up to you.

bats_require_minimum_version 1.5.0

REPO="${REPO:-$BATS_TEST_DIRNAME/..}"
SOCKER="${SOCKER:-$REPO/socker}"
README="$REPO/README.md"
CI="$REPO/.github/workflows/ci.yml"

# commands: the commands that the help of socker lists, one on each line
commands() {
  "$SOCKER" --help | sed -n '/^Commands:/,/^$/p' | awk 'NR > 1 && NF { print $1 }'
}

# long_options COMMAND: the long options that the help of COMMAND lists, without --help
long_options() {
  "$SOCKER" "$1" --help | grep -oE '^ +(-[A-Za-z], )?--[a-z-]+' | grep -oE -- '--[a-z-]+' | grep -vx -- '--help' || true
}

@test "the LICENSE names a copyright holder" {
  run grep -n '<' "$REPO/LICENSE"
  [ "$status" -eq 1 ]   # a line with a placeholder such as <your name> would be printed here
  grep -Eq '^Copyright \(c\) [0-9]{4} [^[:space:]<>]' "$REPO/LICENSE"
}

@test "the README shows every command that the help lists" {
  local cmd listed=0 missing=()
  for cmd in $(commands); do
    listed=$((listed + 1))
    grep -Eq "socker $cmd\b" "$README" || missing+=("$cmd")
  done
  [ "$listed" -ge 7 ]   # run exec ps logs rm images pull: the help was read
  [ "${#missing[@]}" -eq 0 ] || { echo "not in the README: ${missing[*]}"; false; }
}

@test "the README shows every long option that the help of a command lists" {
  local cmd opt listed=0 missing=()
  for cmd in $(commands); do
    for opt in $(long_options "$cmd"); do
      listed=$((listed + 1))
      grep -Eq -- "$opt\b" "$README" || missing+=("$cmd $opt")
    done
  done
  [ "$listed" -ge 10 ]   # the help was read
  [ "${#missing[@]}" -eq 0 ] || { echo "not in the README: ${missing[*]}"; false; }
}

@test "every local link and image in the README points to a file that exists" {
  local target bad=()
  while IFS= read -r target; do
    target="${target%%#*}"
    [ -n "$target" ] || continue
    [ -e "$REPO/$target" ] || bad+=("$target")
  done < <(grep -oE '\]\([^)]+\)' "$README" | sed -E 's/^\]\(//; s/\)$//' | grep -vE '^[a-z]+:' || true)
  [ "${#bad[@]}" -eq 0 ] || { echo "no such file: ${bad[*]}"; false; }
}

@test "the README starts with the logo, an image file of the repository" {
  local target
  target="$(head -n 12 "$README" | grep -oE '(\]\(|src=")[^)":]+\.(png|svg|jpe?g|webp)' | head -n 1 | sed -E 's/^(\]\(|src=")//' || true)"
  [ -n "$target" ] || { echo "no image of the repository in the first 12 lines of the README"; false; }
  [ -e "$REPO/$target" ] || { echo "no such file: $target"; false; }
}

@test "the README has the badge of the CI workflow" {
  [ -f "$CI" ]
  grep -Eq 'https://github\.com/[^/ ]+/[^/ ]+/actions/workflows/ci\.yml/badge\.svg' "$README"
}

@test "the CI workflow runs shellcheck on the script and all the tests" {
  grep -q 'shellcheck socker' "$CI"
  grep -Eq 'bats( +-[A-Za-z-]+)* +tests/?( |$)' "$CI"
}

@test "every action in the CI workflow is pinned to a full commit SHA" {
  local unpinned
  run grep -c 'uses:' "$CI"
  [ "$output" -ge 1 ]
  unpinned="$(grep -E 'uses:' "$CI" | grep -vE '@[0-9a-f]{40}( |$)' || true)"
  [ -z "$unpinned" ] || { echo "not pinned to a commit SHA: $unpinned"; false; }
}
