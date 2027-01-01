> [!NOTE]
> **Archived document.** This is a pre-implementation release checklist and integration plan superseded by the live documentation. See the [docs index](../README.md) for current guides and specifications.

# First public release

This is a release checklist and proposed integration contract. Every gate below blocks publication. The working tree identifies itself as **0.1.0**. It already contains changes to the store, notifier, daemon, packaging, deployment, overlay, tests and screenshots. Capture the starting diff and untracked file list before assigning work. Preserve those edits and run the baseline tests below before changing behavior. Record failures separately. Emulator screenshots with demo, fixture or simulated updates prove layout only; host-local results and physical NAC evidence must be recorded separately.

Ship one manager and one generic package workflow in this checkout. Publishers keep their own code and release assets on GitHub. No adapters, extra branch or repository, backend, mirrors or repairs to upstream releases. No factory pages, firmware, private keys or device data in distribution.

## Integration decisions and ownership

Before parallel work, the integrator records the release version, supported firmware and tested hardware matrix, actual official catalog URL and independently confirmed key fingerprints, signing custodians, supported target OpenSSL build, SDK Python/dependency versions and pinned action revision. Resolve the different URLs in etc/sources.json and repo/index.json explicitly. The latter contains display fixtures. Never promote it as a live feed. Confirm the launcher location in the stock page, target Qt imports, RAM and persistent space budgets on device. Reject publication if any required decision or measurement is missing.

Adopt the wire formats and policies below as one unit. Freeze passing and failing JSON fixtures first. Any proposed change requires integrator approval and producer and consumer fixture updates together. DeepSeek workers share the current checkout. Each edits only its row, including new files. Send changes needed elsewhere as interface requests to the owner.

