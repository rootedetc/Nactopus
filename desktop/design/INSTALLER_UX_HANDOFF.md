# Installer UX handoff

Mockups: [installer-mockups.html](installer-mockups.html) — open locally, no server. Toolbar switches theme (dark/light/high contrast), minimum window (680 × 540), and per-screen states. All mockups verified rendering cleanly across all three themes and at minimum window size; `impeccable detect` reports zero findings.

Sources: `docs/NATIVE_INSTALLER.md`, `desktop/README.md`, `desktop/src/model.rs`, `desktop/src/controller.rs`, `desktop/src/ui/*`, `desktop/src/ui/theme.rs`, `desktop/target/*.png` (shipped screenshots).

## What changed in this revision

The mockups now match the shipped app's visual identity (shield crest, grouped icon rail, welcome hero) instead of proposing a parallel design. Language is simplified for nontechnical users throughout. Three open questions from the previous draft are resolved below against actual repo behavior. Accessibility issues found by the design detector (contrast, heading hierarchy, padding) are fixed in the mockups and flagged for the implementation team where they also exist in `theme.rs`.

## Preserve (already strong — do not regress)

- Eight-step rail grouped as **Your NAC** (Prepare, Find, Connect, Check) and **Installation** (Review, Install, Restart, Finish), with Lucide icons; collapses to "Step n of 8" + dots below 860 px.
- Persistent target strip after selection; sticky footer with Cancel / Back / one named primary.
- Shield crest (`ui/assets/nactopus-logo.png`), system UI font, Flint-derived palettes, Auto/Light/Dark/HC, `LiveRegion`.
- Fingerprint compared **before** credentials; no-default-Enter confirm dialog; Commit lock (`lock_cancel`, `is_commit_or_later()`); automated evidence kept separate from user confirmation.
- Fail-closed release policy: this checkout ships with no approved signing key, stock SHA-256, or hardware matrix, so Prepare/Check block installation. The mockups show this state honestly.

## Open questions — resolved against repo behavior

### 1. Welcome acknowledgements: stay on Prepare or move to Review?

**Resolved: stay on Prepare.** `PrepareState` in `controller.rs:38-48` defines `ack_parked`, `ack_power`, `ack_permission` as Step 1 state. `NATIVE_INSTALLER.md` step 1 says "Require parked vehicle, stable power and permission." The shipped Prepare screen (`desktop/target/prepare-mac.png`) shows exactly three checkboxes: "The vehicle is safely parked", "The NAC has stable power throughout setup", "I own this NAC or have permission to service it", plus a separate note "Authorized root SSH is required. Set it up separately before connecting." with an "Access requirements" link.

The previous mockup showed only two checkboxes with different labels ("I already have root SSH access" conflated permission with access). The revised mockup matches the code exactly: three checkboxes + root-SSH note.

### 2. "It didn't open" → recovery: too aggressive?

**Resolved: yes, too aggressive. Add a troubleshooting intermediate state.** The controller has `restart_confirm_user_check()` (→ `FinalOutcome::Verified`) and `restart_finish_pending()` (→ `FinalOutcome::PendingUserCheck`) at `controller.rs:1576-1610`. There is no "didn't open" path in the code. `FinalOutcome::NeedsRecovery` is reserved for when automated checks fail or outcome is unknown (`restart_continue_recovery()` at `controller.rs:1613`).

