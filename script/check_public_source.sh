#!/usr/bin/env bash
# Fail if tracked files look like they contain secrets or non-example hostnames.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
status=0
if git ls-files -z | xargs -0 rg -n -I 'BEGIN [A-Z ]*PRIVATE KEY|AKIA[0-9A-Z]{16}' ; then
  echo "Possible secret in tracked files." >&2
  status=1
fi
# Allowed: RFC 2606 reserved names (example.com/org, *.example, *.test, *.invalid),
# loopback, project links, and two lookalike domains that trusted-icon tests must
# reject (notexample.com, images.example.co); tests never contact them.
reserved='example\.(com|org)|[a-z0-9.-]+\.example\.(com|org)|[a-z0-9.-]+\.(example|test|invalid)'
known='github\.com|developer\.apple\.com|docs\.mattermost\.com|mattermost\.com|www\.apple\.com|www\.rfc-editor\.org|semver\.org|keepachangelog\.com'
lookalikes='notexample\.com|images\.example\.co'
hosts="$(git ls-files -z | xargs -0 rg -o -N -I --no-filename 'https?://[A-Za-z0-9._-]+' \
  | sort -u | rg -v "^https?://(${reserved}|127\.0\.0\.1|localhost|user|${known}|${lookalikes})\$" || true)"
if [[ -n "$hosts" ]]; then
  echo "Unexpected hostnames in tracked files:" >&2
  echo "$hosts" >&2
  status=1
fi
exit "$status"
