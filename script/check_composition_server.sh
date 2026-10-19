#!/usr/bin/env bash
# Opt-in writes only to a new private synthetic channel on the local Compose server.
set -euo pipefail
set +x
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
if [[ -f .env ]]; then
  set -a
  source .env
  set +a
fi
rtk proxy curl --fail --silent --output /dev/null \
  --connect-timeout 2 --max-time 5 http://127.0.0.1:8065/api/v4/system/ping
export MATTERMAC_LOCAL_COMPOSITION=1
rtk proxy swift test --package-path Packages/MattermacCore --scratch-path tmp/PackageBuild \
  -Xswiftc -warnings-as-errors --filter localComposeMessageCompositionContracts
