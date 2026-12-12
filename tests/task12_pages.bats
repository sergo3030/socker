#!/usr/bin/env bats
# Task 12: the GitHub Pages site. The site in site/ builds into a working page, it shows nothing private,
# and the workflow that publishes it is locked down.
# Run from the project root:  bats tests/task12_pages.bats
# These tests only read files. They need no root, no namespaces and no network.
#
# What "done" means:
#   - site/package.json names exact versions (1.2.3, no ^ or ~) and site/package-lock.json locks the same ones.
#   - The site is built for its address: site https://sergo3030.github.io, base /socker.
#   - Every diagram in site/public/diagrams is a whole page (doctype, language, title, viewport) that
#     loads nothing from the web but its fonts, and nothing in the site links to a private claude.ai page.
#   - .github/workflows/pages.yml pins every action to a full commit SHA and starts read-only. It builds and
#     checks the site for a pull request that touches it (never with pull_request_target), and deploys only
#     from main, never for a pull request, and only while the repository is public.
#   - site/scripts/verify-site.sh passes shellcheck (skipped where shellcheck is not installed).
#   - Once the site is built (site/dist, or the folder named by SITE_DIST), the landing page has a language,
#     a title, a description and a viewport; every local link, image and script on it leads to a file of the
#     build or to an id on the page; every image has an alt attribute; no script comes from another site; and
#     the diagram pages of the build are the ones in site/public/diagrams. Without a build these are skipped.
# The tests check the facts. The words, the layout and the look are up to you.

bats_require_minimum_version 1.5.0

