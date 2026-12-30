# Nactopus Publisher Workflow

This directory contains the sample caller workflow (`publish.yml`) for a package
repository that publishes Nactopus v1 catalogs through GitHub Releases. Signing
is optional: releases are unsigned by default (no keys required), still carry
`SHA256SUMS`, and can optionally be signed with an RSA-3072 key supplied through
`NACTOPUS_SIGNING_KEY_PEM`.

The reusable composite action lives at the root of the Nactopus checkout
(`action.yml`) and runs `tools/publish.py`. Pin it by **full commit SHA**:

```yaml
uses: rootedetc/Nactopus@<full 40-character reviewed commit SHA>
```

## Complete caller workflow

Copy `publish.yml` to `.github/workflows/publish.yml` and replace the action
SHA and package list. The essential shape:

```yaml
name: Publish Nactopus Packages

on:
  push:
    tags: ["v*"]
  workflow_dispatch:
    inputs:
      dry_run:
        type: boolean
        default: true

permissions:
  contents: read

jobs:
  dry-run:
    if: github.event_name == 'workflow_dispatch'
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683
        with: {ref: "${{ github.ref }}", fetch-depth: 0}
      - run: test "$(git rev-parse HEAD)" = "$(git rev-parse "refs/tags/${GITHUB_REF_NAME}^{commit}")"
      - uses: rootedetc/Nactopus@<full 40-character reviewed commit SHA>
        with:
          packages: '["packages/base", "packages/hello"]'
          tag: ${{ github.ref_name }}
          changelog: CHANGELOG.md
          dry_run: 'true'

  publish:
    if: github.event_name == 'push'
    environment: release             # protected environment: required reviewers
    permissions:
      contents: write                # only this protected job may write
    runs-on: ubuntu-latest
    concurrency:
      group: nactopus-publish-${{ github.repository }}
      cancel-in-progress: false
    steps:
      - uses: actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683
        with: {ref: "${{ github.ref }}", fetch-depth: 0}
      - run: test "$(git rev-parse HEAD)" = "$(git rev-parse "refs/tags/${GITHUB_REF_NAME}^{commit}")"
      - uses: rootedetc/Nactopus@<full 40-character reviewed commit SHA>
        with:
          packages: '["packages/base", "packages/hello"]'
          tag: ${{ github.ref_name }}
          changelog: CHANGELOG.md
          dry_run: 'false'
          initial_release: 'false'
          release_published: 'false'
          draft_only: 'false'
        env:
          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}
          # Empty when unset -> unsigned assets + SHA256SUMS (no key required).
          NACTOPUS_SIGNING_KEY_PEM: ${{ secrets.NACTOPUS_SIGNING_KEY_PEM }}
```

Configure the GitHub `release` environment with required reviewers.
`NACTOPUS_SIGNING_KEY_PEM` is optional: leave it unset (or empty) for unsigned
releases, or store an RSA-3072 private key PEM as an **environment secret** to
sign. If nonempty, the key must be valid RSA-3072 or the publisher fails; a
previous signed catalog cannot silently downgrade to an unsigned release.
`GH_TOKEN` and `NACTOPUS_SIGNING_KEY_PEM` are never action inputs; the publisher
reads them only from the process environment. The dry-run job and publisher
tests run with `contents: read` and without either secret.

## Inputs and outputs

| Input | Default | Meaning |
| --- | --- | --- |
| `packages` | required | JSON array of relative package source directories. Must be the complete snapshot in the checkout, including unchanged packages. |
| `tag` | required | Existing `vX.Y.Z` tag; also identifies the catalog release. |
| `changelog` | required | Relative Markdown file with `## vX.Y.Z` and one `### ID X.Y.Z` section per selected package. |
| `dry_run` | `true` | Build and verify locally; no network and no `GH_TOKEN`. Signs only when `NACTOPUS_SIGNING_KEY_PEM` is set; otherwise unsigned with `SHA256SUMS`. |
| `initial_release` | `false` | Explicitly allow publishing when no prior verified catalog exists. |
| `release_published` | `false` | Verify/attach to an existing published release without rewriting its metadata or assets. |
| `draft_only` | `false` | Upload and verify assets on a retained draft without publishing or changing latest. Requires `dry_run: 'false'`; conflicts with `release_published` and `--mode draft`. |

