# Local Compose testing

Use the existing Compose Mattermost 11.9.1 and synthetic local account. Both
published ports bind to `127.0.0.1`; the existing named volumes and account remain
intact. Do not use production credentials or copy production data here.

## Launch the native app

```bash
./script/build_and_run.sh --local-test
```

This starts Compose, waits for REST readiness, builds Debug and launches with
`--local-test-server`. The sign-in form shows a local testing notice and defaults
to `http://127.0.0.1:8065`. Enter the existing local username/password and a fresh
MFA code. Open the web client at the same address for two-client exercises.

Only this explicit Debug launch permits loopback HTTP/WS throughout login,
restore, authenticated REST, logout and reconnect. Remote HTTP remains rejected.
Normal launches and Release require HTTPS/WSS and system certificate trust;
Release ignores the development argument. No certificate installation is needed.
Debug's Info.plist contains ATS exceptions only for the three loopback hosts;
Release has none. The session policy still requires the explicit launch argument.
Local mode uses a separate Keychain service (`.local-test-session`), so testing
does not overwrite the normal app's saved session. Sign out in local mode to
remove its credential and revoke its server session. Passwords and MFA codes are
never saved by the app.

## Repeatable server acceptance

Keep local credentials in the ignored `.env`, or export them before running:

- `MATTERMOST_TEST_USERNAME` (or `MATTERMOST_TEST_EMAIL`)
- `MATTERMOST_TEST_PASSWORD`
- `MATTERMOST_TEST_TOTP_SECRET`, or `MATTERMOST_TEST_MFA_CODE` if MFA is enabled

```bash
bash script/check_local_server.sh
```

The script loads `.env` without displaying values, starts Compose, waits for
readiness and runs the opt-in `localComposeAuthenticationAndRealtime` package
test against the fixed loopback endpoint. It checks real login/MFA, authenticated
REST and WebSocket connection, channel snapshot loading, coordinator suspend/
resume, credential restore, verification and server logout. A second test revokes the session server-side, checks the expired state and same-account reauthentication (needs `MATTERMOST_TEST_TOTP_SECRET`; waits for the next TOTP step). A third test simulates process death before and after the server accepts an outgoing post, then relaunches over the same files and checks reconciliation, no duplicate and no automatic resend. The script runs them one at a time because the server rejects TOTP replay. Test credentials stay
in memory; it creates no Keychain item and writes no messages. Normal test runs
skip this acceptance test. It fails if credentials or channel memberships are
missing. A hosted Debug app test also verifies its actual ATS/sandbox configuration
can reach the Compose REST endpoint. Do not enable shell tracing while running it.

This smoke test does not replace two-client create/edit/delete/reaction checks,
server restart recovery, physical sleep/wake or network-interface exercises.
Follow the checklist in [realtime.md](realtime.md). Run this acceptance script
alongside `script/check.sh` for changes to authentication, REST or realtime code.

To stop the test services while preserving their data:

```bash
docker compose stop
```
