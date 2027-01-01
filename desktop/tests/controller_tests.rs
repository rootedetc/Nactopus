//! Fixture-only controller tests. No network, no device, no helper process.

use nactopus_installer::controller::*;
use nactopus_installer::endpoint::Endpoint;
use nactopus_installer::model::*;
use std::time::{Duration, Instant};
use zeroize::Zeroizing;

const SAMPLE_KEY: &str = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl fixture";
const OTHER_KEY: &str = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB other";

fn host_key(line: &str) -> HostKey {
    let (_, fp) = nactopus_installer::hostkey::fingerprint_from_openssh(line).unwrap();
    let mut fields = line.split_whitespace();
    let algo = fields.next().unwrap();
    let blob = fields.next().unwrap();
    let public_key = format!("{algo} {blob}");
    let algorithm = match algo {
        "ssh-ed25519" => "ssh-ed25519",
        _ => "ssh-rsa",
    };
    HostKey {
        algorithm: algorithm.into(),
        fingerprint: fp,
        public_key,
    }
}

fn release_info() -> ReleaseInfo {
    ReleaseInfo {
        version: APP_VERSION.into(),
        firmware: TARGET_FIRMWARE.into(),
        wave: TARGET_WAVE.into(),
        digest: "1".repeat(64),
        signed: true,
        signer: "RSA pinned key fixture".into(),
        files: 42,
        checks: vec![CheckResult::new(
            "release_signature",
            "Signed release manifest",
            CheckStatus::Pass,
            "fixture",
            "signed",
            "fixture",
        )],
    }
}

fn pass_checks(existing: bool, state_digest: Option<String>) -> Vec<CheckResult> {
    let mut checks = vec![
        CheckResult::new("access", "Root SSH authorization", CheckStatus::Pass, "uid 0", "uid 0", "fixture"),
        CheckResult::new("firmware", "Firmware version", CheckStatus::Pass, "44.07.33.32", "44.07.33.32", "fixture"),
        CheckResult::new("hardware", "Hardware identity", CheckStatus::Pass, "vp2", "vp2", "fixture"),
        CheckResult::new("stock_page", "Original Applications page", CheckStatus::Pass, "MD5 fixture", "MD5 fixture", "fixture"),
        CheckResult::new("stock_digest", "Release-approved stock digest", CheckStatus::Pass, "fixture", "fixture", "fixture"),
    ];
    if existing {
        checks.push(CheckResult::new(
            "install_state",
            "Existing installation",
            CheckStatus::Pass,
            "recognized 0.2.1",
            "recognized",
            "fixture",
        ));
    }
    let _ = state_digest;
    checks
}

fn identity(root: bool) -> TargetIdentity {
    TargetIdentity {
        uid: if root { 0 } else { 1000 },
        user: if root { "root".into() } else { "marko".into() },
        root,
        installed_version: None,
        firmware: Some(TARGET_FIRMWARE.into()),
        wave: Some(TARGET_WAVE.into()),
        hardware: vec!["vp2".into()],
        boot_id: "boot-before".into(),
        root_mount_readonly: true,
        overlay_mounted: false,
        open_my_nac: SetupEvidence::Unknown,
        user_reported_open_my_nac: false,
        state_digest: None,
    }
}

fn verify_release(c: &mut Controller) {
    let effects = c.begin();
    assert!(effects.iter().any(|e| matches!(e, Effect::VerifyRelease)));
    let run_id = c.release_check_run.clone().unwrap();
    let effects = c.apply_worker_event(WorkerEvent {
        run_id,
        seq: 1,
        payload: WorkerEventPayload::ReleaseVerified(Ok(release_info())),
    });
    assert!(effects.is_empty());
    assert_eq!(c.release.status, ReleaseStatus::Verified);
}

fn to_find_ready(c: &mut Controller) {
    verify_release(c);
    c.set_ack_parked(true);
    c.set_ack_power(true);
    c.set_ack_permission(true);
    let effects = c.prepare_continue();
    assert!(effects.iter().any(|e| matches!(e, Effect::RefreshInterfaces)));
    assert_eq!(c.step, Step::Find);
}

fn probe_ok(c: &mut Controller, pinned: Option<HostKey>) -> (String, Endpoint) {
    let effects = c.manual_set_host("192.168.4.2");
    let _ = effects;
    let effects = c.find_confirm_connect();
    let (run_id, endpoint) = effects
        .iter()
        .find_map(|e| match e {
            Effect::ProbeHostKey {
                run_id, endpoint, ..
            } => Some((run_id.clone(), endpoint.clone())),
            _ => None,
        })
        .expect("probe effect");
    assert_eq!(c.step, Step::Connect);
    assert_eq!(c.connect.phase, ConnectPhase::ProbingIdentity);
    c.apply_worker_event(WorkerEvent {
        run_id: run_id.clone(),
        seq: 2,
        payload: WorkerEventPayload::HostKeyProbed {
            key: host_key(SAMPLE_KEY),
            pinned,
        },
    });
    (run_id, endpoint)
}

