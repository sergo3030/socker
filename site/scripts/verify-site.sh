#!/usr/bin/env bash
# Checks that the deployed site serves exactly the page that was built.
#   verify-site.sh <site-url> <sha256-of-the-built-index.html> [attempts]
# The landing page must be byte-identical to the build output, every script and stylesheet it
# references must load, and every diagram page in site/public/diagrams must be served. A CDN can
# take a minute to catch up after a deployment, so a failed attempt is retried (every 10 s,
# 9 attempts by default) before the check gives up. Adapted from the devops-portfolio repository.
set -euo pipefail

url="${1:?usage: verify-site.sh <site-url> <sha256-of-index.html> [attempts]}"
expected="${2:?usage: verify-site.sh <site-url> <sha256-of-index.html> [attempts]}"
attempts="${3:-9}"

url="${url%/}/"
origin="$(printf '%s' "${url}" | sed -E 's#^(https?://[^/]+).*#\1#')"
diagrams_dir="$(dirname "${BASH_SOURCE[0]}")/../public/diagrams"
page="$(mktemp)"
trap 'rm -f "${page}"' EXIT

fetch() {
  curl --fail --silent --show-error --location --max-time 20 --header 'Cache-Control: no-cache' "$@"
}

check() {
  local actual assets asset diagram
  fetch --output "${page}" "${url}" || return 1

  actual="$(sha256sum "${page}" | cut -d' ' -f1)"
  if [ "${actual}" != "${expected}" ]; then
    echo "the served page differs from the build (served ${actual}, built ${expected})" >&2
    return 1
  fi

  # Links start at the site root, with the /socker base path: /socker/_astro/...
  assets="$(grep -oE '(src|href)="/[^"]+\.(js|css)"' "${page}" | sed -E 's/^(src|href)="//; s/"$//' | sort -u)"
  if [ -z "${assets}" ]; then
    echo "the page references no script or stylesheet" >&2
    return 1
  fi
  while IFS= read -r asset; do
    fetch --output /dev/null "${origin}${asset}" || return 1
    echo "  ok ${asset}"
  done <<<"${assets}"

  for diagram in "${diagrams_dir}"/*.html; do
    fetch --output /dev/null "${url}diagrams/$(basename "${diagram}")" || return 1
    echo "  ok diagrams/$(basename "${diagram}")"
  done
}

for attempt in $(seq 1 "${attempts}"); do
  if check; then
    echo "site verified: ${url}"
    exit 0
  fi
  echo "attempt ${attempt}/${attempts} failed" >&2
  [ "${attempt}" -lt "${attempts}" ] && sleep 10
done
echo "site did not verify: ${url}" >&2
exit 1
