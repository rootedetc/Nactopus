# NAC system integration (not yet vehicle validated)

## Boot rescue and watcher

The five units use `DefaultDependencies=no` and skip startup when
`/run/prohibit_service_start` exists. The stock boot can continue if Nactopus
fails. No unit requires the asynchronous /opt or media mounts. Rescue waits
up to 10 seconds for its script, exits early if /opt is mounted without it,
and has a 15-second systemd timeout. The overlay waits up to 10 seconds
for its data within a 30-second timeout. It requires a counted boot and
skips mounting when `overlay-disabled` exists.

`nactopus-rescue.service` runs `nactopus-rescue.sh start` before the overlay
and daemon. It counts one boot per kernel start, using `/run/nactopus/boot-counted`
to make `start` idempotent. It also writes a boot identifier to
`/run/nactopus/boot-id` (the kernel `/proc/sys/kernel/random/boot_id`, or a
timestamp/PID fallback when unavailable) so higher layers can clear
`REBOOT_PENDING` markers on a new boot.

`nactopus-rescue-watch.service` runs `nactopus-rescue.sh watch`. It writes the
`clean-shutdown` marker on `TERM`/`INT`. It confirms the boot only after uptime
is at least `NACTOPUS_GOOD_SECONDS` (default 60), the NAC has created
`/tmp/uifwk.internalapp.runup_complete`, and the PIDs of `UIFwkMasterProcess`
plus each program listed in `pages/pages.txt` (default `InternetApplication`)
have been stable for `NACTOPUS_STABLE_SECONDS` (default 20). Confirmation resets
`boot-count` to 0 but never clears the disable markers.

On `start`, the previous `boot-count` is `n`. If the last boot wrote
`clean-shutdown`, the start reason (`run_rsn=` in `/proc/cmdline`) is not
10/11/12/13 (10-12 self-restart, 13 knob-held reset), and the number of critical
HMI `RECOVER:` lines in `/var/lib/systemd/system_status.txt` did not increase,
`n` is decremented (floor 0). This keeps normal dark-screen unlocks and short
clean shutdowns from tripping rescue. The critical `RECOVER:` units are
`wayland`, `ovip-sys-hmi-uifwkmasterprocess`, `ovip-sys-hmi-uifwkappprocess`,
and `ovip-sys-conn-internet-app`. A missing log counts as zero. An unreadable
log leaves the count unknown and prevents a clean-shutdown discount.

If `n >= 2`, the next boot writes `overlay-disabled`; if `n >= 3` it also writes
`tweaks-disabled`. The daemon and every Nactopus tweak runner must honor
`tweaks-disabled` before applying changes. Existing persistent tweaks need
their own rollback implementation: this guard cannot reverse unknown
modifications. `nactopus-rescue.sh status` reports `boot-count`,
`overlay-disabled`, `tweaks-disabled`, `boot-counted`, and `clean-shutdown`.
`nactopus-rescue.sh reset` clears the counters and markers but never
automatically re-enables packages; inspect the cause first.

## Page overlay

The overlay follows the Garage pattern: bind-mount a generated replacement of a
stock QML page over the corresponding file below
`/mnt/mmc_ovip/media/datastore/ui/HMIApplications`. It changes no stock file on
disk. Generate replacements and `pages/pages.txt` from the actual stock pages
with `tools/make_pages.py <stock-folder> <pages-folder> [connectivity|vehicle|tab]`
(default placement: **Applications › Connectivity**; `vehicle` uses an MD5-verified
anchor; `tab` appends a dedicated `Nactopus` tab and requires confirming
`INTERNET_0006SkinLogic.qml`'s `TabView` structure after `fetch-stock` with
`tools/make_pages.py inspect <stock-folder>` or `tools/deploy.py inspect-stock <stock-folder>`).
Each manifest line is whitespace-separated:
`stock-md5 changed-md5 relative-stock-path relative-page-path program unit`.