REPO="${REPO:-$BATS_TEST_DIRNAME/..}"
SITE="$REPO/site"
DIAGRAMS="$SITE/public/diagrams"
PAGES="$REPO/.github/workflows/pages.yml"
DIST="${SITE_DIST:-$SITE/dist}"
case "$DIST" in /*) ;; *) DIST="$REPO/$DIST" ;; esac
BASE=/socker

# need_dist: skip the test when the site has not been built
need_dist() {
  [ -f "$DIST/index.html" ] || skip "the site is not built (run npm run build in site/)"
}

# local_targets FILE: every local address in src, href and srcset, one on each line
local_targets() {
  {
    grep -oE '(src|href)="[^"]*"' "$1" | sed -E 's/^(src|href)="//; s/"$//'
    grep -oE 'srcset="[^"]*"' "$1" | sed -E 's/^srcset="//; s/"$//' | tr ',' '\n' | awk '{ print $1 }'
  } | grep -vE '^(https?:|mailto:|data:)' | grep -v '^$' | sort -u
}

@test "the site's dependencies are exact versions, locked in the lock file" {
  local name version locked loose=() unlocked=()
  [ -f "$SITE/package-lock.json" ]
  while IFS=$'\t' read -r name version; do
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || loose+=("$name@$version")
    locked="$(jq -r --arg p "node_modules/$name" '.packages[$p].version // empty' "$SITE/package-lock.json")"
    [ "$locked" = "$version" ] || unlocked+=("$name: package.json $version, lock file ${locked:-none}")
  done < <(jq -r '(.dependencies // {}) + (.devDependencies // {}) | to_entries[] | "\(.key)\t\(.value)"' "$SITE/package.json")
  [ "${#loose[@]}" -eq 0 ] || { echo "not an exact version: ${loose[*]}"; false; }
  [ "${#unlocked[@]}" -eq 0 ] || { printf '%s\n' "${unlocked[@]}"; false; }
}

@test "the site is built for its GitHub Pages address" {
  grep -Eq "site: *['\"]https://sergo3030\.github\.io['\"]" "$SITE/astro.config.mjs"
  grep -Eq "base: *['\"]$BASE['\"]" "$SITE/astro.config.mjs"
}

@test "every diagram is a whole page with a language, a title and a viewport" {
  local page count=0 bad=()
  for page in "$DIAGRAMS"/*.html; do
    count=$((count + 1))
    head -n 1 "$page" | grep -qi '^<!doctype html>' || bad+=("$(basename "$page"): no doctype")
    grep -Eq '<html lang="[a-z]' "$page" || bad+=("$(basename "$page"): no lang")
    grep -Eq '<title>[^<]+</title>' "$page" || bad+=("$(basename "$page"): no title")
    grep -Eq '<meta name="viewport"' "$page" || bad+=("$(basename "$page"): no viewport")
  done
  [ "$count" -ge 4 ]   # network modes, NAT and ports, namespaces, the run map
  [ "${#bad[@]}" -eq 0 ] || { printf '%s\n' "${bad[@]}"; false; }
}

@test "every diagram links back to the landing page's diagrams" {
  local page bad=()
  for page in "$DIAGRAMS"/*.html; do
    grep -q '<a href="\.\./#diagrams">' "$page" || bad+=("$(basename "$page")")
  done
  [ "${#bad[@]}" -eq 0 ] || { printf 'no way back: %s\n' "${bad[@]}"; false; }
}

@test "the diagrams load nothing from the web but their fonts" {
  local outside
  outside="$(grep -HoE '((src|href)="|url\(["'\'']?)https?://[^"'\'') ]+' "$DIAGRAMS"/*.html |
    grep -vE 'https://fonts\.(googleapis|gstatic)\.com' || true)"
  [ -z "$outside" ] || { echo "loaded from the web: $outside"; false; }
  run grep -lE '<script[^>]+src=' "$DIAGRAMS"/*.html
  [ "$status" -eq 1 ]   # every script is inline
}

@test "nothing in the site links to a private claude.ai page" {
  run grep -rIl 'claude\.ai' "$SITE/src" "$SITE/public" "$SITE/astro.config.mjs"
  [ "$status" -eq 1 ] || { echo "claude.ai in: $output"; false; }
}

@test "every action in the pages workflow is pinned to a full commit SHA" {
  local unpinned
  [ -f "$PAGES" ]
  run grep -c 'uses:' "$PAGES"
  [ "$output" -ge 3 ]   # checkout, setup-node, upload and deploy
  unpinned="$(grep -E 'uses:' "$PAGES" | grep -vE '@[0-9a-f]{40}( |$)' || true)"
  [ -z "$unpinned" ] || { echo "not pinned to a commit SHA: $unpinned"; false; }
}

@test "the pages workflow builds for pull requests that touch the site, never with pull_request_target" {
  grep -Eq '^ +branches: *\[ *main *\]' "$PAGES"
  grep -Eq '^ +workflow_dispatch:' "$PAGES"
  # a pull request runs the build only when it changes the site
  sed -n '/^  pull_request:/,/^  [a-z_]*:$/p' "$PAGES" | grep -Eq '^ +- "site/\*\*"'
  # pull_request_target would run with a write token on code from a fork
  run grep -E '^ +pull_request_target:' "$PAGES"
  [ "$status" -eq 1 ]
}

@test "the pages workflow starts read-only and only the deploy job may publish" {
  # the workflow-wide permissions are read-only
  sed -n '/^permissions:/,/^[a-z]/p' "$PAGES" | grep -Eq '^ +contents: read'
  run grep -cE '^ +pages: write' "$PAGES"
  [ "$output" -eq 1 ]
  run grep -cE '^ +id-token: write' "$PAGES"
  [ "$output" -eq 1 ]
  # and both sit in the deploy job
  sed -n '/^  deploy:/,$p' "$PAGES" | grep -Eq '^ +pages: write'
  sed -n '/^  deploy:/,$p' "$PAGES" | grep -Eq '^ +id-token: write'
}

@test "the pages workflow deploys only from main, never for a pull request, and only while public" {
  local cond
  cond="$(sed -n '/^  deploy:/,/^    steps:/p' "$PAGES" | grep -E '^ +if:')"
  [[ "$cond" == *"github.event_name != 'pull_request'"* ]]
  [[ "$cond" == *"github.ref == 'refs/heads/main'"* ]]
  [[ "$cond" == *'!github.event.repository.private'* ]]
}

@test "the verify script passes shellcheck" {
  command -v shellcheck > /dev/null || skip "shellcheck is not installed"
  shellcheck "$SITE/scripts/verify-site.sh"
}

@test "the built landing page has a language, a title, a description and a viewport" {
  need_dist
  grep -Eq '<html lang="[a-z]' "$DIST/index.html"
  grep -Eq '<title>[^<]+</title>' "$DIST/index.html"
  grep -Eq '<meta name="description" content="[^"]+"' "$DIST/index.html"
  grep -Eq '<meta name="viewport"' "$DIST/index.html"
}

@test "every local link, image and script on the landing page leads somewhere" {
  local target path checked=0 bad=()
  need_dist
  while IFS= read -r target; do
    checked=$((checked + 1))
    case "$target" in
      '#'*) grep -q "id=\"${target#\#}\"" "$DIST/index.html" || bad+=("$target: no such id") ;;
      "$BASE"/*)
        path="${target#"$BASE"/}"
        path="${path%%#*}"
        [ -z "$path" ] || [[ "$path" == */ ]] && path="${path}index.html"
        [ -e "$DIST/$path" ] || bad+=("$target: not in the build")
        ;;
      *) bad+=("$target: does not start with $BASE/ or #") ;;
    esac
  done < <(local_targets "$DIST/index.html")
  [ "$checked" -ge 10 ]   # the page was read
  [ "${#bad[@]}" -eq 0 ] || { printf '%s\n' "${bad[@]}"; false; }
}

@test "every image on the landing page has an alt attribute" {
  local missing
  need_dist
  # an empty alt is written as a bare attribute: alt, alt="" or alt=''
  missing="$(grep -oE '<img [^>]*>' "$DIST/index.html" | grep -vE ' alt([= >]|$)' || true)"
  [ -z "$missing" ] || { echo "no alt: $missing"; false; }
}

@test "the landing page loads no script from another site" {
  need_dist
  run grep -E '<script[^>]+src="https?://' "$DIST/index.html"
  [ "$status" -eq 1 ]
}

@test "the built diagram pages are the ones in site/public/diagrams" {
  local page bad=()
  need_dist
  for page in "$DIAGRAMS"/*.html; do
    cmp -s "$page" "$DIST/diagrams/$(basename "$page")" || bad+=("$(basename "$page")")
  done
  [ "${#bad[@]}" -eq 0 ] || { echo "differs or missing in the build: ${bad[*]}"; false; }
}
