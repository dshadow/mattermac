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
hosts="$(git ls-files -z | xargs -0 rg -o -N -I --no-filename 'https?://[A-Za-z0-9._-]+' \
  | sort -u | rg -v '^https?://(example\.com|[a-z0-9.-]+\.example\.com|[a-z0-9.-]+\.invalid|127\.0\.0\.1|localhost|user|github\.com|developer\.apple\.com|docs\.mattermost\.com|www\.apple\.com|www\.rfc-editor\.org|semver\.org|keepachangelog\.com)$' || true)"
if [[ -n "$hosts" ]]; then
  echo "Unexpected hostnames in tracked files:" >&2
  echo "$hosts" >&2
  status=1
fi
exit "$status"
