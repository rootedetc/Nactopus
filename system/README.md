# NAC system integration (not yet vehicle validated)

The rescue unit runs before the overlay and daemon. It increments the persistent
`/opt/nactopus/state/boot-count` once per boot. At the start following two
unconfirmed boots it writes `overlay-disabled`; after three it also writes
`tweaks-disabled`. The daemon and every other Nactopus tweak runner must honor
`tweaks-disabled` before applying changes. Existing persistent tweaks need their
own rollback implementation: this guard cannot reverse unknown modifications.

A trusted HMI readiness monitor must call
`/opt/nactopus/system/nactopus-rescue.sh confirm` once the HMI is stable. That
integration is not implemented here. Confirmation resets the counter but never
clears the disable markers. To recover, inspect and correct the cause, then
manually remove the relevant markers in `/opt/nactopus/state/` and reboot.
A normal short power cycle before confirmation counts as an unconfirmed boot.

The overlay uses the Garage pattern: bind-mount a generated replacement of a
stock QML page over the corresponding file below
`/mnt/mmc_ovip/media/datastore/ui/HMIApplications`. It changes no stock file on
disk. `pages/pages.txt` contains one whitespace-separated line per page:
`stock-md5 replacement-md5 relative-stock-path relative-replacement-path`.
Every source and target is checked before mounting. Generate replacements from
the actual stock pages and provide the Nactopus QML and its menu integration;
this repository does not yet supply those pages. Coexistence with other
mounts/modifications is not supported. The mount ledger in `/run/nactopus`
is used for cleanup; do not remove it while the overlay is mounted.

Install from a complete package with `system/install.sh [--no-reboot]`, and
remove with `system/uninstall.sh [--no-reboot]`. The package must contain
`pages/` and executable `bin/nactopusd`. The installer requires the exact
version in `/etc/nactopus-firmware-version` (or `NACTOPUS_FIRMWARE_FILE`) and
checks the reference Applications page checksum. The authoritative device
firmware-version path has not been established; supplying this file is not an
independent firmware attestation. Units require writable `/etc/systemd/system`;
the installer does not remount the system partition. No vehicle deployment,
boot confirmation, rollback of tweaks, or compatibility has been verified.