Every source and target checksum is verified before mounting, and each mount is
recorded in `/run/nactopus/mounts` before it is created so an interruption can
be unwound. `overlay.sh stop` unmounts in reverse manifest order after
rechecking that the mountpoint still contains the verified replacement. On startup the overlay
creates `/tmp/nactopus` (0755) and a writable `/tmp/nactopus/broken` marker file
so QML `Loader.Error` can report failures even when the daemon is down.
Coexistence with other mounts/modifications is not supported; do not remove the
mount ledger while the overlay is active.

The overlay rejects symlinks at the marker and its parent directory. If a
checksum differs, stop checks the mount table. An unresolved mount or failed
unmount leaves the ledger intact and returns failure for a later retry.

## Live crash guard

`nactopus-guard.service` runs `overlay.sh guard` while the ledger is nonempty.
Every two seconds (`NACTOPUS_GUARD_SLEEP`) it checks the broken marker and
manifest programs, defaulting to `InternetApplication`. A nonempty marker
uncovers stock pages and writes `guard:broken` to `state/overlay-disabled`.
A previously observed process disappearing triggers the same unmount and
increments `state/guard-crashes`. A PID replacement also counts if critical
recoveries increased since guard startup. The second crash persists
`guard:crash` in the disable marker. Rescue reset clears the crash counter.
TERM and INT end monitoring without recording a crash.

## Install, bundle layout, and uninstall

`system/install.sh [--no-reboot]` expects a package containing `system/` (the
scripts and `systemd/*.service`), `pages/` generated by `tools/make_pages.py`,
`ui/` with `NactopusApp.qml` and assets, and executable `daemon/nactopusd.sh`
plus `daemon/nactopus-pkg.sh`. Optional bundled files are deployed when
present:

- `etc/nactopus.conf` -> `/opt/nactopus/etc/nactopus.conf` (0644; parsed by
  the daemon using its configuration allowlist)
- `etc/sources.json` -> `/opt/nactopus/etc/sources.json` (0644; official default source)
- `etc/ca-bundle.crt` -> `/opt/nactopus/etc/ca-bundle.crt` (0644)
- `bin/curl`, `bin/jq` -> `/opt/nactopus/bin/` (0755)
- `repo/index.json` -> `/opt/nactopus/cache/sources/official.json` and `/opt/nactopus/cache/index.json` (0644, only if absent)

Install creates `/opt/nactopus` with `etc`, `cache`, `config`, `packages`,
`backups`, `bin`, `ui`, `pages`, `daemon`, `system`, and `state`; records
`Wave 4` in `/opt/nactopus/wave`; makes `ui/` and `pages/` world-readable
(`chmod -R a+rX`) for `stdOVIPuser`; installs all five systemd units; and
enables them.

Firmware `44.07.33.32` is accepted from any of: the version file
`/etc/nactopus-firmware-version` (or `NACTOPUS_FIRMWARE_FILE`), a `BUILD_ID=`
line in `/etc/os-release` equal to `44.07.33.32` or followed by a suffix
starting with `_` or `-` (quotes stripped), or
`NACTOPUS_FIRMWARE=44.07.33.32`. The reference stock
`INTERNET_0006SkinLogic.qml` MD5
`0a06510926c00a3d4c36e57f58a03e47` is still enforced.

Writes and removals under `/etc/systemd/system` go through a `writable` helper.
On a real device (`NACTOPUS_ROOT` empty), if `/` is mounted `ro` in
`/proc/mounts`, it remounts `/` `rw` to update both unit files and activation links in
`oip-cpi-mandatory.target.wants/`. The scripts verify the changes and restore
and verify `ro` before `daemon-reload`. Exit traps retry restoration on failure. For tests, `NACTOPUS_ROOT`, `NACTOPUS_PROC`, `NACTOPUS_SYSTEMCTL`,
and `NACTOPUS_TEST_MODE=1` point the scripts at a temporary root and stubbed
tools without requiring root.

`system/uninstall.sh [--no-reboot]` stops all five services, retries overlay
removal and aborts deletion on failure. It attempts to disable enabled packages,
removes the units and their activation links, reloads systemd, then removes
`/opt/nactopus`, `/tmp/nactopus` and `/run/nactopus`.

No vehicle deployment, boot confirmation, rollback of tweaks, or compatibility
has been verified.
