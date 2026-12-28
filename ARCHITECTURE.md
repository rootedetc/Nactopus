# Nactopus architecture

Proposed contracts for Wave 4 `44.07.33.32`. Confirm the paths, IPC permissions and boot ordering on each supported build before deployment.

```text
Applications › Vehicle Apps
  ui/  Qt Quick pages
   ↕   local requests and status snapshots
  daemon/  package manager ── HTTPS ── repo/index.json + archives
   ↕   installed registry, settings, activation markers
  system/  systemd units, bind mounts, independent rescue
```

## Menu integration

Follow the approach in nac-garage's `garage/car/run/garage.sh`. Generate the tile from the unit's own Vehicle Apps pages after matching the firmware and stock file hashes. Keep generated copies under /opt. Bind-mount only the expected pages before the host loads them. Verify each mounted hash and unwind partial mounts in reverse order. A changed or already overlaid page must leave the existing menu alone. Never overwrite factory QML.

## UI and daemon

Garage's `Reader.qml` uses Qt XMLHttpRequest GET and PUT on local file URLs. For Nactopus, use a volatile mailbox under /tmp/nactopus with separate request and daemon-owned response directories. Allow only the HMI account to submit requests. Poll while visible and stop when hidden.

- Send one JSON request at a time, e.g. `{"request_id":"r42","action":"disable","id":"better_camera"}`. Match replies by request ID. A timeout means unknown outcome. Query status before retrying.
- Publish complete snapshots by atomic rename. Ignore incomplete writes, reject malformed or oversized input and deduplicate request IDs. Return progress, outcome, error detail and pending reboot state.
- Accept only known actions and validated IDs and settings. Resolve paths and hooks locally. QML cannot supply commands or download URLs. Serialize mutations and recheck compatibility in the daemon.

## Store and local state

Only refresh and download require networking. Authenticate the catalog against a pinned publisher key before trusting package hashes. Keep the last verified catalog on refresh failure and mark it stale. Never execute an example entry. A digest alone cannot establish publisher identity.

Stage downloads separately. Check the archive digest, safe extraction, manifest agreement and available space before hooks run. Persist installed manifests, icons, hooks, payloads, settings and a transaction journal under /opt/nactopus. Manage reads this registry even if the catalog disappears. Record previous state before changes and commit only after success. On interrupted activation, quarantine the package until cleanup succeeds. Show pending reboot separately from effective state.

## Boot and rescue

Model recovery on nac-garage's `garage/car/run/rescue.sh`. Keep the judge, watcher and persistent records outside the manager update tree.

1. Order the judge before overlay and package activation. Evaluate the previous boot once using a boot ID, health evidence and clean shutdown markers. Missing evidence is inconclusive. If the judge cannot run, skip activation.
2. After two consecutive confirmed failed starts, suppress the Nactopus tile. After three, also suppress all Nactopus-managed package activation. Persist the decision before acting. Leave unrelated modifications alone.
3. Start the watcher independently of the UI. Require sustained HMI health before clearing the failure count. A daemon heartbeat alone cannot detect a black screen.
4. Keep suppression latched across healthy boots. Provide out-of-band status and explicit reset for service access. Never force a reboot or automatically re-enable packages.

Before vehicle trials, simulate interrupted installs, stale replies, mismatched page hashes, two and three failed starts, clean shutdown and recovery with the daemon absent.