Outputs: `catalog_path`, `assets_dir`, and `release_url` (empty for dry runs and
draft-only runs).

## Local usage

Dry-run the same code used by CI (no publishing and no network). This unsigned
command needs no signing key and writes archives, `nactopus.json` and
`SHA256SUMS`:

```sh
python3 tools/publish.py \
  --repo-root . \
  --packages '["packages/base","packages/hello"]' \
  --tag v1.0.0 \
  --changelog CHANGELOG.md \
  --repository OWNER/REPO \
  --initial-release \
  --assets-dir dist/publish
```

To test optional signing locally, set `NACTOPUS_SIGNING_KEY_PEM`; when set it
must be a valid RSA-3072 private key PEM or the command fails. Signed output
adds `nactopus.json.sig` and `publisher.pub` and includes them in
`SHA256SUMS`.

For live publishing, provide `GH_TOKEN` only through the protected environment
and pass `--no-dry-run` (or `--dry-run false`). Adding the optional key signs
releases; omit it for unsigned releases:

```sh
GH_TOKEN=... \
python3 tools/publish.py \
  --repo-root . \
  --packages '["packages/base","packages/hello"]' \
  --tag v1.0.0 \
  --changelog CHANGELOG.md \
  --repository OWNER/REPO \
  --no-dry-run

# Signed live publication:
GH_TOKEN=... NACTOPUS_SIGNING_KEY_PEM="$(cat signer.pem)" \
python3 tools/publish.py \
  --repo-root . \
  --packages '["packages/base","packages/hello"]' \
  --tag v1.0.0 \
  --changelog CHANGELOG.md \
  --repository OWNER/REPO \
  --no-dry-run
```

For `--draft-only` (or `draft_only: true`), also pass `--no-dry-run`; the
publisher creates or resumes the draft, uploads assets, verifies the
authenticated draft downloads, and stops without publishing or changing
latest. `--draft-only` conflicts with `--release-published`, `--mode draft`,
and `dry_run=true`.

Use `--initial-release` only for the first catalog release. If a previous
verified catalog exists, omit it; the publisher verifies prior checksums (and
the prior signature when present), version ordering and unchanged archive
bytes before creating a draft. If a prior catalog was signed, a new release
must also be signed; omitting the key fails instead of silently downgrading to
unsigned. If a draft from an interrupted run exists, an identical owned draft
is resumed and missing assets are uploaded; collisions and published releases
are rejected unless `--release-published` is used for an existing published
release.

## Optional signing key and fingerprint

No key is required by default. When `NACTOPUS_SIGNING_KEY_PEM` is provided it
must be RSA-3072; invalid or malformed keys fail instead of falling back to
unsigned output. Export the public PEM and display the fingerprint exactly as
consumers compute it:

```sh
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 -out signer.pem
chmod 600 signer.pem
openssl pkey -in signer.pem -pubout -out publisher.pub
openssl pkey -pubin -in publisher.pub -outform DER | openssl dgst -sha256
```

For signed releases the publisher displays the same 64-lowercase-hex SHA-256
fingerprint (DER SubjectPublicKeyInfo) and publishes `publisher.pub` alongside
the detached binary signature `nactopus.json.sig`. Temporary private-key files
live in a 0700 temporary directory with mode 0600 and are removed in cleanup
handlers. Unsigned releases publish no signature or public key but always keep
`SHA256SUMS`; consumers keep unsigned catalogs browse-only until a key is
deliberately pinned. Signing authenticates a publisher; it gives no sandbox or
isolation from package hook code, which runs with system privileges on the
device. Keep `nactopus-release.json` (the manager self-update manifest) in a
separate release/asset set.