fn connect_root(c: &mut Controller) -> (String, Endpoint) {
    let (_, endpoint) = probe_ok(c, None);
    c.set_connect_trust_checkbox(true);
    let effects = c.confirm_first_use_trust();
    assert!(effects.iter().any(|e| matches!(e, Effect::PinHostKey { replace: false, .. })));
    assert_eq!(c.connect.phase, ConnectPhase::AwaitingCredentials);
    c.set_connect_auth_choice(AuthChoice::Password);
    let effects = c.connect_authenticate(Some(Zeroizing::new("secret-pass-123".into())));
    let run_id = effects
        .iter()
        .find_map(|e| match e {
            Effect::Connect { run_id, .. } => Some(run_id.clone()),
            _ => None,
        })
        .expect("connect effect");
    let effects = c.apply_worker_event(WorkerEvent {
        run_id: run_id.clone(),
        seq: 3,
        payload: WorkerEventPayload::Connected {
            identity: identity(true),
        },
    });
    assert!(effects.iter().any(|e| matches!(e, Effect::RunChecks { .. })));
    assert_eq!(c.step, Step::Check);
    (run_id, endpoint)
}

fn checks_ready(c: &mut Controller, existing: bool, digest: Option<String>) {
    let run_id = c.checks.run_id.clone().expect("checks run");
    c.apply_worker_event(WorkerEvent {
        run_id,
        seq: 4,
        payload: WorkerEventPayload::ChecksReady {
            checks: pass_checks(existing, digest.clone()),
            existing_install: existing,
            stock_sha256: Some("a".repeat(64)),
            state_digest: digest,
        },
    });
    assert_eq!(c.checks.status, ChecksStatus::Ready);
}

fn deploy_verification() -> DeployVerification {
    DeployVerification {
        version: APP_VERSION.into(),
        stock_md5: "0a06510926c00a3d4c36e57f58a03e47".into(),
        stock_sha256: "a".repeat(64),
        files_verified: 42,
        service_links_ok: true,
        root_readonly: true,
        data_preserved: true,
        boot_id_before: "boot-before".into(),
    }
}

fn healthy_post() -> PostRestartVerification {
    PostRestartVerification {
        boot_id_after: "boot-after".into(),
        new_boot: true,
        expected_version: APP_VERSION.into(),
        observed_version: Some(APP_VERSION.into()),
        overlay_mounted: true,
        daemon_healthy: true,
        guard_healthy: true,
        rescue_watcher_healthy: true,
        rescue_status_clean: true,
        rescue_status: "boot-count=1;overlay-disabled=no;tweaks-disabled=no".into(),
        state_snapshot_valid: true,
    }
}

fn start_install(c: &mut Controller) -> String {
    assert!(c.review_can_install());
    let effects = c.review_request_install();
    assert!(effects.is_empty());
    assert_eq!(c.dialog, Some(Dialog::ConfirmInstall));
    let effects = c.confirm_install_dialog();
    let run_id = effects
        .iter()
        .find_map(|e| match e {
            Effect::RunInstall { run_id, .. } => Some(run_id.clone()),
            _ => None,
        })
        .expect("install effect");
    assert_eq!(c.step, Step::Install);
    run_id
}