Routing a user report of "it didn't open" directly to `NeedsRecovery` would conflate a user perception problem (wrong tile, didn't look in the right menu) with a system failure. The revised mockups add a **troubleshooting state** (Failure screen, state `f5`): first suggest checking the tile placement, restarting again, and confirming Wi-Fi; then offer **Run diagnostics** and **Save report**; only escalate to recovery if diagnostics confirm a real problem. The Finish screen's "It didn't open" button routes here, with an explicit note saying so.

### 3. Backup path default location per OS

**Resolved: match the code; flag per-OS conventions as a future improvement.** `default_backup_path()` at `controller.rs:2727` returns `$HOME/Nactopus-backup.nacback` — a single flat file in the home directory with a `.nacback` extension, identical across all platforms. The previous mockup showed `~/Documents/Nactopus backups/nac-wave4-2027-01-01.nacbak` (`.nacbak` extension, dated filename, Documents subfolder) which matches nothing in the codebase.

The revised mockup uses `~/Nactopus-backup.nacback` to match the code. **Recommended follow-up** (not blocking): adopt per-OS conventional locations — `~/Documents/Nactopus/` on macOS and Windows, `~/Nactopus/` on Linux — and include a timestamped filename per target. This is a code change in `default_backup_path()`, not just a mockup change.

## Accessibility findings — mockups fixed, theme.rs needs same fixes

The design detector found issues in the mockups that also exist in `desktop/src/ui/theme.rs`:

| Issue | Mockup fix | theme.rs action needed |
|---|---|---|
| White text on `#5472e4` accent = 4.3:1 (needs 4.5:1) | Darkened accent to `#4a63d4` (~5.1:1) | Darken `bg_accent` in dark palette from `0x5472e4` |
| `--bad` `#e5484d` on panel = 4.49:1 (marginal) | Lightened to `#ec5d5e` | Lighten `bg_negative` / `text_negative` in dark palette |
| Secondary text on `accent-subtle` selected background | Added `.radio.sel .s { color: var(--ink) }` | Ensure selected list item secondary text uses `text_primary` |
| Heading level skips (h1→h3, h2→h4) | All content headings normalized to h1→h2 | Audit GPUI heading/semantic levels in `steps.rs` |

## Screen → existing step mapping

| Mockup section | Step(s) | Key states shown | Code reference |
|---|---|---|---|
| Welcome | pre-wizard | Laptop → crest → car hero, "Get started", "What do I need?" | `welcome_screen()` in `ui/mod.rs:825` |
| Prepare | 1 | Ready (3 acks + root-SSH note); Release not approved (this checkout) | `render_prepare()` in `ui/steps.rs`, `PrepareState` in `controller.rs:38` |
| Find & Connect | 2–3 | Candidates; none found + manual address error; fingerprint compare; key changed; sign-in + setup `Unknown` | `render_find()`, `render_connect()` in `ui/steps.rs`, `ConnectPhase` in `controller.rs:75` |
| Check | 4 | All clear (3 grouped sections); Blocked (empty hardware matrix, missing stock SHA-256 → `Unknown`) | `render_check()` in `ui/steps.rs`, `ChecksState` in `controller.rs:136` |
| Review | 5 | Fresh/reinstall (reinstall disabled unless detected), placement, verified backup (`~/Nactopus-backup.nacback`), changes, confirm dialog (focus on "Go back") | `render_review()` in `ui/steps.rs` |
| Install | 6 | Byte progress in Transfer; phase strip (Prepare→Build→Transfer→Validate→Commit→Verify); Commit lock | `render_install()` in `ui/steps.rs`, `InstallPhase` in `model.rs` |
| Restart | 7 | Manual restart steps (phone button 10s); Restart later | `render_restart()` in `ui/steps.rs`, `RestartStatus` in `controller.rs:293` |
| Failure | any | 4 `RetryClass` layouts + troubleshooting state for "didn't open" | `RetryClass` in `model.rs`, `WorkerError` in `model.rs` |
| Finish | 8 | `FinalOutcome`: Verified, PendingUserCheck; Restart later | `render_finish()` in `ui/steps.rs`, `FinalOutcome` in `model.rs` |

## Keyboard and focus

- Tab order: rail utilities are *after* footer; content → footer (Cancel, Back, primary). Rail steps are not focusable unless revisitable.
- On step change move focus to the `h1` (tabindex −1) and announce via `LiveRegion`.
- Radio groups: arrow keys move selection; one Tab stop per group (roving tabindex). Demonstrated in the mockup's inline script.
- Enter triggers primary only when enabled and focus isn't in a field that consumes it. Confirm dialog: initial focus "Go back", Esc = Go back, focus trapped, restored on close.
- Changed-key and recovery notes use `role=alert`; progress sentence `aria-live=polite` (throttle to ≤1 update / 2 s).
- Visible 2 px focus ring in all palettes (HC uses cyan `#00e5ff`).

## Small windows (680 × 540 min, 200% scaling)

- Rail hidden below 860 px → compact header with "Step n of 8" + progress dots; target strip wraps with pills; row meta drops under title; footer wraps with primary kept last and never clipped.
- Content max width 760 px; only content pane scrolls.

## Copy rules

Sentence case, plain verbs, no apologies. Every error: what happened, unit state, next action. Never imply support for unclaimed platforms/hardware. Don't show raw addresses/keys in reports (UI display is fine). Avoid jargon: "fingerprint" not "SHA-256 host key", "firmware" not "BUILD_ID", "original pages" not "stock MD5".

## Implementation workstreams (disjoint)

Each workstream touches different files and can proceed in parallel:

### WS-1: Theme token contrast fixes
**Files:** `desktop/src/ui/theme.rs`
Darken dark-palette `bg_accent` from `0x5472e4` to approximately `0x4a63d4` for 4.5:1 contrast with white text. Lighten `bg_negative`/`text_negative` from `0xe5484d`/`0xec5d5e` for marginal contrast on dark panels. Verify all four palettes (dark, light, HC-dark, HC-light) pass WCAG AA.

### WS-2: Prepare screen alignment
**Files:** `desktop/src/ui/steps.rs` (`render_prepare`)
Ensure the three acknowledgements match `PrepareState` exactly (parked, power, permission). Keep the root-SSH requirement as a separate note with an "Access requirements" link, not a fourth checkbox. Show release verification status inline.

### WS-3: Troubleshooting state for "It didn't open"
**Files:** `desktop/src/controller.rs`, `desktop/src/ui/steps.rs` (`render_restart`, `render_finish`)
Add a new `RestartStatus` or `FinalOutcome` variant for "user reports Nactopus didn't open." Route to a troubleshooting view (check tile placement, restart again, confirm Wi-Fi) with "Run diagnostics" and "Save report" actions. Do **not** route directly to `NeedsRecovery`. Only escalate if diagnostics confirm a system problem.

### WS-4: Backup path per-OS conventions
**Files:** `desktop/src/controller.rs` (`default_backup_path()`)
Replace the flat `$HOME/Nactopus-backup.nacback` with per-OS conventional locations: `~/Documents/Nactopus/<target>-<date>.nacback` on macOS/Windows, `~/Nactopus/<target>-<date>.nacback` on Linux. Update the mockup reference and any tests.

### WS-5: Heading semantics audit
**Files:** `desktop/src/ui/steps.rs`, `desktop/src/ui/mod.rs`
Audit that GPUI semantic heading levels don't skip (h1→h3, h2→h4). Ensure step titles are h1, section headings within steps are h2, and dialog titles are h2.

### WS-6: Copy simplification pass
**Files:** `desktop/src/ui/steps.rs`, `desktop/src/ui/mod.rs`, `desktop/src/tour.rs`
Apply the copy rules above across all user-facing strings. Replace jargon with plain language while preserving trust/safety-critical meaning (e.g., keep "fingerprint" concept but drop "SHA-256" from primary UI; keep "root SSH" requirement explicit).