| Owner | Exclusive writes | Handoff |
| --- | --- | --- |
| Integrator | VERSION, CHANGELOG.md, schemas/**, tests/fixtures/**, tests/test_tools.py, tools/build_release.py, release CI and final assembly | Freeze schemas, golden vectors, packaging allowlists and clean install inventory |
| SDK | tools/nactopus.py, tools/init_pkg.py, tools/pack_pkg.py, tools/sdk/**, examples/**, tests/test_sdk.py | Compiled manifests and reproducible archives |
| Publisher | action.yml, tools/publish.py, tools/init_repo.py, .github/workflows/publisher-test.yml, tests/test_publish.py | Downloadable draft fixture and signed catalog |
| Sources | daemon/sources.sh, etc/sources.json, etc/nactopus.conf, etc/keys/**, tests/test_sources.sh | Normalization, onboarding, verified snapshots and errors |
| Transactions | daemon/nactopus-pkg.sh, daemon/resolve.jq, tests/test_daemon.sh, tests/test_resolver.sh | Include source helper, implement CLI, plans, staging and recovery |
| IPC | daemon/nactopusd.sh, tests/test_ipc.sh | Queue, request validation, snapshots and worker supervision |
| Store | ui/NactopusApp.qml, ui/NactopusTheme.js, ui/UpdateNotifier.qml, ui/components/**, tests/test_ui.js | Store, sources, approval and settings UX |
| Launcher | ui/MyApps.qml, ui/AppHost.qml, tools/make_pages.py, tests/test_launcher.py | Generated page integration and app lifecycle |
| System | system/**, tools/deploy.py, tools/fetch_deps.py, tests/test_system.sh | Install, migration, dependencies, overlay and rescue |
| QA and docs | README.md, ARCHITECTURE.md, docs except this file, daemon/README.md, ui/README.md, tests/acceptance/** | Run evidence, screenshots and clean-room guides |

Integrate in order. Freeze fixtures, then run SDK → publisher → source verification against the same bytes. Connect resolver → IPC → UI against recorded snapshots. Join launcher and deployment on the generated page. Finally exercise the assembled distribution. One owner runs shared emulator/device sessions at a time. Review the final diff against the captured baseline for unrelated edits.

## Author contract

Provide a pinned SDK environment and these commands from a publisher checkout. All paths resolve relative to the package root. Fail nonzero with file, field and reason. Validation and build never execute publisher code.

```sh
nactopus init hello --type app
nactopus validate hello
nactopus build hello --out dist
nactopus test hello
```

Generate package.yml, payload/icon.png, an app entry for app templates, sample settings and a test. Also accept --type utility for a hook-free starting point. Use safe YAML with duplicate keys, aliases, custom tags, unknown fields and implicit type coercions rejected. Example input follows.

```yaml
id: hello
name: Hello
version: "1.0.0"
author: Example
description: Show a local greeting.
category: app
firmware: ["44.07.33.32"]
entrypoint: payload/Main.qml
settings:
  - {key: friendly, label: Friendly greeting, type: toggle, default: true}
```

Compile to the existing PACKAGE_SPEC.md v1 archive. Default icon to payload/icon.png, hardware, conflicts and settings to empty arrays and requires_reboot to false. Map settings to settings_schema. Keep toggle, integer slider and select validation identical in SDK, daemon and QML. Pass through summary, screenshots, icon_url and changelog under existing rules. Accept optional root install.sh, enable.sh, apply.sh, disable.sh and uninstall.sh. Generate executable POSIX no-ops for omissions. Preserve the existing five-hook lifecycle, working directory, read-only NACTOPUS_CONFIG JSON, offline operation, timeout and process-tree cleanup. Hooks run with system privileges. Document that signing authenticates a publisher and gives no isolation.

Add optional manifest fields with identical YAML spelling and semantics. Omit absent fields on the wire and apply defaults only after exact catalog comparison.

| Field | Contract |
| --- | --- |
| entrypoint | Regular .qml file below payload/ for apps only. Required for new SDK apps. Legacy packages without it remain manageable and have no launcher tile |
| depends | Array of unique objects such as `{"id":"base","version":">=1.2.0,<2.0.0"}`. Default empty. Resolve within the same source |
| lockstep | Array of direct dependency IDs requiring equality with the declaring package version in addition to depends. Default empty |
| min_manager | Inclusive numeric version floor, default 0.0.0 |

Use existing ID rules. Versions are three unsigned decimal components, each 0–2147483647, compared numerically. Emit canonical decimals. Constraints are comma-separated AND terms with exactly one of =, >, >=, <, <= and a full version per term. Reject spaces, ranges with no solution, wildcards, suffixes, self references and duplicates. Keep firmware strings opaque. Include vectors for 1.10.0 versus 1.9.9 and boundary equality.

Build dist/ID-VERSION.tar.gz with stable paths, modes, order, owner and timestamps, plus dist/ID-VERSION.json containing the embedded manifest. Reuse the v1 payload hash algorithm. Reject unsafe paths, links, special files, duplicates, oversized expansion and undeclared members before extraction. Test in a disposable isolated root with synthetic config and no host/device access. Require explicit isolation support or fail. Exercise lifecycle twice, invalid settings and hook failure. Ship runnable examples for a QML app, configurable utility with reversible hooks and a two-package lockstep bundle. Use synthetic data only.

## One reusable GitHub publisher

Expose a composite action at the repository root, pinned by full commit SHA. Inputs are packages (JSON array of relative directories), tag (existing v-prefixed release version), changelog (relative Markdown file), and dry_run (default true). Read GH_TOKEN and NACTOPUS_SIGNING_KEY_PEM only from the protected release job environment. Outputs are catalog_path, assets_dir and release_url (empty for dry runs). Use the same tools/publish.py locally and in CI. Document a complete caller workflow. Grant contents write only to the protected publishing job. Never expose secrets to pull requests, hooks or publisher tests.

1. Check out the exact tagged commit. Validate every selected directory, unique IDs and asset names. Require a complete source snapshot including unchanged packages. Tag version identifies the catalog release. Package versions come from YAML independently. Require a matching Markdown heading `## vX.Y.Z` for release notes and `### ID X.Y.Z` sections for each package under it. Convert each nonempty section to a current {version,notes} changelog entry before building, preserving older notes. Reject contradictory metadata, version regression and changed archive bytes at an existing ID/version against the prior verified catalog. Require explicit initial publication when no prior release exists.
2. Build twice and compare bytes. Generate nactopus.json as UTF-8 v1 catalog with schema_version 1, repo metadata and packages sorted by ID. Copy every manifest field, rename sha256 to payload_sha256, set example false, sha256 to compressed digest and url to https://github.com/OWNER/REPO/releases/download/TAG/ID-VERSION.tar.gz. Include all archives, nactopus.json and SHA256SUMS covering the other assets. When signing is configured, also include nactopus.json.sig and publisher.pub; unsigned releases omit both. Keep manager nactopus-release.json entirely separate.
3. When signing is configured, sign exact catalog bytes using OpenSSL dgst -sha256 -sign with RSA-3072 and binary detached signature. Export PEM public key and display SHA-256 of DER SubjectPublicKeyInfo as 64 lowercase hex digits. Protect temporary key files with mode 0600 and cleanup traps. Dry runs use disposable test keys and local fixtures only. Independently verify any signature, checksums, archive structure, manifest parity, references and dependency closure through consumer code.
4. Create a draft, upload assets, download them through authenticated draft asset endpoints and verify again. Publish as latest stable only after all checks pass. Serialize releases per repository. Resume only an identical owned draft, reject collisions and never overwrite published assets. On failure retain the draft and report the failed asset. Confirm anonymous latest and tagged downloads resolve to the validated bytes. If public verification fails, stop announcements and flag the source unavailable. Never rewrite another publisher's release.

## Discovery, trust and cache

Accept owner/repo and bare HTTPS GitHub repository URLs with optional trailing slash or .git. Normalize to https://github.com/OWNER/REPO/releases/latest/download/nactopus.json. Validate exactly two safe GitHub path segments and reject credentials, query, fragments, encoded separators and traversal. Deduplicate GitHub identities case-insensitively. Preserve saved source IDs, explicit HTTPS JSON URLs, raw index.json feeds, existing GitHub shorthand behavior for stored records and v1 catalogs. Migrate stored shorthand using the old normalizer before enabling new input rules. Never guess a branch or silently fall back after failure.

Offer the bundled sources, **Sources › Discover** and manual **Add Source** by keyboard or pasted URL. Discover reads the validated `sources-directory.json` directory into RAM; selecting **Add** prefills the URL and automatically starts **Check Source**, but does not add or trust the source by itself. Review the canonical location, publisher, package count and verification status before saving. A verified signed source shows **Verified publisher** and uses **Add Source** after review. An unsigned third-party source shows **Not verified**, a plain-language warning and the single explicit **Add Source Anyway** action; **Back** adds nothing, and an unconfirmed unsigned source remains browse-only. The secondary **Advanced** page is only for a publisher-supplied verification code. For GitHub fetch sibling publisher.pub and nactopus.json.sig. For explicit URLs use sibling publisher.pub and append .sig to the catalog URL. Support manual PEM provisioning for legacy feeds outside the normal touch flow. Signed confirmation uses the preview token and fingerprint; compare the fingerprint with an independent publisher channel when independent verification is required. Pin under etc/keys/SOURCE_ID.pub atomically. Ship any official pin through trusted installation. Derive verification from actual signature checks, never a remote flag or directory listing. Reject key changes until deliberate re-enrollment with independent verification. Preserve installed source bindings across disable, removal and re-add. Never transfer an ID to a different origin. Protect official identity and separate manager trust.

Use bounded static curl with CA validation, HTTPS-only redirects, timeouts and size limits. Report invalid_input, offline, timeout, tls, not_found, rate_limited, http, too_large, invalid_catalog, unsigned, key_changed and bad_signature separately with HTTP status when available, retry advice and sanitized detail. Honor Retry-After. A missing latest asset should name nactopus.json and suggest checking the publisher's release or entering an explicit catalog URL. Retry a mismatched latest catalog/signature pair once as a unit. Never bypass verification.

Validate each source independently into a temporary RAM file, atomically replace /tmp/nactopus/cache/sources/ID.json on success and rebuild /tmp/nactopus/cache/index.json from enabled sources. Keep last good data visibly stale on failure, exclude stale data from new installs and updates, retain offline installed management. Show last success, last attempt and per-source errors, including empty cache after reboot. Invalidate source checks on catalog or pin change. Preserve daemon-only media fetching, eight-file LRU and 2 MiB per image. Keep package download and expansion limits at 32 MiB each and preflight aggregate space.

## Transaction and IPC contract

Keep existing file IPC, request IDs, status fields and actions compatible. Add these request shapes and expose results under snapshot.last_result with matching id, ok boolean, code, message and data object. Use opaque single-use tokens bound to request inputs, source digest, pin, installed state and boot. Expire after five minutes. Recheck under the mutation lock.

```json
{"id":"r1","action":"source_preview","url":"owner/repo"}
{"id":"r2","action":"source_add","url":"owner/repo","preview_token":"opaque","fingerprint":"64hex"}
{"id":"r3","action":"source_add","url":"https://example.invalid/catalog.json","preview_token":"opaque","trust_unsigned":true}
{"id":"r4","action":"plan","operation":"install","pkg":"hello","source_id":"demo"}
{"id":"r5","action":"apply_plan","plan_token":"opaque"}
{"id":"r6","action":"fetch_directory"}
```

`source_preview` data contains preview_token,url,name,count,fingerprint,verified and the applicable trusted_unsigned/install_allowed state. Plan data contains plan_token,steps,requires_reboot,warnings. Each step has action,pkg,source_id,from_version,to_version,reason with null for absent versions. Operations are install, update, update_all, enable, disable and uninstall. Omit pkg and source_id for update_all. Add stale,last_success,last_attempt,error_code,http_status to source rows, with UTC timestamps or null. Add launchable,entrypoint to installed rows. Existing mutation and enqueue paths must use the same planner and refuse unapproved additional changes with confirmation_required. Return stale_plan on drift. Never accept a client-supplied path or step list.

1. Solve all roots together against installed manifests and one current candidate per source/ID. Prefer satisfying installed dependencies, then the current candidate. Intersect all constraints including reverse dependents. Backtrack deterministically by ID. Reject missing versions, cycles with path, cross-source ID collisions, implicit downgrades and either-direction conflicts. Expand lockstep updates in both directions. Check running manager floor, exact firmware and any matching detected hardware tag for restricted packages. Unknown hardware fails restricted matches. Return the blocking ID, required and available versions and remedy. Keep manager update separate and replan after restart.
2. Show ordered changes and reasons before approval. Install disabled, enable prerequisites first, preserve enabled state on update. Block disable/removal while required by enabled/installed dependents respectively. Never silently remove conflicts. Deduplicate queue entries, serialize graph mutations and cancel safely before commit. Update All uses one approved graph.
3. Stage and authenticate every archive before hooks. Verify full archive hash, embedded manifest parity and payload tree. Check space for staging, old files and configs. Merge defaults with valid existing values by key. Show removed or incompatible settings and require approval before reset. Reject unknown submitted keys. Snapshot files, state, config and reboot flags in RAM. Disable dependents first, install prerequisites first, then restore activation and apply settings. Commit only after every step succeeds.
4. On failure unwind completed steps in reverse, restore snapshots and reapply old settings. Quarantine failed recovery and affected dependents, expose the cause and rescue steps. Keep a minimal persistent in-progress marker before mutation. After power loss RAM rollback is unavailable. Guard startup against activation of an incomplete graph, enter safe mode and require verified repair or removal. Clear the marker only after consistent state. No persistent backup archives or logs. Test boot-ID reboot tracking, hook timeouts including children, manager failure and independent rescue with daemon absent.

## Store and native My Apps

Preserve current Store, Installed, source management, search keyboard, detail sheets, dynamic settings, progress queue and startup notifier. Keep the redesigned Add Source **Check Source** flow and the Discover directory shortcut, including **Verified publisher**, **Not verified**, the single **Add Source Anyway** action, the secondary **Advanced** page and stale-check handling. Exercise real target Qt with long translations, plain-text untrusted metadata, broken images, empty/offline lists, rapid taps, scrolling versus selection, sheet stacking, back navigation and focus restoration. Keep selection stable by source and ID across refresh. Prevent duplicate requests, stale results, stuck busy states and modal overlap. Skip for Now dismisses the prompt. Update All excludes reinstall-only manager releases. Show actionable reinstall instructions and persistent pending reboot state.

Generate My Apps inside the native Applications experience beside Nactopus using tools/make_pages.py and the existing checksum-gated overlay. Preserve connectivity, vehicle and tab placements. Use a single shared MyApps.qml model from installed rows. List only enabled, compatible, healthy app packages with validated local entrypoints. Resolve the path from the installed root and ID, reject links and escapes. AppHost.qml loads one local component from a leased, read-only, content-addressed RAM mirror whose generation covers every package file, so relative QML/JS imports also invalidate after updates without per-launch NAND writes. It supplies read-only settings via a copy and a closeRequested() signal from the app. Unload on back, disable, update, removal or error. Restore native focus and show a useful empty/error state. Demonstrate launch offline and return without restarting HMI. Explain that arbitrary QML is trusted code.

Deploy new helpers, keys and UI through full setup. Verify stock checksum, overlay inventory, ownership and uninstall cleanup. Keep rescue independent. New manager builds default to requires_reinstall=true with explicit setup instructions and REINSTALL_REQUIRED.txt for older clients; `check-self-update` and direct `self-update` fail closed before an in-place swap — they require a readable provisioned manager pin (`etc/self-update.pub`, `etc/keys/nactopus.pub` or `etc/publisher.pub`) and a valid detached OpenSSL signature, refusing before archive download or any mutation when the pin is missing or the signature is bad/missing — and `update_all` does not queue that manager release. `--allow-self-update` is an explicit opt-in only for a certified in-place archive that needs no page/overlay migration. Preserve the existing in-place allowlist and test refusal before mutation. Preserve user sources, pins, installed packages and settings through reinstall. No public release or manager-update URL is published yet.

## Evidence required to ship

Run from the checkout root in the pinned environment. The first four commands are the existing baseline. Add the remaining suites under the owners above. CI must fail on missing suites or skipped mandatory scenarios.

```sh
python3 tests/test_tools.py
sh tests/test_daemon.sh
bash tests/test_system.sh
node tests/test_ui.js
python3 -m unittest discover -s tests -p 'test_*.py'
sh tests/test_sources.sh
sh tests/test_resolver.sh
sh tests/test_ipc.sh
```

- [ ] Run host tests on macOS and Linux and shell tests with target BusyBox, jq, curl and OpenSSL. Include malformed YAML/JSON, archive attacks, invalid settings, signature substitution, unavailable tools, key rotation, redirects, rate limits, stale cache, duplicate IDs, graph permutations, reverse constraints, disk exhaustion, interrupted swaps and concurrent IPC. Inject failure at every hook and commit boundary. Assert unchanged stock hashes and no leaked processes or secrets.
- [ ] Run a clean publisher dry run and local HTTPS end-to-end fixture from init through two releases. Test unchanged packages, partial draft failure, retry, tampered bytes, legacy signed and unsigned sources, update, config retention, rollback and uninstall. Verify the SDK and daemon agree on every golden vector.
- [ ] On a clean supported NAC emulator image install the actual candidate, reboot and open Applications. Record boot time, RAM, free space and logs. Exercise discovery, pin approval, simplified source confirmation, install, settings, app launch/back, dependency update, cancellation, offline reboot, malformed app, notifier, reinstall refusal, rescue, reinstall and removal. Repeat launch/close and refresh 30 times and run a one-hour soak. Reject crashes, black screens, orphan workers, unbounded memory growth or stock changes. Label emulator images, fixture data and simulated inputs explicitly; do not count them as host-local or physical evidence.
- [ ] Repeat critical flows on a stationary authorized target for each claimed configuration. Verify measured budgets, touch, hardware rejection, cold boot, guard, rescue with daemon stopped and clean stock restoration. Run destructive interruption tests on disposable emulator snapshots. Keep host-local, emulator/fixture and physical-device evidence separate.
- [ ] Update user install, upgrade, recovery and uninstall guides, author quickstart, package spec, publisher workflow, key verification, source troubleshooting, architecture and operator references. Have a clean-room tester follow only published commands. Refresh screenshots with real states and label fixtures. Check links, licenses, dependency provenance and secret scans.
- [ ] Record candidate commit, versions, environment, commands, results, redacted logs, screenshots, hashes and reviewer sign-off. Build the manager twice from clean inputs, verify identical artifacts, detached signature, reinstall guard and fresh setup from the distribution. Check official feed and public assets anonymously. Require release-owner approval before publication. After publication repeat anonymous verification and a clean install from the public bytes. Stop rollout on any mismatch, preserve evidence and direct users to the verified recovery procedure. Never claim vehicle compatibility from host or emulator results alone.

## Reviewed contract amendments (take precedence)

- Keep 0.1.0, Wave 4 44.07.33.32, existing official raw URL. Never fabricate keys or hardware evidence. Python 3.10+ stdlib strict YAML subset in tools/sdk/yaml_parser.py (block maps/sequences, inline arrays/maps, explicit scalar types, reject ambiguous/unsupported constructs). Canonical python3 tools/nactopus.py. Preserve legacy tool CLIs and tests. Add tests only in assigned files.
- Publisher accepts initial_release false by default and --initial-release. Provide release-published mode attaching to existing release without rewriting it, as well as draft flow. Fingerprint = openssl pkey -pubin -outform DER on PEM piped into SHA256, lowercase hex, check both exits. System probes target capabilities, reject unsupported signing without downgrade. Never infer verified from static flags or official status.
- System provides explicit tools/deploy.py install --reinstall and system/install.sh --reinstall preserving etc/sources.json, etc/keys, etc/nactopus.conf, packages, config and state with recoverable code swap. Deploy daemon/sources.sh, daemon/resolve.jq and etc/keys. Transactions and Integrator extend daemon self-update file allowlists for both helpers only. Keep keys/config/system/pages/state forbidden. Fresh install still refuses existing destinations.
- Freeze state top-level last_request unchanged, last_result null or {id,ok,code,message,data}, fields in transaction section above. CLI source-preview URL, source-add URL [name] (legacy), source-confirm URL TOKEN FINGERPRINT, plan OP [PKG [SOURCE]], apply-plan TOKEN. Sources owns sourced helper including source CLI handlers source_preview URL and source_confirm URL TOKEN FINGERPRINT, overriding old normalize_source_url / sync_one_source etc via sourcing immediately before main dispatch. Transactions wires handlers, resolve.jq and installed snapshots. IPC maps requests to these commands. Store embeds MyApps.qml with property var snapshot and signal closeRequested(), Launcher owns MyApps and AppHost. No duplicate app registries.
- Sources owns source row enrichment via source_rows (JSON array stdout). Transactions includes that result in snapshot. Tests/fixtures/first-release.json defines minimal shared vectors. No publication or device changes during implementation.