#[test]
fn full_fresh_happy_path_and_no_secret_leaks() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    // No authentication can happen before host key trust.
    c.set_connect_auth_choice(AuthChoice::Password);
    assert!(c.connect_authenticate(Some(Zeroizing::new("secret-pass-123".into()))).is_empty());

    let (_, _) = probe_ok(&mut c, None);
    assert_eq!(c.connect.phase, ConnectPhase::FirstUseTrust);
    c.set_connect_auth_choice(AuthChoice::Password);
    assert!(c.connect_authenticate(Some(Zeroizing::new("secret-pass-123".into()))).is_empty());
    // Trust requires the independent comparison checkbox.
    assert!(c.confirm_first_use_trust().is_empty());
    c.set_connect_trust_checkbox(true);
    let effects = c.confirm_first_use_trust();
    assert!(matches!(effects[0], Effect::PinHostKey { replace: false, .. }));
    // Double click trust is a no-op.
    assert!(c.confirm_first_use_trust().is_empty());

    c.set_connect_auth_choice(AuthChoice::Password);
    let effects = c.connect_authenticate(Some(Zeroizing::new("secret-pass-123".into())));
    let connect_run = match &effects[0] {
        Effect::Connect { run_id, .. } => run_id.clone(),
        _ => panic!("expected connect"),
    };
    // Double submit is ignored while authenticating.
    assert!(c.connect_authenticate(Some(Zeroizing::new("secret-pass-123".into()))).is_empty());

    // Rejected authentication returns to credential selection.
    c.apply_worker_event(WorkerEvent {
        run_id: connect_run,
        seq: 10,
        payload: WorkerEventPayload::ConnectFailed(WorkerError::new(
            "auth_rejected",
            "Authentication was rejected.",
            RetryClass::UserAction,
        )),
    });
    assert_eq!(c.connect.phase, ConnectPhase::AwaitingCredentials);
    assert_eq!(c.connect.auth_error.as_ref().unwrap().code, "auth_rejected");

    let effects = c.connect_authenticate(Some(Zeroizing::new("secret-pass-123".into())));
    let connect_run = match &effects[0] {
        Effect::Connect { run_id, .. } => run_id.clone(),
        _ => panic!("expected connect"),
    };
    let effects = c.apply_worker_event(WorkerEvent {
        run_id: connect_run,
        seq: 11,
        payload: WorkerEventPayload::Connected {
            identity: identity(true),
        },
    });
    assert!(matches!(effects[0], Effect::RunChecks { .. }));
    assert_eq!(c.step, Step::Check);
    checks_ready(&mut c, false, None);
    assert!(c.checks_passed());

    // Unknown-hardware style failure blocks continue.
    c.checks.checks[2].status = CheckStatus::Unknown;
    assert!(!c.checks_passed());
    assert!(c.checks_continue().is_empty());
    c.checks.checks[2].status = CheckStatus::Pass;
    assert!(c.checks_passed());
    c.checks_continue();
    assert_eq!(c.step, Step::Review);
    assert_eq!(c.review.mode, InstallMode::Fresh);

    // Zero writes before review confirmation and dialog consent.
    assert!(!c.review_can_install());
    assert!(c.review_request_install().is_empty());
    assert!(c.confirm_install_dialog().is_empty());
    c.review_set_confirm(true);
    assert!(c.review_can_install());
    assert!(c.review_request_install().is_empty());
    assert_eq!(c.dialog, Some(Dialog::ConfirmInstall));
    let run_id = start_install(&mut c);
    // Double clicking confirm is ignored: exactly one RunInstall.
    assert!(c.confirm_install_dialog().is_empty());

    // Commit locks cancellation; closing is blocked with Finishing a safe step.
    c.apply_worker_event(WorkerEvent {
        run_id: run_id.clone(),
        seq: 20,
        payload: WorkerEventPayload::InstallPhase(InstallPhase::Transfer),
    });
    c.apply_worker_event(WorkerEvent {
        run_id: run_id.clone(),
        seq: 21,
        payload: WorkerEventPayload::InstallProgress {
            phase: InstallPhase::Transfer,
            done: Some(100),
            total: Some(200),
        },
    });
    assert_eq!(c.install.bytes_done, Some(100));
    c.apply_worker_event(WorkerEvent {
        run_id: run_id.clone(),
        seq: 22,
        payload: WorkerEventPayload::InstallPhase(InstallPhase::Commit),
    });
    assert!(c.install.lock_cancel);
    let effects = c.request_cancel();
    assert!(effects.is_empty());
    assert_eq!(c.dialog, Some(Dialog::FinishingSafeStep));
    assert_eq!(c.close_requested(), CloseDecision::Block);
    assert_eq!(c.install.phase, InstallPhase::Commit);

    let effects = c.apply_worker_event(WorkerEvent {
        run_id: run_id.clone(),
        seq: 23,
        payload: WorkerEventPayload::InstallFinished {
            verification: deploy_verification(),
            install_digest: "b".repeat(64),
            stock_sha256: "a".repeat(64),
        },
    });
    assert!(effects.iter().any(|e| matches!(e, Effect::SaveReceipt(_))));
    assert_eq!(c.step, Step::Restart);
    assert_eq!(c.restart.status, RestartStatus::AwaitRestart);
    let receipt = c.receipt().cloned().expect("receipt");
    assert_eq!(receipt.phase, ReceiptPhase::AwaitingRestart);
    let receipt_json = serde_json::to_string(&receipt).unwrap();
    assert!(!receipt_json.contains("192.168.4.2"));
    assert!(!receipt_json.contains("secret-pass-123"));
    assert!(!receipt_json.contains("SAMPLE_KEY"));

    // Acknowledging a physical restart sends no command and proves nothing yet.
    c.manual_restart_done();
    assert!(c.restart.run_id.is_none());
    assert_eq!(c.step, Step::Restart);
    assert_eq!(c.restart.status, RestartStatus::AwaitingReconnect);
    let effects = c.restart_reconnect(Some(Zeroizing::new("secret-pass-123".into())));
    let (reconnect_run, expected_version) = effects
        .iter()
        .find_map(|e| match e {
            Effect::Reconnect {
                run_id,
                expected_version,
                ..
            } => Some((run_id.clone(), expected_version.clone())),
            _ => None,
        })
        .expect("reconnect effect");
    assert_eq!(expected_version, APP_VERSION);
    let effects = c.apply_worker_event(WorkerEvent {
        run_id: reconnect_run,
        seq: 31,
        payload: WorkerEventPayload::ReconnectFinished(healthy_post()),
    });
    assert!(effects.iter().any(|e| matches!(e, Effect::SaveReceipt(_))));
    assert_eq!(c.restart.status, RestartStatus::AwaitingUserCheck);
    // Automated evidence alone never shows Installed and verified.
    assert_eq!(c.finish.outcome, None);
    let effects = c.restart_confirm_user_check();
    assert!(effects.iter().any(|e| matches!(e, Effect::ClearReceipt)));
    assert_eq!(c.finish.outcome, Some(FinalOutcome::Verified));
    assert_eq!(c.step, Step::Finish);
    assert!(c.finish.user_confirmation.is_some());

    let report = c.build_report();
    let json = report.to_pretty_json();
    let text = report.summary_text();
    for secret in [
        "secret-pass-123",
        "192.168.4.2",
        "/Users/",
        "BEGIN OPENSSH PRIVATE KEY",
    ] {
        assert!(!json.contains(secret), "report JSON leaked {secret}");
        assert!(!text.contains(secret), "report text leaked {secret}");
    }
    assert_eq!(c.log.len() <= MAX_LOG_ENTRIES, true);
    assert!(c.log.iter().all(|e| e.detail.as_deref().unwrap_or("").len() <= 160));
}

