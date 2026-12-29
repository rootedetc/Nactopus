# Hosting a Nactopus Repository

Anyone can host a Cydia-style third-party Nactopus source on GitHub (or any HTTPS host) without modifying Nactopus itself. Users add your URL in the **Sources** tab on the car or over SSH.

## 1. Scaffold a repository

```sh
python3 tools/init_repo.py ./my-nactopus-repo \
  --name "My Nactopus Repo" \
  --maintainer "you" \
  --url "https://raw.githubusercontent.com/<user>/<repo>/main/index.json"
```

This creates:

```text
my-nactopus-repo/
├── index.json
├── README.md
├── packages/
│   └── .gitkeep
└── .github/workflows/
    └── validate.yml
```

- `index.json` contains `schema_version: 1`, optional `repo` metadata (`name`, `description`, `maintainer`, `url`), and `packages: []`.
- `.github/workflows/validate.yml` validates `index.json` automatically on every push and pull request.

Push the generated directory to a public GitHub repository.

## 2. Publish a package

Pack your package directory directly into `packages/` and update `index.json` in one step:

```sh
python3 tools/pack_pkg.py /path/to/my_tweak packages/my_tweak-1.0.0.tar.gz \
  --update-index index.json \
  --url https://raw.githubusercontent.com/<user>/<repo>/main/packages/my_tweak-1.0.0.tar.gz
```

`pack_pkg.py` computes the `payload_sha256` and archive `sha256`, sets `"example": false`, and atomically inserts or replaces the entry in `index.json`. Commit and push both files.

Optional metadata fields (`summary`, `changelog`, `screenshots` — up to 4 `https://` URLs — and `icon_url` — `https://` URL) enrich cards and detail sheets in the Store UI. Because NAC Qt5 ships OpenSSL 1.0.2k and cannot negotiate modern GitHub TLS directly, Nactopus fetches remote images on demand via the daemon's static `curl` (`fetch_media`) into an LRU-capped RAM cache at `/tmp/nactopus/img/` (max 2 MB/file, cap 8 files).

See [CREATING_PACKAGES.md](CREATING_PACKAGES.md) for package layout and hook requirements, and [PACKAGE_SPEC.md](PACKAGE_SPEC.md) for the full manifest and catalog format.

## 3. How users add your source

- **On the car touchscreen**:
  Open **Applications › Connectivity › Nactopus › Sources › + Add Source** and enter either the full `index.json` HTTPS URL or the GitHub shorthand:
  - `https://github.com/<user>/<repo>` (auto-expands to `https://raw.githubusercontent.com/<user>/<repo>/main/index.json`)
- **From a PC over SSH**:
  ```sh
  python3 tools/deploy.py source add https://github.com/<user>/<repo>
  ```

## 4. Optional OpenSSL signature verification

To require cryptographic verification of your catalog, sign `index.json` and publish `index.json.sig` right next to it:

```sh
openssl dgst -sha256 -sign repo-private.pem -out index.json.sig index.json
```

Users who want signature enforcement place the corresponding PEM public key at:

```text
/opt/nactopus/etc/keys/<source_id>.pub
```

When that key exists, Nactopus requires a valid detached SHA-256 signature at `<index_url>.sig` before updating `/tmp/nactopus/cache/sources/<source_id>.json`.

## 5. Self-update releases (`nactopus-release.json`)

Nactopus itself checks `NACTOPUS_SELF_UPDATE_URL` (default `https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json`). Generate a reproducible release manifest and archive with:

```sh
python3 tools/build_release.py dist/release \
  --url-base https://github.com/<user>/<repo>/releases/latest/download \
  [--version X.Y.Z] [--changelog "..."] [--include-deps] [--sign-key <pem>]
```

When `--sign-key` is supplied, upload the generated signature alongside the manifest; clients enforce it when `etc/self-update.pub` or `etc/publisher.pub` is installed. Self-update archives allow only `VERSION`, `ui/**`, `daemon/nactopusd.sh`, `daemon/nactopus-pkg.sh`, and optional `etc/ca-bundle.crt`, `bin/curl`, `bin/jq`—never `system/*`, `pages/*`, `etc/sources.json`, `etc/nactopus.conf`, `packages/*`, `config/*`, or `state/*`.

## 6. Source binding & anti-hijack guarantees

- Installed packages remain bound to the `source_id` they were installed from.
- Updates for an installed package are checked **only** against its originating `source_id`, so a third-party repository cannot hijack updates for an official package (or another repository's package) by reusing the same package ID.
- The official source ([rootedetc/nactopus-official-repo](https://github.com/rootedetc/nactopus-official-repo)) defined in `etc/sources.json` is marked **VERIFIED OFFICIAL** and cannot be removed from the UI or daemon. Third-party sources are marked **3RD-PARTY** (`verified: false`).
