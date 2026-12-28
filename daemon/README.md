# Nactopus daemon

`nactopusd.sh` polls a single request mailbox and serializes actions, following Garage's file bridge. Install both scripts in `/opt/nactopus/daemon/` and run the worker as the account that owns its private runtime and data directories. A UI writes UTF-8 JSON to a temporary file in `/tmp/nactopus`, then renames it to `req`. Only one request may be outstanding; wait for its matching response before sending another. The worker claims `req` by rename and atomically replaces `state.json` when it finishes. Responses contain `id`, `command`, `ok`, `error` and `result`. `result` contains the engine's JSON or null on error. No command is interpreted as shell text. A stale `worker.lock` after a crash must be inspected and removed before restarting; an interrupted request has an unknown outcome and must not be blindly repeated.

Example request: `{"id":"42","command":"set-config","package":"example","key":"mode","value":"on"}`. Commands `sync` and `status` need no other fields; `install`, `uninstall`, `enable`, `disable`, `get-config`, and `apply` require `package`. `set-config` also requires string `key` and `value`. `status.online` reports the last sync attempt, not a continuous connectivity probe. `enable` and `disable` change the marker only; `apply` explicitly invokes the installed package's `apply.sh` with `NACTOPUS_CONFIG` pointing to its JSON config. Applying package code can modify the system and requires trusted packages and an appropriate parked-vehicle safety policy in the integration layer.

## Layout and catalog

- `bin/jq`: required BusyBox-compatible jq executable; `bin/curl` and `etc/ca-bundle.crt`: recommended modern TLS client and CA bundle. System curl and system CA defaults are fallback. TLS errors are reported; certificate verification is never disabled.
- `firmware`: actual device firmware identifier, provisioned by integration (no guessed firmware); `NACTOPUS_FIRMWARE` overrides it for testing.
- `cache/index.json`: last successfully downloaded valid index; `cache/install-*`: temporary staging.
- `packages/<id>/`: installed package files and catalog `metadata.json`; `DISABLED` is the disabled marker.
- `config/<id>.json`: settings, string values, atomically replaced.
- `backups/<id>-<timestamp>-<pid>/`: pre-install copy of the Nactopus config directory and package ID. This is not a backup of arbitrary system files modified by `apply.sh`.

Set `NACTOPUS_INDEX_URL` to the HTTPS catalog URL. Catalog schema: `{"packages":[{"id":"example","firmware":["44.07.33.32"],"conflicts":["other"],"url":"https://example.org/example.tar.gz","sha256":"<64 lowercase hex characters>"}]}`. Package archives contain files relative to the package directory; symlinks, hardlinks and special files are rejected. Install checks firmware, both declared conflict directions, and archive digest before extraction. It installs files only; it does not automatically execute them. The digest protects against corruption only if the catalog itself is trusted; no catalog signing is implemented.

For host testing, `NACTOPUS_ROOT`, `NACTOPUS_RUN`, `NACTOPUS_JQ`, `NACTOPUS_PKG`, and `NACTOPUS_FIRMWARE` override paths and firmware. The target needs `jq`, `tar` with gzip support, `sha256sum` or OpenSSL, and curl. These scripts have not been validated on a NAC device.