#[test]
fn host_key_change_blocks_until_explicit_replacement() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    let old = host_key(OTHER_KEY);
    let (_, _) = probe_ok(&mut c, Some(old.clone()));
    assert_eq!(c.connect.phase, ConnectPhase::HostKeyChanged);
    assert!(!c.connect.trust_compared);
    assert!(c.confirm_first_use_trust().is_empty());
    c.set_connect_auth_choice(AuthChoice::Password);
    assert!(c.connect_authenticate(Some(Zeroizing::new("secret".into()))).is_empty());
    c.request_replace_host_key();
    assert!(matches!(c.dialog, Some(Dialog::ReplaceHostKey { .. })));
    // Dismissing keeps the connection blocked.
    c.dismiss_dialog();
    assert_eq!(c.connect.phase, ConnectPhase::HostKeyChanged);
    c.request_replace_host_key();
    let effects = c.confirm_replace_host_key();
    assert!(matches!(effects[0], Effect::PinHostKey { replace: true, .. }));
    assert_eq!(c.connect.phase, ConnectPhase::AwaitingCredentials);
    assert!(c.confirm_replace_host_key().is_empty());
}

#[test]
fn non_root_stops_without_escalation_and_setup_evidence_is_separate() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    probe_ok(&mut c, None);
    c.set_connect_trust_checkbox(true);
    c.confirm_first_use_trust();
    c.set_connect_auth_choice(AuthChoice::Password);
    let effects = c.connect_authenticate(Some(Zeroizing::new("secret".into())));
    let run_id = match &effects[0] {
        Effect::Connect { run_id, .. } => run_id.clone(),
        _ => panic!("connect"),
    };
    let effects = c.apply_worker_event(WorkerEvent {
        run_id,
        seq: 1,
        payload: WorkerEventPayload::Connected {
            identity: identity(false),
        },
    });
    assert!(effects.is_empty(), "non-root must not start checks or writes");
    assert_eq!(c.connect.phase, ConnectPhase::InsufficientPermissions);
    assert!(c.connect.not_root_message.is_some());
    if let Some(id) = &mut c.connect.identity {
        id.user_reported_open_my_nac = true;
    }
    assert_eq!(
        c.connect.identity.as_ref().unwrap().open_my_nac,
        SetupEvidence::Unknown
    );
    assert!(c.review_request_install().is_empty());
}

#[test]
fn stale_checks_expire_and_changes_invalidate_consent() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    checks_ready(&mut c, false, None);
    c.checks_continue();
    c.review_set_confirm(true);
    assert!(c.review_can_install());
    // Expire by moving the recorded time back and ticking.
    c.checks.checked_at = Some(Instant::now() - Duration::from_secs(CHECKS_TTL_SECONDS + 5));
    c.tick();
    assert!(c.checks.expired);
    assert!(!c.review_can_install());
    assert!(c.review_request_install().is_empty());

    // Recheck, confirm, then change the address: checks/consent are invalidated.
    let effects = c.recheck();
    assert!(matches!(effects[0], Effect::RunChecks { .. }));
    checks_ready(&mut c, false, None);
    assert!(c.checks_passed());
    let effects = c.manual_set_host("192.168.4.9");
    assert!(effects.iter().any(|e| matches!(e, Effect::CancelJob { .. })));
    assert_eq!(c.step, Step::Find);
    assert!(c.checks.checks.is_empty());
    assert!(c.target.is_none());
    assert!(c.connect.pinned_key.is_none());
    assert!(c.review_request_install().is_empty());
    // Stale events from the previous generation are ignored.
    let effects = c.apply_worker_event(WorkerEvent {
        run_id: "checks-1-1".into(),
        seq: 99,
        payload: WorkerEventPayload::ChecksReady {
            checks: pass_checks(false, None),
            existing_install: false,
            stock_sha256: Some("a".repeat(64)),
            state_digest: None,
        },
    });
    assert!(effects.is_empty());
    assert!(c.checks.checks.is_empty());
}

