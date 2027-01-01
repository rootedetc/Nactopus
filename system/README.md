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
with `tools/make_pages.py <stock-folder> <pages-folder> [connectivity|vehicle|tab]`. The default **Applications › Nactopus** bottom tab embeds the app directly.
After `fetch-stock`, check the stock `TabView` with `tools/deploy.py inspect-stock <stock-folder>`.
For a launcher in an existing tab, use `--tile connectivity` or `--tile vehicle` with `deploy.py`.
Each manifest line is whitespace-separated:
`stock-md5 changed-md5 relative-stock-path relative-page-path program unit`.
The tab generator derives the stock `TabView` id and appended index and calls `switchToTab(...)` so `TabView` activates the tab's loader cleanly. Its Wave 4 `Tab` uses the binary-verified `UiKit 1.0` `Tab` properties directly (`name`, `unloadContentWhenHidden`, `showTabButton`, `asynchronousLoading: false`, `enableTransitions: false`, `contentUrl`) without nesting a second `Loader`.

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

`system/install.sh [--no-reboot] [--reinstall]` expects a package containing
`system/` (the scripts and `systemd/*.service`), `pages/` generated by
`tools/make_pages.py` (including the Nactopus/My Apps page inventory),
`ui/` with `NactopusApp.qml` and assets, and executable `daemon/nactopusd.sh`
plus `daemon/nactopus-pkg.sh`. Optional bundled files are deployed when
present:

- `VERSION` -> `/opt/nactopus/VERSION` (0644, when present)
- `etc/nactopus.conf` -> `/opt/nactopus/etc/nactopus.conf` (0644; parsed by
  the daemon using its configuration allowlist)
- `etc/sources.json` -> `/opt/nactopus/etc/sources.json` (0644; official default source)
- `etc/ca-bundle.crt` -> `/opt/nactopus/etc/ca-bundle.crt` (0644)
- `etc/keys/*.pub` -> `/opt/nactopus/etc/keys/` (0644; public source key pins,
  including the shipped official pin when present)
- `daemon/sources.sh` -> `/opt/nactopus/daemon/sources.sh` (0755, when present)
- `daemon/resolve.jq` -> `/opt/nactopus/daemon/resolve.jq` (0644, when present)
- `bin/curl`, `bin/jq` -> `/opt/nactopus/bin/` (0755)

`tools/deploy.py bundle` collects `daemon/sources.sh`, `daemon/resolve.jq` and
public `etc/keys/*.pub` files into the install bundle and refuses private key
material, non-`.pub` key files, symlinks and special files under `etc/keys`.
`system/install.sh` repeats the key validation before mutating the destination.
No factory pages, firmware images, private keys or device data are distributed.

Install creates `/opt/nactopus` with `etc`, `config`, `packages`,
`bin`, `ui`, `pages`, `daemon`, `system`, and `state` (no `backups/` or
`cache/` directories on NAND, and `repo/index.json` is never copied to NAND);
records `Wave 4` in `/opt/nactopus/wave`; makes `ui/` and `pages/` world-readable
(`chmod -R a+rX`) for `stdOVIPuser`; installs all five systemd units; and
enables them.

Before writing anything, both `system/install.sh` (on the target) and
`tools/deploy.py install` / `setup` (over SSH before upload) probe target
capabilities. The probe checks the required target shell utilities and runs an
RSA-3072 SHA-256 detached sign/verify round trip through the target OpenSSL. A
missing tool or OpenSSL that does not support SHA-256 detached verification is
refused with a clear error and no downgrade to unsigned behavior. For host test
harnesses, `NACTOPUS_OPENSSL` may point `install.sh` at a specific `openssl`
executable; `install.sh` itself performs the probe before any mutation.

### Fresh install and explicit reinstall

An existing `/opt/nactopus` is a hard preflight refusal for a fresh install:
without `--reinstall` the installer explains that packages/configuration must
be backed up and that uninstall removes `/opt/nactopus`, then exits before
writing units or installation files.

