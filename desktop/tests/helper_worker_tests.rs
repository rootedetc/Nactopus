//! Integration tests for the framed helper pipe and the worker command loop.
//! They use only local fixtures and a synthetic stock-page fact set.

use nactopus_installer::controller::WorkerEventPayload;
use nactopus_installer::helper_process::HelperClient;
use nactopus_installer::model::RetryClass;
use nactopus_installer::worker::{WorkerCommand, WorkerHandle};
use serde_json::json;
use std::io::{BufReader, Write};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::Duration;

fn repo_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .to_path_buf()
}

fn helper_script() -> PathBuf {
    repo_root().join("desktop/helper/nactopus_helper.py")
}

fn fixture_policy(dir: &std::path::Path) -> PathBuf {
    let policy = json!({
        "format": "nactopus-installer-policy-v1",
        "expected_version": "0.2.0",
        "expected_firmware": "44.07.33.32",
        "expected_wave": "Wave 4",
        "stock_md5": "0a06510926c00a3d4c36e57f58a03e47",
        "stock_sha256": "a".repeat(64),
        "approved_matrix": {"firmware": ["44.07.33.32"], "wave": "Wave 4", "hardware": ["vp2"]},
        "thresholds_kb": {"min_mem_available": 65536, "min_tmp_free": 32768, "min_persistent_free": 65536},
        "open_my_nac_marker": null,
        "pinned_signing_pubkey_pem": null,
        "release_dir": "release"
    });
    let path = dir.join("policy.json");
    std::fs::write(&path, policy.to_string()).unwrap();
    path
}

fn fixture_facts() -> String {
    [
        "uid=0",
        "user=root",
        "boot_id=boot-before",
        "managed_version=",
        "install_dir=absent",
        "install_dir_symlink=no",
        "firmware_file=44.07.33.32",
        "build_id=",
        "hardware=vp2",
        "wave=",
        "root_mount=ro,relatime",
        "overlay_mounted=no",
        "stock_present=yes",
        "stock_md5=0a06510926c00a3d4c36e57f58a03e47",
        "stock_sha256=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        "arch=armv7l",
        "loader_armhf=yes",
        "systemd_dir=yes",
        "systemd_target=yes",
        "foreign_units=",
        "missing_tools=",
        "signing_capable=yes",
        "signing_detail=OpenSSL fixture",
        "mem_available_kb=200000",
        "tmp_free_kb=120000",
        "opt_free_kb=200000",
        "state_digest=",
        "tx_marker=no",
        "reinstall_journal=no",
        "broken_marker=no",
        "desktop_op_marker=no",
        "keys_symlink=no",
        "state_valid=no",
        "rescue_available=no",
        "rescue_boot_count=",
        "rescue_overlay_disabled=",
        "rescue_tweaks_disabled=",
        "open_my_nac=unknown",
    ]
    .join("\n")
}

fn python() -> String {
    std::env::var("NACTOPUS_PYTHON")
        .unwrap_or_else(|_| if cfg!(windows) { "python" } else { "python3" }.into())
}

#[test]
fn helper_ping_and_fail_closed_default_policy() {
    let mut helper = HelperClient::new();
    let pong = helper.ping().expect("helper ping");
    assert_eq!(pong["protocol"], 1);
    let err = helper
        .request(json!({"op": "verify_release"}))
        .expect_err("default release policy has no pinned signing key");
    assert_eq!(err.code, "release_signing_unconfigured");
    assert!(!err.retryable);
    let err = helper
        .request(json!({"op": "not_a_real_op"}))
        .expect_err("unknown op rejected");
    assert_eq!(err.code, "unknown_operation");
}

#[test]
fn helper_process_parses_fixture_checks_over_framed_pipe() {
    let dir = tempfile::tempdir().unwrap();
    let policy = fixture_policy(dir.path());
    let mut child = Command::new(python())
        .arg(helper_script())
        .arg("--repo-root")
        .arg(repo_root())
        .arg("--policy")
        .arg(&policy)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .expect("spawn helper");
    let mut stdin = child.stdin.take().unwrap();
    let mut stdout = BufReader::new(child.stdout.take().unwrap());
    let request = nactopus_installer::protocol::Frame::new(
        7,
        json!({"op": "parse_remote", "kind": "checks", "text": fixture_facts()}),
    );
    nactopus_installer::protocol::write_frame(&mut stdin, &request).unwrap();
    stdin.flush().unwrap();
    let response = nactopus_installer::protocol::read_frame(&mut stdout).unwrap();
    assert_eq!(response.id, 7);
    assert_eq!(response.payload["ok"], true);
    let checks = response.payload["checks"].as_array().unwrap();
    assert!(!checks.is_empty());
    assert!(checks
        .iter()
        .filter(|c| c["mandatory"] == true)
        .all(|c| c["status"] == "pass"));
    assert_eq!(response.payload["existing_install"], false);
    let shutdown = nactopus_installer::protocol::Frame::new(8, json!({"op": "shutdown"}));
    nactopus_installer::protocol::write_frame(&mut stdin, &shutdown).unwrap();
    let _ = nactopus_installer::protocol::read_frame(&mut stdout);
    let _ = child.wait_timeout(Duration::from_secs(5));
}

trait WaitTimeout {
    fn wait_timeout(&mut self, dur: Duration) -> Result<std::process::ExitStatus, ()>;
}
impl WaitTimeout for std::process::Child {
    fn wait_timeout(&mut self, dur: Duration) -> Result<std::process::ExitStatus, ()> {
        let start = std::time::Instant::now();
        loop {
            if let Some(status) = self.try_wait().unwrap() {
                return Ok(status);
            }
            if start.elapsed() > dur {
                let _ = self.kill();
                let _ = self.wait();
                return Err(());
            }
            std::thread::sleep(Duration::from_millis(20));
        }
    }
}

#[test]
fn worker_loop_reports_fail_closed_release_and_shuts_down() {
    let (worker, events) = WorkerHandle::spawn();
    worker.send(WorkerCommand::VerifyRelease {
        run_id: "release-test".into(),
    });
    let deadline = std::time::Instant::now() + Duration::from_secs(15);
    let event = loop {
        match events.try_recv() {
            Ok(event) => break event,
            Err(_) if std::time::Instant::now() < deadline => {
                std::thread::sleep(Duration::from_millis(25));
            }
            Err(_) => panic!("worker did not respond in time"),
        }
    };
    assert_eq!(event.run_id, "release-test");
    match event.payload {
        WorkerEventPayload::ReleaseVerified(Err(err)) => {
            assert_eq!(err.code, "release_signing_unconfigured");
            assert_eq!(err.retry, RetryClass::Permanent);
        }
        other => panic!("unexpected worker event: {other:?}"),
    }
    worker.send(WorkerCommand::Shutdown);
}