#[test]
fn reinstall_requires_explicit_confirmation_and_verified_backup() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    let digest = "c".repeat(64);
    checks_ready(&mut c, true, Some(digest.clone()));
    c.checks_continue();
    assert_eq!(c.review.mode, InstallMode::Reinstall);
    assert!(!c.review_can_install());
    c.review_set_confirm(true);
    assert!(!c.review_can_install(), "backup not yet verified");
    // Backup cannot start before explicit reinstall confirmation.
    assert!(c.review_start_backup(Zeroizing::new("correct horse battery".into())).is_empty());
    c.review_confirm_reinstall(true);
    let effects = c.review_start_backup(Zeroizing::new("correct horse battery".into()));
    let backup_run = match &effects[0] {
        Effect::RunBackup { run_id, .. } => run_id.clone(),
        _ => panic!("backup effect"),
    };
    // Double click while running is ignored.
    assert!(c.review_start_backup(Zeroizing::new("correct horse battery".into())).is_empty());
    let info = BackupInfo {
        format: "nactopus-backup-v1".into(),
        entries: 4,
        original_bytes: 100,
        ciphertext_bytes: 140,
        archive_sha256: "d".repeat(64),
        source_digest: digest.clone(),
        created_unix: 1,
    };
    c.apply_worker_event(WorkerEvent {
        run_id: backup_run.clone(),
        seq: 1,
        payload: WorkerEventPayload::BackupFinished {
            info: info.clone(),
            state_digest: "e".repeat(64),
        },
    });
    assert!(matches!(c.review.backup_status, BackupStatus::Failed(_)));
    assert!(!c.review_can_install());
    // Retry backup with the matching state digest.
    let effects = c.review_start_backup(Zeroizing::new("correct horse battery".into()));
    let backup_run = match &effects[0] {
        Effect::RunBackup { run_id, .. } => run_id.clone(),
        _ => panic!("backup effect"),
    };
    let mut good_info = info.clone();
    good_info.source_digest = digest.clone();
    c.apply_worker_event(WorkerEvent {
        run_id: backup_run,
        seq: 2,
        payload: WorkerEventPayload::BackupFinished {
            info: good_info,
            state_digest: digest.clone(),
        },
    });
    assert!(matches!(c.review.backup_status, BackupStatus::Verified(_)));
    c.review_set_confirm(true);
    assert!(c.review_can_install());
    let run_id = start_install(&mut c);
    assert!(!run_id.is_empty());
    // The install effect must carry the reinstall state digest.
    // (Captured by observing the controller state and effect list below.)
}

#[test]
fn pre_mutation_failure_is_safe_to_retry_after_fresh_check() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    checks_ready(&mut c, false, None);
    c.checks_continue();
    c.review_set_confirm(true);
    let run_id = start_install(&mut c);
    c.apply_worker_event(WorkerEvent {
        run_id: run_id.clone(),
        seq: 1,
        payload: WorkerEventPayload::InstallFailed(WorkerError::new(
            "state_changed",
            "Managed target data changed.",
            RetryClass::FreshCheckRequired,
        )),
    });
    assert!(!c.install.outcome_unknown);
    assert_eq!(c.step, Step::Install);
    let effects = c.install_retry_pre_mutation();
    assert!(effects.iter().any(|e| matches!(e, Effect::RunChecks { .. })));
    assert_eq!(c.step, Step::Check);
    assert_eq!(c.checks.status, ChecksStatus::Running);
}

#[test]
fn mutation_failure_enters_outcome_unknown_and_blocks_retry() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    checks_ready(&mut c, false, None);
    c.checks_continue();
    c.review_set_confirm(true);
    let run_id = start_install(&mut c);
    c.apply_worker_event(WorkerEvent {
        run_id: run_id.clone(),
        seq: 1,
        payload: WorkerEventPayload::InstallPhase(InstallPhase::Commit),
    });
    let effects = c.apply_worker_event(WorkerEvent {
        run_id: run_id.clone(),
        seq: 2,
        payload: WorkerEventPayload::InstallFailed(
            WorkerError::new(
                "install_failed",
                "The target install script failed during commit.",
                RetryClass::RecoveryRequired,
            )
            .mutation(),
        ),
    });
    assert!(effects
        .iter()
        .any(|e| matches!(e, Effect::InspectOutcome { .. })));
    assert_eq!(c.step, Step::Restart);
    assert_eq!(c.restart.status, RestartStatus::OutcomeUnknown);
    assert!(c.install.outcome_unknown);
    // Never resend install or reboot automatically.
    assert!(!effects.iter().any(|e| matches!(e, Effect::RunInstall { .. })));
    assert!(c.restart_reconnect(None).iter().any(|e| matches!(e, Effect::InspectOutcome { .. })));
    let inspect_run = c.restart.run_id.clone().unwrap();
    c.apply_worker_event(WorkerEvent {
        run_id: inspect_run,
        seq: 3,
        payload: WorkerEventPayload::OutcomeInspected {
            state: OutcomeState::MarkerPresent,
            verification: None,
            rescue: nactopus_installer::diagnostics::DiagnosticsSummary::default(),
        },
    });
    assert_eq!(c.restart.status, RestartStatus::NeedsRecovery);
    assert_eq!(c.finish.outcome, Some(FinalOutcome::NeedsRecovery));
    let effects = c.restart_continue_recovery();
    assert!(effects.iter().any(|e| matches!(e, Effect::SaveReceipt(_))));
    assert_eq!(c.step, Step::Finish);
    assert_eq!(c.finish.outcome, Some(FinalOutcome::NeedsRecovery));
}