`system/install.sh --reinstall` (also exposed as
`tools/deploy.py install --reinstall` and `setup --reinstall`) is the explicit
migration path for an existing installation. It preserves
`etc/sources.json`, `etc/keys` (existing pins are never overwritten; missing
shipped public keys are added), `etc/nactopus.conf`, `packages/`, `config/`,
`state/`, and any existing `hardware`/`wave` values. It updates code and unit
files (`system/`, `daemon/`, `ui/`, `pages/`, `bin/`, `VERSION`, `firmware`,
`etc/ca-bundle.crt` and the five systemd units) through a staged, recoverable
code swap:

- New code is staged under `/opt/nactopus/.nactopus-reinstall-stage` and
  old components are kept in `.nactopus-reinstall-old` with a persistent
  `.nactopus-reinstall-journal` before any component is moved.
- New systemd units and `etc` additions are backed up in
  `.nactopus-reinstall-meta` and restored on failure.
- On any error or signal the EXIT trap restores old code, old unit files and
  old etc state, leaving persistent packages/config/state untouched. A
  successful swap removes the journal first as the commit point, then cleans
  internal temporary directories.
- If the process is killed mid-swap, the next installer invocation sees the
  journal, restores the old code/units/etc before validating the new bundle,
  and cleans up; rescue remains independent and does not require the daemon.
- Existing unit files/links are replaced safely on reinstall; fresh install
  still refuses any pre-existing unit path before mutation.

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
removes the units and their activation links, reloads systemd, warns that
packages/configuration/sources/state are being removed, then removes
`/opt/nactopus`, `/tmp/nactopus` and `/run/nactopus`.

### Current 0.1.0 reinstall and self-update policy

The current 0.1.0 installer is the safe migration path when a release requires
generated-page or overlay changes that the self-update archive format cannot
regenerate safely. Reinstall-required is the fail-closed default; only an
explicit allow-self-update release is eligible for an in-place update. A
reinstall-required manager release is marked `requires_reinstall=true` with
explicit setup instructions and carries a root `REINSTALL_REQUIRED.txt` guard
for older clients. The current runtime refuses before archive download and a
legacy runtime rejects the archive guard before any swap, leaving packages,
sources, configuration, state, generated pages, overlay scripts, and factory
files untouched. Manager self-update also fails closed on trust: both
`check-self-update` and `self-update` require a readable provisioned pin
(`etc/self-update.pub`, `etc/keys/nactopus.pub` or `etc/publisher.pub`) and a
valid detached OpenSSL signature, and refuse before archive download or any
mutation when the pin is missing or the signature is bad/missing. The guard remains necessary for historical clients even when
the current release does not require reinstall. The in-place self-update
allowlist remains closed to `system/*`, `pages/*`, `etc/sources.json`,
`etc/nactopus.conf`, `etc/keys/**`, `packages/*`, `config/*`, `state/*` and the
guard; only the agreed helper files (`daemon/sources.sh` and
`daemon/resolve.jq`) join the existing UI/daemon allowlist.

To install or migrate an existing installation to the current 0.1.0 release,
keep an off-device backup of packages, sources, keys and configuration, then
run the 0.1.0 full installer with `--reinstall`:

```sh
python3 tools/deploy.py install --reinstall stock/
# or from the installation dir on the target:
sh system/install.sh --reinstall --no-reboot
```

Reinstall preserves user sources, pinned keys, configuration, installed
packages, package settings and rescue/state markers while swapping code and
units recoverably. `system/uninstall.sh` remains the clean-slate path and
removes `/opt/nactopus` including packages, configuration, sources, keys and
state. Refusal tests verify that self-update and existing-destination installer
refusals preserve sentinel packages/configuration and all other persistent
files.

## Unverified Wave 2 observations to check on Wave 4

These are Wave 2 observations from `lloesche/nactwin`, **not** verified Wave 4 facts; verify them on Wave 4 before relying on them:

- LUC boot cgroup throttling (`cpu:/luc` vs `cpu:/system` shares during boot).
- `usb+` outbound TCP `--connlimit-above 10` firewall rule and loopback DLT TCP `3490` rejection.
- EGLIBC 2.11 + `lld` `.ARM.exidx` linker caveat if native ARMv7 Rust/`lld` shared libraries are ever built.

No vehicle deployment, boot confirmation, rollback of tweaks, or compatibility
has been verified.
