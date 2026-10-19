#!/usr/bin/env bash
# Creates synthetic peers and DM/group posts only on the fixed loopback Compose server.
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
fixture_suffix="$(rtk proxy uuidgen | rtk proxy tr '[:upper:]' '[:lower:]' | rtk proxy tr -d '-')"
export MATTERMAC_DM_PEER1="mm10a${fixture_suffix:0:16}"
export MATTERMAC_DM_PEER2="mm10b${fixture_suffix:0:16}"
export MATTERMAC_DM_PEER_PASSWORD="Aa1!$(rtk proxy uuidgen)"
created_peers=()
cleanup() {
  for peer in "${created_peers[@]}"; do
    rtk docker compose exec -T mattermost bin/mmctl --local --quiet user deactivate "$peer"
  done
}
trap cleanup EXIT
for peer in "$MATTERMAC_DM_PEER1" "$MATTERMAC_DM_PEER2"; do
  rtk docker compose exec -T mattermost bin/mmctl --local --quiet user create \
    --username "$peer" --email "$peer@example.com" --password "$MATTERMAC_DM_PEER_PASSWORD" \
    --email-verified --disable-welcome-email
  created_peers+=("$peer")
done
export MATTERMAC_LOCAL_DIRECT_MESSAGES=1
rtk proxy swift test --package-path Packages/MattermacCore --scratch-path tmp/PackageBuild \
  -Xswiftc -warnings-as-errors --filter localComposeDirectMessages