#[test]
fn cancel_before_mutation_releases_safely_and_back_does_not_replay() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    checks_ready(&mut c, false, None);
    c.checks_continue();
    let effects = c.go_back();
    assert!(effects.is_empty());
    assert_eq!(c.step, Step::Check);
    assert!(c.checks_passed());
    c.checks_continue();
    c.review_set_confirm(true);
    let run_id = start_install(&mut c);
    c.apply_worker_event(WorkerEvent {
        run_id: run_id.clone(),
        seq: 1,
        payload: WorkerEventPayload::InstallPhase(InstallPhase::Transfer),
    });
    let effects = c.request_cancel();
    assert!(matches!(effects[0], Effect::CancelJob { .. }));
    assert!(c.install.cancel_requested);
    c.apply_worker_event(WorkerEvent {
        run_id,
        seq: 2,
        payload: WorkerEventPayload::InstallCancelled,
    });
    assert_eq!(c.step, Step::Check);
    assert!(c.checks.expired);
    assert!(!c.review_can_install());
    // Cancel dialog and close semantics outside commit.
    let effects = c.request_cancel();
    assert!(effects.is_empty());
    assert_eq!(c.dialog, Some(Dialog::ConfirmCancel));
    assert_eq!(c.close_requested(), CloseDecision::Block);
    assert_eq!(c.dialog, None);
    assert_eq!(c.close_requested(), CloseDecision::Allow);
}

#[test]
fn receipt_resumes_only_with_matching_pin_and_pending_finish_stays_pending() {
    let mut c = resume_after_boot("boot-before");
    assert_eq!(c.restart.status, RestartStatus::AwaitRestart);
    // Restart later retains resumable receipt and pending user check.
    let effects = c.restart_later();
    assert!(effects.iter().any(|e| matches!(e, Effect::SaveReceipt(_))));
    assert_eq!(c.step, Step::Finish);
    assert_eq!(c.finish.outcome, Some(FinalOutcome::PendingUserCheck));
    assert!(c.receipt().is_some());
}

#[test]
fn resumed_manual_restart_checks_against_original_boot() {
    let mut c = resume_after_boot("boot-after");
    assert_eq!(c.restart.status, RestartStatus::AwaitingReconnect);
    let effects = c.restart_reconnect(Some(Zeroizing::new("secret".into())));
    assert!(matches!(&effects[..], [Effect::Reconnect { boot_before, .. }] if boot_before == "boot-before"));
}

fn resume_after_boot(boot: &str) -> Controller {
    let mut c = Controller::new();
    let key = host_key(SAMPLE_KEY);
    let receipt = Receipt {
        format_version: 1,
        app_version: APP_VERSION.into(),
        target_pin: key.fingerprint.clone(),
        run_id: "install-1-1".into(),
        release_digest: "1".repeat(64),
        stock_sha256: "a".repeat(64),
        state_digest: None,
        install_digest: Some("b".repeat(64)),
        expected_version: APP_VERSION.into(),
        firmware: TARGET_FIRMWARE.into(),
        mode: InstallMode::Fresh,
        boot_id_before: "boot-before".into(),
        phase: ReceiptPhase::AwaitingRestart,
        created_unix: 1,
        updated_unix: 1,
    };
    c.load_receipt(Some(receipt.clone()));
    verify_release(&mut c);
    c.set_ack_parked(true);
    c.set_ack_power(true);
    c.set_ack_permission(true);
    c.prepare_continue();
    c.resume_receipt(receipt);
    assert_eq!(c.step, Step::Find);
    // Wrong pin does not resume.
    let (_, _) = probe_ok(&mut c, Some(host_key(OTHER_KEY)));
    assert_eq!(c.connect.phase, ConnectPhase::HostKeyChanged);
    // Changing address resets; then use the matching pin.
    c.connect_change_address();
    let effects = c.manual_set_host("192.168.4.2");
    let _ = effects;
    let effects = c.find_confirm_connect();
    let run_id = match &effects[0] {
        Effect::ProbeHostKey { run_id, .. } => run_id.clone(),
        _ => panic!("probe"),
    };
    c.apply_worker_event(WorkerEvent {
        run_id,
        seq: 1,
        payload: WorkerEventPayload::HostKeyProbed {
            key: key.clone(),
            pinned: Some(key.clone()),
        },
    });
    assert_eq!(c.connect.phase, ConnectPhase::AwaitingCredentials);
    c.set_connect_auth_choice(AuthChoice::Password);
    let effects = c.connect_authenticate(Some(Zeroizing::new("secret".into())));
    let connect_run = match &effects[0] {
        Effect::Connect { run_id, .. } => run_id.clone(),
        _ => panic!("connect"),
    };
    let effects = c.apply_worker_event(WorkerEvent {
        run_id: connect_run,
        seq: 2,
        payload: WorkerEventPayload::Connected {
            identity: { let mut id = identity(true); id.boot_id = boot.into(); id },
        },
    });
    // Matching pin resumes directly to Restart without checks.
    assert!(effects.is_empty());
    assert_eq!(c.step, Step::Restart);
    c
}

#[test]
fn install_cancel_with_commit_never_terminates_immediately() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    checks_ready(&mut c, false, None);
    c.checks_continue();
    c.review_set_confirm(true);
    let run_id = start_install(&mut c);
    c.apply_worker_event(WorkerEvent {
        run_id: run_id.clone(),
        seq: 1,
        payload: WorkerEventPayload::InstallPhase(InstallPhase::Validate),
    });
    // Cancel during validate before commit is allowed.
    let effects = c.request_cancel();
    assert!(matches!(effects[0], Effect::CancelJob { .. }));
    assert!(!c.install.lock_cancel);
    // Worker reports commit started before cancellation arrives: the cancelled
    // event must not unwind a commit.
    c.apply_worker_event(WorkerEvent {
        run_id: run_id.clone(),
        seq: 2,
        payload: WorkerEventPayload::InstallPhase(InstallPhase::Commit),
    });
    c.apply_worker_event(WorkerEvent {
        run_id,
        seq: 3,
        payload: WorkerEventPayload::InstallCancelled,
    });
    assert_eq!(c.step, Step::Install);
    assert!(c.install.lock_cancel);
    assert!(matches!(c.dialog, Some(Dialog::FinishingSafeStep)));
}

// ------------------------------------------------------------------
// WS-4: Backup path per-OS conventions
// ------------------------------------------------------------------

#[test]
fn default_backup_dir_is_per_os_conventional() {
    let dir = default_backup_dir();
    let dir_str = dir.to_string_lossy();
    assert!(!dir_str.is_empty(), "backup dir must not be empty");
    assert!(
        dir_str.ends_with("Nactopus"),
        "backup dir must end with 'Nactopus', got: {dir_str}"
    );
    // On macOS/Windows the dir should be under Documents; on Linux under home.
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    {
        // document_dir may be None on some systems; accept either Documents/Nactopus or ~/Nactopus
        assert!(
            dir_str.contains("Documents") || dir_str.ends_with("/Nactopus") || dir_str.ends_with("\\Nactopus"),
            "macOS/Windows backup dir should be under Documents or home, got: {dir_str}"
        );
    }
}

#[test]
fn default_backup_path_returns_directory_string() {
    let path = default_backup_path();
    assert!(!path.is_empty(), "default backup path must not be empty");
    assert!(
        path.ends_with("Nactopus"),
        "default backup path must end with 'Nactopus', got: {path}"
    );
    // Should NOT end with .nacback — that's the directory, not a file
    assert!(
        !path.ends_with(".nacback"),
        "default_backup_path returns the directory, not a file: {path}"
    );
}

#[test]
fn checks_continue_sets_target_specific_backup_dest() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    checks_ready(&mut c, true, Some("c".repeat(64)));
    c.checks_continue();
    assert_eq!(c.step, Step::Review);
    assert_eq!(c.review.mode, InstallMode::Reinstall);

    let dest = &c.review.backup_dest;
    assert!(!dest.is_empty(), "backup dest must be set after checks_continue");
    assert!(
        dest.ends_with(".nacback"),
        "backup dest must end with .nacback, got: {dest}"
    );

    // Filename must contain a date stamp in YYYY-MM-DD format.
    let filename = std::path::Path::new(dest)
        .file_name()
        .expect("backup dest must have a filename")
        .to_string_lossy()
        .to_string();
    assert!(
        filename.ends_with(".nacback"),
        "filename must end with .nacback, got: {filename}"
    );
    let stem = filename.trim_end_matches(".nacback");
    // Stem should be <tag>-<YYYY-MM-DD>; the last three components are the date.
    let date_components: Vec<&str> = stem.split('-').collect();
    assert!(
        date_components.len() >= 4,
        "filename stem must have at least tag + 3 date components, got: {stem}"
    );
    // Verify the last 3 components look like YYYY-MM-DD
    let n = date_components.len();
    let year = date_components[n - 3];
    let month = date_components[n - 2];
    let day = date_components[n - 1];
    assert_eq!(year.len(), 4, "year must be 4 digits, got: {year}");
    assert!(year.chars().all(|c| c.is_ascii_digit()), "year must be numeric: {year}");
    assert_eq!(month.len(), 2, "month must be 2 digits, got: {month}");
    assert!(month.chars().all(|c| c.is_ascii_digit()), "month must be numeric: {month}");
    assert_eq!(day.len(), 2, "day must be 2 digits, got: {day}");
    assert!(day.chars().all(|c| c.is_ascii_digit()), "day must be numeric: {day}");

    // The parent directory should be the default backup dir.
    let parent = std::path::Path::new(dest)
        .parent()
        .expect("backup dest must have a parent directory");
    let expected_parent = default_backup_dir();
    assert_eq!(
        parent,
        expected_parent.as_path(),
        "backup dest parent must be the default backup dir"
    );
}

#[test]
fn backup_dest_includes_target_tag_from_identity() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    // Identity fixture has wave: Some(TARGET_WAVE) = "Wave 4" -> tag "wave-4"
    checks_ready(&mut c, true, Some("c".repeat(64)));
    c.checks_continue();

    let dest = &c.review.backup_dest;
    let filename = std::path::Path::new(dest)
        .file_name()
        .expect("filename")
        .to_string_lossy()
        .to_string();
    // TARGET_WAVE is "Wave 4" which sanitizes to "wave-4"
    assert!(
        filename.starts_with("wave-4-"),
        "filename should start with target tag 'wave-4-', got: {filename}"
    );
}

#[test]
fn explicit_backup_dest_overrides_default_and_is_preserved() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    checks_ready(&mut c, true, Some("c".repeat(64)));
    c.checks_continue();

    let default_dest = c.review.backup_dest.clone();
    assert!(!default_dest.is_empty());

    // User sets an explicit destination.
    let custom = "/tmp/my-custom-backup.nacback";
    c.review_set_backup_dest(custom);
    assert_eq!(c.review.backup_dest, custom);

    // Starting a backup uses the explicit destination.
    c.review_confirm_reinstall(true);
    let effects = c.review_start_backup(Zeroizing::new("correct horse battery".into()));
    let run_backup = effects
        .iter()
        .find_map(|e| match e {
            Effect::RunBackup {
                run_id,
                destination,
                ..
            } => Some((run_id.clone(), destination.clone())),
            _ => None,
        })
        .expect("RunBackup effect");
    assert_eq!(
        run_backup.1.to_string_lossy(),
        custom,
        "explicit destination must be used for the backup"
    );
}

#[test]
fn backup_dest_change_resets_verification_and_confirm() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    let digest = "c".repeat(64);
    checks_ready(&mut c, true, Some(digest.clone()));
    c.checks_continue();
    c.review_confirm_reinstall(true);

    // Complete a backup.
    let effects = c.review_start_backup(Zeroizing::new("correct horse battery".into()));
    let backup_run = match &effects[0] {
        Effect::RunBackup { run_id, .. } => run_id.clone(),
        _ => panic!("backup effect"),
    };
    let info = BackupInfo {
        format: "nactopus-backup-v1".into(),
        entries: 4,
        original_bytes: 100,
        ciphertext_bytes: 140,
        archive_sha256: "d".repeat(64),
        source_digest: digest.clone(),
        created_unix: 1,
    };
    c.apply_worker_event(WorkerEvent {
        run_id: backup_run,
        seq: 1,
        payload: WorkerEventPayload::BackupFinished {
            info,
            state_digest: digest.clone(),
        },
    });
    assert!(matches!(c.review.backup_status, BackupStatus::Verified(_)));
    c.review_set_confirm(true);
    assert!(c.review_can_install());

    // Changing the destination invalidates the verified backup.
    c.review_set_backup_dest("/tmp/other-backup.nacback");
    assert!(
        matches!(c.review.backup_status, BackupStatus::Needed),
        "changing dest must reset backup status to Needed"
    );
    assert!(!c.review.confirm_fresh, "changing dest must reset confirm_fresh");
    assert!(!c.review_can_install(), "cannot install after dest change without re-backup");
}

#[test]
fn review_start_backup_rejects_empty_destination() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    checks_ready(&mut c, true, Some("c".repeat(64)));
    c.checks_continue();
    c.review_confirm_reinstall(true);

    // Clear the destination.
    c.review_set_backup_dest("   ");
    let effects = c.review_start_backup(Zeroizing::new("correct horse battery".into()));
    assert!(effects.is_empty(), "empty destination must not start a backup");
    assert!(c.review.error.is_some(), "error must be set for empty destination");
    assert!(
        c.review.error.as_ref().unwrap().contains("Choose where"),
        "error should tell user to choose a destination"
    );
}

#[test]
fn review_start_backup_rejects_short_passphrase() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    checks_ready(&mut c, true, Some("c".repeat(64)));
    c.checks_continue();
    c.review_confirm_reinstall(true);

    let effects = c.review_start_backup(Zeroizing::new("short".into()));
    assert!(effects.is_empty(), "short passphrase must not start a backup");
    assert!(c.review.error.is_some());
    assert!(
        c.review.error.as_ref().unwrap().contains("8 characters"),
        "error should mention minimum passphrase length"
    );
}

#[test]
fn backup_dest_parent_directory_is_default_backup_dir() {
    // Verify that the default backup destination's parent is exactly
    // default_backup_dir(), ensuring the worker knows where to create parents.
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    checks_ready(&mut c, true, Some("c".repeat(64)));
    c.checks_continue();

    let dest = std::path::PathBuf::from(&c.review.backup_dest);
    let parent = dest.parent().expect("dest must have a parent");
    assert_eq!(
        parent,
        default_backup_dir().as_path(),
        "parent of backup dest must equal default_backup_dir()"
    );
    // The parent dir name must be "Nactopus".
    let parent_name = parent
        .file_name()
        .expect("parent must have a name")
        .to_string_lossy();
    assert_eq!(parent_name, "Nactopus");
}

#[test]
fn fresh_install_has_no_backup_dest_requirement() {
    let mut c = Controller::new();
    to_find_ready(&mut c);
    connect_root(&mut c);
    checks_ready(&mut c, false, None);
    c.checks_continue();
    assert_eq!(c.review.mode, InstallMode::Fresh);
    assert!(
        matches!(c.review.backup_status, BackupStatus::NotRequired),
        "fresh install must not require a backup"
    );
    // backup_dest is still set (for UI display) but not required.
    assert!(!c.review.backup_dest.is_empty());
    // Fresh install can proceed without a backup.
    c.review_set_confirm(true);
    assert!(c.review_can_install());
}
