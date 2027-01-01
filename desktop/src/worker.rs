//! Background worker: owns the pinned SSH session, the helper process, the
//! private staging directory and the typed command loop. One operation per
//! target at a time; events are tagged with the run id.

use crate::backup;
use crate::controller::{OutcomeState, WorkerEvent, WorkerEventPayload};
use crate::diagnostics::DiagnosticsSummary;
use crate::endpoint::Endpoint;
use crate::helper_process::{HelperClient, HelperError};
use crate::hostkey::{PinStore, pin_store_path};
use crate::model::*;
use crate::ssh::{self, ExecOutput, KeyHandler};
use russh::client::Handle;
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};
use std::fs;
#[cfg(unix)]
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use zeroize::Zeroizing;

pub enum WorkerCommand {
    VerifyRelease {
        run_id: String,
    },
    RefreshInterfaces {
        run_id: String,
    },
    BrowseServices {
        run_id: String,
        interface: Option<String>,
    },
    ProbeHostKey {
        run_id: String,
        endpoint: Endpoint,
        interface: Option<String>,
    },
    PinHostKey {
        run_id: String,
        endpoint: Endpoint,
        key: HostKey,
        replace: bool,
    },
    ListAgentIdentities {
        run_id: String,
    },
    Connect {
        run_id: String,
        endpoint: Endpoint,
        pin: HostKey,
        auth: AuthChoice,
        password: Option<Zeroizing<String>>,
    },
    RunChecks {
        run_id: String,
        endpoint: Endpoint,
        pin: HostKey,
    },
    RunBackup {
        run_id: String,
        destination: PathBuf,
        passphrase: Zeroizing<String>,
    },
    RunInstall {
        run_id: String,
        mode: InstallMode,
        tile: TilePlacement,
        release_digest: String,
        stock_sha256: String,
        state_digest: Option<String>,
        expected_version: String,
    },
    CancelJob {
        run_id: String,
    },
    ReadDiagnostics {
        run_id: String,
    },
    Reconnect {
        run_id: String,
        endpoint: Endpoint,
        pin: HostKey,
        auth: AuthChoice,
        password: Option<Zeroizing<String>>,
        boot_before: String,
        expected_version: String,
    },
    InspectOutcome {
        run_id: String,
        expected_version: String,
    },
    Shutdown,
}

#[derive(Default)]
struct CancelRegistry {
    tokens: Mutex<HashMap<String, Arc<AtomicBool>>>,
    cancelled: Mutex<HashSet<String>>,
}

impl CancelRegistry {
    fn register(&self, run_id: &str) -> Arc<AtomicBool> {
        let already = self
            .cancelled
            .lock()
            .map(|s| s.contains(run_id))
            .unwrap_or(false);
        let flag = Arc::new(AtomicBool::new(already));
        if let Ok(mut map) = self.tokens.lock() {
            map.insert(run_id.to_string(), flag.clone());
        }
        flag
    }

    fn cancel(&self, run_id: &str) {
        if let Ok(mut set) = self.cancelled.lock() {
            if set.len() > 512 {
                set.clear();
            }
            set.insert(run_id.to_string());
        }
        if let Ok(map) = self.tokens.lock() {
            if let Some(flag) = map.get(run_id) {
                flag.store(true, Ordering::SeqCst);
            }
        }
    }

    fn finish(&self, run_id: &str) {
        if let Ok(mut map) = self.tokens.lock() {
            map.remove(run_id);
        }
        if let Ok(mut set) = self.cancelled.lock() {
            set.remove(run_id);
        }
    }
}

pub struct WorkerHandle {
    commands: smol::channel::Sender<WorkerCommand>,
    cancels: Arc<CancelRegistry>,
}

impl Clone for WorkerHandle {
    fn clone(&self) -> Self {
        Self {
            commands: self.commands.clone(),
            cancels: self.cancels.clone(),
        }
    }
}

impl WorkerHandle {
    pub fn spawn() -> (Self, smol::channel::Receiver<WorkerEvent>) {
        let (cmd_tx, cmd_rx) = smol::channel::unbounded::<WorkerCommand>();
        let (evt_tx, evt_rx) = smol::channel::unbounded::<WorkerEvent>();
        let cancels = Arc::new(CancelRegistry::default());
        let worker_cancels = cancels.clone();
        let _ = std::thread::Builder::new()
            .name("nactopus-worker".into())
            .spawn(move || {
                let runtime = match tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                {
                    Ok(rt) => rt,
                    Err(_) => return,
                };
                runtime.block_on(async move {
                    let mut worker = Worker::new(evt_tx, worker_cancels);
                    while let Ok(cmd) = cmd_rx.recv().await {
                        if worker.handle_command(cmd).await {
                            break;
                        }
                    }
                    worker.helper.shutdown();
                    if let Some(session) = worker.session.take() {
                        ssh::close(&session.handle).await;
                    }
                });
            });
        (
            Self {
                commands: cmd_tx,
                cancels,
            },
            evt_rx,
        )
    }

    pub fn send(&self, command: WorkerCommand) {
        let _ = self.commands.try_send(command);
    }

    pub fn cancel(&self, run_id: &str) {
        self.cancels.cancel(run_id);
    }
}

struct ActiveSession {
    handle: Handle<KeyHandler>,
    endpoint: Endpoint,
    pin: HostKey,
    identity: TargetIdentity,
}

struct Worker {
    helper: HelperClient,
    session: Option<ActiveSession>,
    events: smol::channel::Sender<WorkerEvent>,
    seq: Arc<AtomicU64>,
    cancels: Arc<CancelRegistry>,
    data_dir: PathBuf,
    last_expected_version: String,
}

impl Worker {
    fn new(events: smol::channel::Sender<WorkerEvent>, cancels: Arc<CancelRegistry>) -> Self {
        let data_dir = crate::hostkey::data_dir();
        Self {
            helper: HelperClient::new(),
            session: None,
            events,
            seq: Arc::new(AtomicU64::new(1)),
            cancels,
            data_dir,
            last_expected_version: APP_VERSION.to_string(),
        }
    }

    fn emit(&self, run_id: &str, payload: WorkerEventPayload) {
        let seq = self.seq.fetch_add(1, Ordering::SeqCst);
        let _ = self.events.try_send(WorkerEvent {
            run_id: run_id.to_string(),
            seq,
            payload,
        });
    }

    async fn handle_command(&mut self, command: WorkerCommand) -> bool {
        match command {
            WorkerCommand::Shutdown => return true,
            WorkerCommand::VerifyRelease { run_id } => {
                let result = self
                    .helper
                    .request(json!({"op": "verify_release"}))
                    .and_then(|value| parse_release(&value))
                    .map_err(map_helper_error);
                match result {
                    Ok(info) => self.emit(&run_id, WorkerEventPayload::ReleaseVerified(Ok(info))),
                    Err(err) => self.emit(&run_id, WorkerEventPayload::ReleaseVerified(Err(err))),
                }
            }
            WorkerCommand::RefreshInterfaces { run_id } => {
                let result = self.helper
                    .request(json!({"op": "interfaces"}))
                    .and_then(|value| parse_interfaces(&value));
                match result {
                    Ok(interfaces) => self.emit(&run_id, WorkerEventPayload::Interfaces(interfaces)),
                    Err(_) => self.emit(&run_id, WorkerEventPayload::Interfaces(vec![])),
                }
            }
            WorkerCommand::BrowseServices { run_id, interface } => {
                let result = self
                    .helper
                    .request(json!({
                        "op": "browse_services",
                        "interface": interface,
                        "timeout_secs": 15,
                    }))
                    .and_then(|value| parse_candidates(&value));
                match result {
                    Ok(candidates) => self.emit(
                        &run_id,
                        WorkerEventPayload::BrowseFinished {
                            candidates,
                            error: None,
                        },
                    ),
                    Err(err) => self.emit(
                        &run_id,
                        WorkerEventPayload::BrowseFinished {
                            candidates: vec![],
                            error: Some(map_helper_error(err)),
                        },
                    ),
                }
            }
            WorkerCommand::ProbeHostKey {
                run_id,
                endpoint,
                interface,
            } => {
                let _cancel = self.cancels.register(&run_id);
                let result = self.probe_host_key(&endpoint, interface).await;
                self.cancels.finish(&run_id);
                match result {
                    Ok((key, pinned)) => self.emit(
                        &run_id,
                        WorkerEventPayload::HostKeyProbed { key, pinned },
                    ),
                    Err(err) => self.emit(&run_id, WorkerEventPayload::HostKeyError(err)),
                }
            }
            WorkerCommand::PinHostKey {
                run_id,
                endpoint,
                key,
                replace,
            } => {
                let result = self.pin_host_key(&endpoint, &key, replace);
                match result {
                    Ok(()) => self.emit(&run_id, WorkerEventPayload::PinStored { endpoint, key }),
                    Err(err) => self.emit(&run_id, WorkerEventPayload::PinFailed(err)),
                }
            }
            WorkerCommand::ListAgentIdentities { run_id } => {
                match ssh::list_agent_identities().await {
                    Ok(ids) => self.emit(&run_id, WorkerEventPayload::AgentIdentities(ids)),
                    Err(err) => self.emit(
                        &run_id,
                        WorkerEventPayload::AgentIdentitiesFailed(WorkerError::from(err)),
                    ),
                }
            }
            WorkerCommand::Connect {
                run_id,
                endpoint,
                pin,
                auth,
                password,
            } => {
                let _cancel = self.cancels.register(&run_id);
                let result = self
                    .connect_and_identify(&endpoint, &pin, &auth, password.as_ref())
                    .await;
                self.cancels.finish(&run_id);
                match result {
                    Ok(session) => {
                        let identity = session.identity.clone();
                        self.session = Some(session);
                        self.emit(&run_id, WorkerEventPayload::Connected { identity });
                    }
                    Err(err) => self.emit(&run_id, WorkerEventPayload::ConnectFailed(err)),
                }
            }
            WorkerCommand::RunChecks {
                run_id,
                endpoint,
                pin,
            } => {
                self.run_checks(&run_id, &endpoint, &pin).await;
            }
            WorkerCommand::RunBackup {
                run_id,
                destination,
                passphrase,
            } => {
                let _cancel = self.cancels.register(&run_id);
                self.run_backup(&run_id, &destination, passphrase).await;
                self.cancels.finish(&run_id);
            }
            WorkerCommand::RunInstall {
                run_id,
                mode,
                tile,
                release_digest,
                stock_sha256,
                state_digest,
                expected_version,
            } => {
                let _cancel = self.cancels.register(&run_id);
                self.last_expected_version = expected_version.clone();
                self.run_install(
                    &run_id,
                    mode,
                    tile,
                    &release_digest,
                    &stock_sha256,
                    state_digest,
                    &expected_version,
                )
                .await;
                self.cancels.finish(&run_id);
            }
            WorkerCommand::CancelJob { run_id } => {
                self.cancels.cancel(&run_id);
            }
            WorkerCommand::ReadDiagnostics { run_id } => {
                self.read_diagnostics(&run_id).await;
            }
            WorkerCommand::Reconnect {
                run_id,
                endpoint,
                pin,
                auth,
                password,
                boot_before,
                expected_version,
            } => {
                let _cancel = self.cancels.register(&run_id);
                self.reconnect(
                    &run_id,
                    &endpoint,
                    &pin,
                    &auth,
                    password.as_ref(),
                    &boot_before,
                    &expected_version,
                )
                .await;
                self.cancels.finish(&run_id);
            }
            WorkerCommand::InspectOutcome {
                run_id,
                expected_version,
            } => {
                self.inspect_outcome(&run_id, &expected_version).await;
            }
        }
        false
    }

    fn load_pins(&self) -> Result<PinStore, WorkerError> {
        PinStore::load(pin_store_path()).map_err(|err| WorkerError {
            code: err.code().to_string(),
            message: err.to_string(),
            retry: RetryClass::Permanent,
            mutation_started: false,
        })
    }

    fn pin_host_key(
        &self,
        endpoint: &Endpoint,
        key: &HostKey,
        replace: bool,
    ) -> Result<(), WorkerError> {
        let mut store = self.load_pins()?;
        store.pin(endpoint, key, replace).map_err(|err| WorkerError {
            code: err.code().to_string(),
            message: err.to_string(),
            retry: RetryClass::UserAction,
            mutation_started: false,
        })
    }

    async fn probe_host_key(
        &mut self,
        endpoint: &Endpoint,
        interface: Option<String>,
    ) -> Result<(HostKey, Option<HostKey>), WorkerError> {
        validate_route_with_helper(&mut self.helper, endpoint, interface.as_deref()).map_err(WorkerError::from)?;
        let pin_store = self.load_pins()?;
        let pinned = pin_store.lookup(endpoint);
        let key = ssh::probe_host_key(endpoint).await.map_err(WorkerError::from)?;
        Ok((key, pinned))
    }

    async fn connect_and_identify(
        &mut self,
        endpoint: &Endpoint,
        pin: &HostKey,
        auth: &AuthChoice,
        password: Option<&Zeroizing<String>>,
    ) -> Result<ActiveSession, WorkerError> {
        let store = self.load_pins()?;
        match store.lookup(endpoint) {
            Some(stored)
                if stored.fingerprint == pin.fingerprint
                    && stored.public_key == pin.public_key => {}
            Some(_) => {
                return Err(WorkerError::new(
                    "host_key_changed",
                    "The host key does not match the pin stored for this address.",
                    RetryClass::UserAction,
                ))
            }
            None => {
                return Err(WorkerError::new(
                    "host_key_not_pinned",
                    "The host key must be confirmed and pinned before credentials are sent.",
                    RetryClass::UserAction,
                ))
            }
        }
        let connect = tokio::time::timeout(
            Duration::from_secs(25),
            ssh::connect_verified(endpoint, pin, auth, password),
        )
        .await
        .map_err(|_| {
            WorkerError::new(
                "connection_unavailable",
                "The SSH connection timed out. Check the NAC network, power and address.",
                RetryClass::FreshCheckRequired,
            )
        })?
        .map_err(WorkerError::from)?;
        let (handle, accepted) = connect;
        let identity = match self.identify_session(&handle).await {
            Ok(identity) => identity,
            Err(err) => {
                ssh::close(&handle).await;
                return Err(err);
            }
        };
        Ok(ActiveSession {
            handle,
            endpoint: endpoint.clone(),
            pin: accepted,
            identity,
        })
    }

    async fn inspect_text(&mut self, handle: &Handle<KeyHandler>) -> Result<String, WorkerError> {
        let script = self
            .helper
            .request(json!({"op": "remote_script", "name": "inspect"}))
            .and_then(|v| v.get("script").and_then(|s| s.as_str()).map(|s| s.to_string()).ok_or_else(|| HelperError::new("helper_protocol_error", "Missing inspect script.", true)))
            .map_err(map_helper_error)?;
        let out = ssh::exec(handle, &script, None, 256 * 1024, None, Duration::from_secs(45), None)
            .await
            .map_err(WorkerError::from)?;
        if out.code != Some(0) && out.code.is_some() {
            return Err(WorkerError::new(
                "inspect_failed",
                "The target did not complete the read-only inspection.",
                RetryClass::FreshCheckRequired,
            ));
        }
        String::from_utf8(out.stdout).map_err(|_| {
            WorkerError::new(
                "inspect_failed",
                "The target inspection output was not valid UTF-8.",
                RetryClass::FreshCheckRequired,
            )
        })
    }

    async fn identify_session(
        &mut self,
        handle: &Handle<KeyHandler>,
    ) -> Result<TargetIdentity, WorkerError> {
        let text = self.inspect_text(handle).await?;
        let response = self
            .helper
            .request(json!({"op": "parse_remote", "kind": "identify", "text": text}))
            .map_err(map_helper_error)?;
        let identity_value = response.get("identity").ok_or_else(|| {
            WorkerError::new("identify_failed", "Target identity could not be read.", RetryClass::FreshCheckRequired)
        })?;
        parse_identity(identity_value).map_err(|msg| {
            WorkerError::new("identify_failed", msg, RetryClass::FreshCheckRequired)
        })
    }

    async fn run_checks(&mut self, run_id: &str, endpoint: &Endpoint, pin: &HostKey) {
        let Some(session) = self.session.take() else {
            self.emit(
                run_id,
                WorkerEventPayload::ChecksFailed(WorkerError::new(
                    "not_connected",
                    "Connect to the NAC before running checks.",
                    RetryClass::UserAction,
                )),
            );
            return;
        };
        if session.endpoint != *endpoint || session.pin.fingerprint != pin.fingerprint {
            self.session = Some(session);
            self.emit(
                run_id,
                WorkerEventPayload::ChecksFailed(WorkerError::new(
                    "identity_changed",
                    "The connected target no longer matches the selected endpoint and pin.",
                    RetryClass::FreshCheckRequired,
                )),
            );
            return;
        }
        let result = async {
            let text = self.inspect_text(&session.handle).await?;
            let response = self
                .helper
                .request(json!({"op": "parse_remote", "kind": "checks", "text": text}))
                .map_err(map_helper_error)?;
            parse_checks(&response)
        }
        .await;
        self.session = Some(session);
        match result {
            Ok((checks, existing_install, stock_sha256, state_digest)) => self.emit(
                run_id,
                WorkerEventPayload::ChecksReady {
                    checks,
                    existing_install,
                    stock_sha256,
                    state_digest,
                },
            ),
            Err(err) => self.emit(run_id, WorkerEventPayload::ChecksFailed(err)),
        }
    }

    async fn run_backup(
        &mut self,
        run_id: &str,
        destination: &Path,
        passphrase: Zeroizing<String>,
    ) {
        let Some(session) = self.session.take() else {
            self.emit(
                run_id,
                WorkerEventPayload::BackupFailed(WorkerError::new(
                    "not_connected",
                    "Connect to the NAC before creating a backup.",
                    RetryClass::UserAction,
                )),
            );
            return;
        };
        let result = async {
            if destination.as_os_str().is_empty() {
                return Err(WorkerError::new(
                    "backup_destination_missing",
                    "Choose where to save the encrypted backup.",
                    RetryClass::UserAction,
                ));
            }
            if destination.exists() {
                return Err(WorkerError::new(
                    "backup_destination_exists",
                    "The backup destination already exists. Choose a new file name.",
                    RetryClass::UserAction,
                ));
            }
            let text = self.inspect_text(&session.handle).await?;
            let facts = self
                .helper
                .request(json!({"op": "parse_remote", "kind": "identify", "text": text}))
                .map_err(map_helper_error)?;
            let state_digest = facts
                .get("facts")
                .and_then(|f| f.get("state_digest"))
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string())
                .ok_or_else(|| {
                    WorkerError::new(
                        "backup_not_reinstall",
                        "There is no existing managed installation to back up.",
                        RetryClass::FreshCheckRequired,
                    )
                })?;
            let script = self
                .helper
                .request(json!({
                    "op": "remote_script",
                    "name": "backup",
                    "params": {"run_id": run_id, "expected_state_digest": state_digest},
                }))
                .and_then(|v| v.get("script").and_then(|s| s.as_str()).map(|s| s.to_string()).ok_or_else(|| HelperError::new("helper_protocol_error", "Missing backup script.", true)))
                .map_err(map_helper_error)?;
            let out = ssh::exec(
                &session.handle,
                &script,
                None,
                64 * 1024 * 1024,
                None,
                Duration::from_secs(180),
                None,
            )
            .await
            .map_err(WorkerError::from)?;
            if out.code != Some(0) {
                return Err(map_backup_exit(out.code.unwrap_or(255)));
            }
            let computed = backup::managed_digest_from_tar(&out.stdout).map_err(|err| WorkerError {
                code: err.code().to_string(),
                message: format!("The backup stream could not be verified: {err}"),
                retry: RetryClass::FreshCheckRequired,
                mutation_started: false,
            })?;
            if computed != state_digest {
                return Err(WorkerError::new(
                    "backup_state_changed",
                    "Backup data changed while it was being read. Try again after the checks.",
                    RetryClass::FreshCheckRequired,
                ));
            }
            let info = backup::seal_backup(&out.stdout, &passphrase, &state_digest, destination)
                .map_err(|err| WorkerError {
                    code: err.code().to_string(),
                    message: err.to_string(),
                    retry: match err {
                        backup::BackupError::PassphraseTooShort
                        | backup::BackupError::Io(_) => RetryClass::UserAction,
                        _ => RetryClass::FreshCheckRequired,
                    },
                    mutation_started: false,
                })?;
            Ok((info, state_digest))
        }
        .await;
        self.session = Some(session);
        match result {
            Ok((info, state_digest)) => self.emit(
                run_id,
                WorkerEventPayload::BackupFinished { info, state_digest },
            ),
            Err(err) => self.emit(run_id, WorkerEventPayload::BackupFailed(err)),
        }
    }

    async fn run_install(
        &mut self,
        run_id: &str,
        mode: InstallMode,
        tile: TilePlacement,
        release_digest: &str,
        stock_sha256: &str,
        state_digest: Option<String>,
        expected_version: &str,
    ) {
        let Some(session) = self.session.take() else {
            self.emit(
                run_id,
                WorkerEventPayload::InstallFailed(WorkerError::new(
                    "not_connected",
                    "The connection to the NAC is not available. Reconnect and recheck before installing.",
                    RetryClass::FreshCheckRequired,
                )),
            );
            return;
        };
        let cancel = self
            .cancels
            .register(run_id)
            .clone();
        let run_dir = self.data_dir.join("runs").join(run_id);
        let record = self.run_install_inner(
            run_id,
            &session,
            &run_dir,
            mode,
            tile,
            release_digest,
            stock_sha256,
            state_digest.clone(),
            expected_version,
            &cancel,
        )
        .await;
        let _ = fs::remove_dir_all(&run_dir);
        self.session = Some(session);
        if let Err(err) = record {
            let mutation_started = err.mutation_started;
            let cancelled = err.code == "cancelled";
            if cancelled {
                self.emit(run_id, WorkerEventPayload::InstallCancelled);
            } else {
                self.emit(run_id, WorkerEventPayload::InstallFailed(err));
            }
            if !mutation_started {
                // Ensure any validated staging directory that was left by a
                // completed stage is removed (only our run-owned directory).
                if let Some(session) = self.session.take() {
                    let _ = self.cleanup_remote_staging(run_id, &session.handle).await;
                    self.session = Some(session);
                }
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    async fn run_install_inner(
        &mut self,
        run_id: &str,
        session: &ActiveSession,
        run_dir: &Path,
        mode: InstallMode,
        tile: TilePlacement,
        release_digest: &str,
        stock_sha256: &str,
        state_digest: Option<String>,
        expected_version: &str,
        cancel: &Arc<AtomicBool>,
    ) -> Result<(), WorkerError> {
        let started = Instant::now();
        let emit_phase = |worker: &Worker, phase: InstallPhase| {
            worker.emit(run_id, WorkerEventPayload::InstallPhase(phase));
            worker.emit(
                run_id,
                WorkerEventPayload::InstallEvent(SafeEvent {
                    seq: 0,
                    elapsed_ms: started.elapsed().as_millis() as u64,
                    phase: phase_label(phase).into(),
                    kind: "phase".into(),
                    code: None,
                    detail: None,
                    bytes_done: None,
                    bytes_total: None,
                }),
            );
        };
        let check_cancel = |cancel: &Arc<AtomicBool>| -> Result<(), WorkerError> {
            if cancel.load(Ordering::SeqCst) {
                Err(WorkerError::new(
                    "cancelled",
                    "Cancelled before any target change.",
                    RetryClass::FreshCheckRequired,
                ))
            } else {
                Ok(())
            }
        };

        // Prepare private local run directory.
        if let Some(parent) = run_dir.parent() {
            fs::create_dir_all(parent)
                .map_err(|_| WorkerError::new("staging_io_failed", "Could not create a private staging directory.", RetryClass::FreshCheckRequired))?;
        }
        let _ = fs::remove_dir_all(run_dir);
        fs::create_dir(run_dir)
            .map_err(|_| WorkerError::new("staging_io_failed", "Could not create a private staging directory.", RetryClass::FreshCheckRequired))?;
        #[cfg(unix)]
        {
            let _ = fs::set_permissions(run_dir, fs::Permissions::from_mode(0o700));
        }

        // Phase: prepare pages (fetch the target's own stock page, verify it).
        emit_phase(self, InstallPhase::PreparePages);
        check_cancel(cancel)?;
        let fetch_script = self
            .helper
            .request(json!({"op": "remote_script", "name": "fetch_stock"}))
            .and_then(|v| v.get("script").and_then(|s| s.as_str()).map(|s| s.to_string()).ok_or_else(|| HelperError::new("helper_protocol_error", "Missing stock fetch script.", true)))
            .map_err(map_helper_error)?;
        let stock = ssh::exec(
            &session.handle,
            &fetch_script,
            None,
            4 * 1024 * 1024,
            Some(cancel.as_ref()),
            Duration::from_secs(45),
            None,
        )
        .await
        .map_err(WorkerError::from)?;
        if stock.code != Some(0) {
            return Err(WorkerError::new(
                "stock_fetch_failed",
                "Could not read the original Applications page from the target.",
                RetryClass::FreshCheckRequired,
            ));
        }
        check_cancel(cancel)?;
        let stock_path = run_dir.join("stock.qml");
        fs::write(&stock_path, &stock.stdout)
            .map_err(|_| WorkerError::new("staging_io_failed", "Could not write the fetched stock page to private staging.", RetryClass::FreshCheckRequired))?;

        // Phase: build bundle with the existing tools.
        emit_phase(self, InstallPhase::Build);
        check_cancel(cancel)?;
        // Re-verify the pinned release in the helper immediately before
        // packaging (also covers a helper respawn).
        let verified = self
            .helper
            .request(json!({"op": "verify_release"}))
            .and_then(|value| parse_release(&value))
            .map_err(map_helper_error)?;
        if verified.digest != release_digest {
            return Err(WorkerError::new(
                "release_changed",
                "The local release changed after the checks. Return to Prepare and verify it again.",
                RetryClass::FreshCheckRequired,
            ));
        }
        let bundle_path = run_dir.join("bundle.tar.gz");
        let response = self
            .helper
            .request(json!({
                "op": "prepare_bundle",
                "release_digest": release_digest,
                "stock_path": stock_path.to_string_lossy(),
                "out_path": bundle_path.to_string_lossy(),
                "tile": tile.cli_value(),
            }))
            .map_err(map_helper_error)?;
        let bundle = response.get("bundle").ok_or_else(|| {
            WorkerError::new("bundle_build_failed", "The bundle response was incomplete.", RetryClass::FreshCheckRequired)
        })?;
        let bundle_sha = bundle
            .get("sha256")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let bundle_size = bundle.get("size").and_then(|v| v.as_u64()).unwrap_or(0);
        let bundle_files = bundle.get("file_count").and_then(|v| v.as_u64()).unwrap_or(0) as u32;
        let observed_stock_sha = bundle
            .get("stock_sha256")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let stock_md5 = bundle
            .get("stock_md5")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        if observed_stock_sha != stock_sha256 {
            return Err(WorkerError::new(
                "stock_changed",
                "The target's stock page changed since the checks. Recheck before installing.",
                RetryClass::FreshCheckRequired,
            ));
        }
        if bundle_sha.len() != 64 || bundle_size == 0 || bundle_files == 0 {
            return Err(WorkerError::new(
                "bundle_build_failed",
                "The install bundle was incomplete.",
                RetryClass::FreshCheckRequired,
            ));
        }
        check_cancel(cancel)?;

        if mode == InstallMode::Fresh {
            let backup_dir = crate::controller::default_backup_dir();
            backup::save_preinstall_snapshot(
                &backup_dir,
                &session.endpoint.display(),
                session.identity.firmware.as_deref(),
                expected_version,
                &stock.stdout,
            )
            .map_err(|err| {
                WorkerError::new(
                    "snapshot_io_failed",
                    format!("Could not save pre-install snapshot to this computer: {err}"),
                    RetryClass::FreshCheckRequired,
                )
            })?;
        }

        let scripts = self
            .helper
            .request(json!({
                "op": "remote_script",
                "name": "install",
                "params": {
                    "run_id": run_id,
                    "bundle_sha256": bundle_sha,
                    "stock_sha256": stock_sha256,
                    "stock_md5": stock_md5,
                    "expected_version": expected_version,
                    "mode": if mode == InstallMode::Reinstall { "reinstall" } else { "fresh" },
                    "tile": tile.cli_value(),
                    "expected_state_digest": state_digest,
                }
            }))
            .map_err(map_helper_error)?;
        let stage_script = scripts
            .get("stage_script")
            .and_then(|v| v.as_str())
            .ok_or_else(|| WorkerError::new("helper_protocol_error", "Missing stage script.", RetryClass::FreshCheckRequired))?
            .to_string();
        let commit_script = scripts
            .get("commit_script")
            .and_then(|v| v.as_str())
            .ok_or_else(|| WorkerError::new("helper_protocol_error", "Missing commit script.", RetryClass::FreshCheckRequired))?
            .to_string();

        // Phase: transfer and validate in a private target run directory.
        let bundle_bytes = fs::read(&bundle_path).map_err(|_| {
            WorkerError::new("staging_io_failed", "Could not read the private bundle file.", RetryClass::FreshCheckRequired)
        })?;
        emit_phase(self, InstallPhase::Transfer);
        let events = self.events.clone();
        let next_seq = self.seq.clone();
        let progress_run = run_id.to_string();
        let total = bundle_bytes.len() as u64;
        let mut last_reported = 0u64;
        let stage_result = {
            let mut on_progress = |done: u64, total: u64| {
                if done.saturating_sub(last_reported) >= 256 * 1024 || done == total {
                    last_reported = done;
                    let _ = events.try_send(WorkerEvent {
                        run_id: progress_run.clone(),
                        seq: next_seq.fetch_add(1, Ordering::SeqCst),
                        payload: WorkerEventPayload::InstallProgress {
                            phase: InstallPhase::Transfer,
                            done: Some(done),
                            total: Some(total),
                        },
                    });
                }
            };
            ssh::exec(
                &session.handle,
                &stage_script,
                Some(&bundle_bytes),
                64 * 1024,
                Some(cancel.as_ref()),
                Duration::from_secs(240),
                Some(&mut on_progress),
            )
            .await
        };
        let stage = match stage_result {
            Ok(out) => out,
            Err(err) if err.code == "cancelled" => {
                return Err(WorkerError::new(
                    "cancelled",
                    "Cancelled before any target change.",
                    RetryClass::FreshCheckRequired,
                ));
            }
            Err(err) => return Err(WorkerError::from(err)),
        };
        if cancel.load(Ordering::SeqCst) {
            return Err(WorkerError::new(
                "cancelled",
                "Cancelled before any target change.",
                RetryClass::FreshCheckRequired,
            ));
        }
        if stage.code != Some(0) {
            return Err(map_stage_exit(stage.code.unwrap_or(255)));
        }
        if !stdout_has_marker(&stage, "NACTOPUS_DESKTOP_STAGE=ok") {
            return Err(WorkerError::new(
                "stage_not_confirmed",
                "The target did not confirm bundle validation.",
                RetryClass::FreshCheckRequired,
            ));
        }
        self.emit(
            run_id,
            WorkerEventPayload::InstallProgress {
                phase: InstallPhase::Validate,
                done: Some(total),
                total: Some(total),
            },
        );
        self.emit(run_id, WorkerEventPayload::InstallPhase(InstallPhase::Validate));
        check_cancel(cancel)?;

        // From here on the target may mutate. Cancellation is deferred to the
        // safe completion/unwind path; the controller locks Cancel on Commit.
        emit_phase(self, InstallPhase::Commit);
        let commit = ssh::exec(
            &session.handle,
            &commit_script,
            None,
            64 * 1024,
            None,
            Duration::from_secs(300),
            None,
        )
        .await
        .map_err(|err| WorkerError {
            code: if err.code == "operation_timeout" {
                "commit_outcome_unknown".into()
            } else {
                "connection_lost_during_commit".into()
            },
            message: "The connection was lost while the target was committing the install. Outcome unknown; reconnect and inspect the marker before any retry.".into(),
            retry: RetryClass::RecoveryRequired,
            mutation_started: true,
        })?;
        if commit.code != Some(0) {
            let mut err = map_commit_exit(commit.code.unwrap_or(255));
            if err.mutation_started {
                err.mutation_started = true;
            }
            return Err(err);
        }
        if !stdout_has_marker(&commit, "NACTOPUS_DESKTOP_COMMIT=ok") {
            let mut err = WorkerError::new(
                "commit_not_confirmed",
                "The target did not confirm the commit.",
                RetryClass::RecoveryRequired,
            );
            err.mutation_started = true;
            return Err(err);
        }
        self.emit(run_id, WorkerEventPayload::InstallPhase(InstallPhase::Inspect));

        // Phase: inspect and verify before restart.
        let text = self.inspect_text(&session.handle).await?;
        let response = self
            .helper
            .request(json!({
                "op": "parse_remote",
                "kind": "verify_install",
                "text": text,
                "params": {
                    "expected_version": expected_version,
                    "mode": if mode == InstallMode::Reinstall { "reinstall" } else { "fresh" },
                    "expected_root_ro": session.identity.root_mount_readonly,
                    "expected_state_digest": state_digest,
                    "stock_sha256": stock_sha256,
                    "bundle_files": bundle_files,
                }
            }))
            .map_err(map_helper_error)?;
        let ok = response.get("ok").and_then(|v| v.as_bool()).unwrap_or(false);
        let verification: Option<DeployVerification> = response
            .get("verification")
            .cloned()
            .and_then(|v| serde_json::from_value(v).ok());
        if !ok || verification.is_none() {
            let mut err = WorkerError::new(
                "post_install_verification_failed",
                "The install committed, but pre-restart verification did not pass. Inspect the target before restarting or retrying.",
                RetryClass::RecoveryRequired,
            );
            err.mutation_started = true;
            return Err(err);
        }
        // Clear the durable operation marker only after pre-restart
        // verification succeeded under the target lock.
        let finalize = self
            .helper
            .request(json!({
                "op": "remote_script",
                "name": "finalize_install",
                "params": {"run_id": run_id, "expected_version": expected_version},
            }))
            .and_then(|v| v.get("script").and_then(|s| s.as_str()).map(|s| s.to_string()).ok_or_else(|| HelperError::new("helper_protocol_error", "Missing finalize script.", true)))
            .map_err(map_helper_error)?;
        let fin = ssh::exec(
            &session.handle,
            &finalize,
            None,
            4096,
            None,
            Duration::from_secs(30),
            None,
        )
        .await
        .map_err(|_| {
            let mut err = WorkerError::new(
                "finalize_outcome_unknown",
                "The target did not confirm clearing the operation marker. Inspect the target before retrying.",
                RetryClass::RecoveryRequired,
            );
            err.mutation_started = true;
            err
        })?;
        if fin.code != Some(0) || !stdout_has_marker(&fin, "NACTOPUS_DESKTOP_FINALIZE=ok") {
            let mut err = map_commit_exit(fin.code.unwrap_or(255));
            err.mutation_started = true;
            err.retry = RetryClass::RecoveryRequired;
            err.code = "finalize_not_confirmed".into();
            err.message = "Pre-restart verification passed, but clearing the operation marker was not confirmed. Inspect the target before retrying.".into();
            return Err(err);
        }
        self.emit(
            run_id,
            WorkerEventPayload::InstallEvent(SafeEvent {
                seq: 0,
                elapsed_ms: started.elapsed().as_millis() as u64,
                phase: "inspect".into(),
                kind: "complete".into(),
                code: None,
                detail: None,
                bytes_done: Some(total),
                bytes_total: Some(total),
            }),
        );
        self.emit(
            run_id,
            WorkerEventPayload::InstallFinished {
                verification: verification.unwrap(),
                install_digest: bundle_sha,
                stock_sha256: stock_sha256.to_string(),
            },
        );
        Ok(())
    }

    async fn cleanup_remote_staging(
        &mut self,
        run_id: &str,
        handle: &Handle<KeyHandler>,
    ) -> Result<(), WorkerError> {
        let script = self
            .helper
            .request(json!({
                "op": "remote_script",
                "name": "cleanup_run",
                "params": {"run_id": run_id},
            }))
            .and_then(|v| v.get("script").and_then(|s| s.as_str()).map(|s| s.to_string()).ok_or_else(|| HelperError::new("helper_protocol_error", "Missing cleanup script.", true)))
            .map_err(map_helper_error)?;
        let _ = ssh::exec(handle, &script, None, 4096, None, Duration::from_secs(15), None).await;
        Ok(())
    }

    async fn read_diagnostics(&mut self, run_id: &str) {
        let Some(session) = self.session.take() else {
            self.emit(
                run_id,
                WorkerEventPayload::DiagnosticsFailed(WorkerError::new(
                    "not_connected",
                    "Reconnect to the NAC before reading diagnostics.",
                    RetryClass::UserAction,
                )),
            );
            return;
        };
        let result = async {
            let text = self.inspect_text(&session.handle).await?;
            let response = self
                .helper
                .request(json!({"op": "parse_remote", "kind": "diagnostics", "text": text}))
                .map_err(map_helper_error)?;
            let summary = response.get("summary").cloned().ok_or_else(|| {
                WorkerError::new("diagnostics_failed", "Diagnostics summary was incomplete.", RetryClass::FreshCheckRequired)
            })?;
            serde_json::from_value::<DiagnosticsSummary>(summary).map_err(|_| {
                WorkerError::new("diagnostics_failed", "Diagnostics summary could not be parsed.", RetryClass::FreshCheckRequired)
            })
        }
        .await;
        self.session = Some(session);
        match result {
            Ok(summary) => self.emit(run_id, WorkerEventPayload::DiagnosticsReady(summary)),
            Err(err) => self.emit(run_id, WorkerEventPayload::DiagnosticsFailed(err)),
        }
    }

    #[allow(clippy::too_many_arguments)]
    async fn reconnect(
        &mut self,
        run_id: &str,
        endpoint: &Endpoint,
        pin: &HostKey,
        auth: &AuthChoice,
        password: Option<&Zeroizing<String>>,
        boot_before: &str,
        expected_version: &str,
    ) {
        let store = match self.load_pins() {
            Ok(s) => s,
            Err(err) => {
                self.emit(run_id, WorkerEventPayload::ReconnectFailed(err));
                return;
            }
        };
        match store.lookup(endpoint) {
            Some(stored)
                if stored.fingerprint == pin.fingerprint
                    && stored.public_key == pin.public_key => {}
            Some(_) => {
                self.emit(
                    run_id,
                    WorkerEventPayload::ReconnectFailed(WorkerError::new(
                        "host_key_changed",
                        "The NAC presented a different host key than the saved pin. Connection blocked.",
                        RetryClass::RecoveryRequired,
                    )),
                );
                return;
            }
            None => {
                self.emit(
                    run_id,
                    WorkerEventPayload::ReconnectFailed(WorkerError::new(
                        "host_key_not_pinned",
                        "No pin is stored for this NAC address.",
                        RetryClass::UserAction,
                    )),
                );
                return;
            }
        }
        let connect = tokio::time::timeout(
            Duration::from_secs(25),
            ssh::connect_verified(endpoint, pin, auth, password),
        )
        .await;
        let (handle, accepted) = match connect {
            Err(_) => {
                self.emit(
                    run_id,
                    WorkerEventPayload::ReconnectFailed(WorkerError::new(
                        "connection_unavailable",
                        "Connection timed out. The NAC may still be restarting; check network and power, then reconnect.",
                        RetryClass::UserAction,
                    )),
                );
                return;
            }
            Ok(Err(err)) => {
                let mut werr = WorkerError::from(err);
                if werr.code == "connection_unavailable" {
                    werr.retry = RetryClass::UserAction;
                    werr.message = "The NAC is not reachable yet. Wait for it to finish restarting, then reconnect.".into();
                }
                self.emit(run_id, WorkerEventPayload::ReconnectFailed(werr));
                return;
            }
            Ok(Ok(pair)) => pair,
        };
        let result = async {
            let text = self.inspect_text(&handle).await?;
            let identify = self
                .helper
                .request(json!({"op": "parse_remote", "kind": "identify", "text": text}))
                .map_err(map_helper_error)?;
            let identity = parse_identity(identify.get("identity").unwrap_or(&Value::Null))
                .map_err(|msg| WorkerError::new("identify_failed", msg, RetryClass::FreshCheckRequired))?;
            if !identity.root {
                return Err(WorkerError::new(
                    "insufficient_permissions",
                    "Connected as a non-root user; root is required to verify Nactopus services.",
                    RetryClass::UserAction,
                ));
            }
            let response = self
                .helper
                .request(json!({
                    "op": "parse_remote",
                    "kind": "verify_post",
                    "text": text,
                    "params": {"expected_version": expected_version, "boot_before": boot_before},
                }))
                .map_err(map_helper_error)?;
            let verification: PostRestartVerification = serde_json::from_value(
                response.get("verification").cloned().unwrap_or(Value::Null),
            )
            .map_err(|_| WorkerError::new("verify_failed", "Post-restart verification output was incomplete.", RetryClass::FreshCheckRequired))?;
            Ok((identity, verification))
        }
        .await;
        match result {
            Ok((identity, verification)) => {
                self.session = Some(ActiveSession {
                    handle,
                    endpoint: endpoint.clone(),
                    pin: accepted,
                    identity,
                });
                self.emit(run_id, WorkerEventPayload::ReconnectFinished(verification));
            }
            Err(err) => {
                ssh::close(&handle).await;
                self.emit(run_id, WorkerEventPayload::ReconnectFailed(err));
            }
        }
    }

    async fn inspect_outcome(&mut self, run_id: &str, expected_version: &str) {
        let Some(session) = self.session.take() else {
            self.emit(
                run_id,
                WorkerEventPayload::OutcomeInspectFailed(WorkerError::new(
                    "not_connected",
                    "Reconnect to the same pinned NAC to inspect the outcome before any retry.",
                    RetryClass::RecoveryRequired,
                )),
            );
            return;
        };
        let result = async {
            let text = self.inspect_text(&session.handle).await?;
            let response = self
                .helper
                .request(json!({
                    "op": "parse_remote",
                    "kind": "inspect_outcome",
                    "text": text,
                    "params": {"expected_version": expected_version},
                }))
                .map_err(map_helper_error)?;
            let state = match response.get("state").and_then(|v| v.as_str()).unwrap_or("unknown") {
                "committed" => OutcomeState::Committed,
                "rolled_back" => OutcomeState::RolledBack,
                "partial" => OutcomeState::Partial,
                "marker_present" => OutcomeState::MarkerPresent,
                _ => OutcomeState::Unknown,
            };
            let verification: Option<DeployVerification> = response
                .get("verification")
                .cloned()
                .filter(|v| !v.is_null())
                .and_then(|v| serde_json::from_value(v).ok());
            let rescue: DiagnosticsSummary = serde_json::from_value(
                response.get("rescue").cloned().unwrap_or(Value::Null),
            )
            .unwrap_or_default();
            Ok((state, verification, rescue))
        }
        .await;
        self.session = Some(session);
        match result {
            Ok((state, verification, rescue)) => self.emit(
                run_id,
                WorkerEventPayload::OutcomeInspected {
                    state,
                    verification,
                    rescue,
                },
            ),
            Err(err) => self.emit(run_id, WorkerEventPayload::OutcomeInspectFailed(err)),
        }
    }
}

fn validate_route_with_helper(
    helper: &mut HelperClient,
    endpoint: &Endpoint,
    interface: Option<&str>,
) -> Result<(), ssh::SshError> {
    let response = helper
        .request(json!({
            "op": "validate_route",
            "host": endpoint.host,
            "port": endpoint.port,
            "interface": interface,
        }))
        .map_err(|err| {
            ssh::SshError::new(
                if err.code == "no_route" || err.code == "ambiguous_route" {
                    &err.code
                } else if err.code == "invalid_argument" {
                    "invalid_endpoint"
                } else {
                    "route_check_failed"
                },
                err.message,
                err.retryable || err.code == "route_check_failed",
            )
        })?;
    if response.get("ok").and_then(|v| v.as_bool()) == Some(true) {
        Ok(())
    } else {
        Err(ssh::SshError::new(
            "no_route",
            "No usable route to the NAC on the selected interface.",
            true,
        ))
    }
}

fn parse_release(value: &Value) -> Result<ReleaseInfo, HelperError> {
    let release = value.get("release").cloned().ok_or_else(|| {
        HelperError::new("helper_protocol_error", "Release response was incomplete.", true)
    })?;
    serde_json::from_value(release).map_err(|_| {
        HelperError::new("helper_protocol_error", "Release response could not be parsed.", true)
    })
}

fn parse_interfaces(value: &Value) -> Result<Vec<InterfaceInfo>, HelperError> {
    let list = value.get("interfaces").cloned().ok_or_else(|| {
        HelperError::new("helper_protocol_error", "Interface response was incomplete.", true)
    })?;
    serde_json::from_value(list).map_err(|_| {
        HelperError::new("helper_protocol_error", "Interface response could not be parsed.", true)
    })
}

fn parse_candidates(value: &Value) -> Result<Vec<Candidate>, HelperError> {
    #[derive(serde::Deserialize)]
    struct RawCandidate {
        host: String,
        port: u16,
        interface: String,
        advertised_name: String,
        last_seen_ms: u64,
        source: String,
    }
    let list = value.get("candidates").cloned().ok_or_else(|| {
        HelperError::new("helper_protocol_error", "Browse response was incomplete.", true)
    })?;
    let raw: Vec<RawCandidate> = serde_json::from_value(list).map_err(|_| {
        HelperError::new("helper_protocol_error", "Browse response could not be parsed.", true)
    })?;
    Ok(raw
        .into_iter()
        .map(|c| Candidate {
            endpoint: Endpoint {
                host: c.host,
                port: c.port,
            },
            interface: c.interface,
            advertised_name: c.advertised_name,
            last_seen_ms: c.last_seen_ms,
            source: c.source,
        })
        .collect())
}

fn parse_identity(value: &Value) -> Result<TargetIdentity, String> {
    let obj = value.as_object().ok_or("Target identity is incomplete.")?;
    let open_my_nac = match obj.get("open_my_nac") {
        Some(Value::Object(map)) => map
            .get("detected")
            .and_then(|d| d.get("label"))
            .and_then(|l| l.as_str())
            .map(|l| SetupEvidence::Detected(sanitize_token(l, 80)))
            .unwrap_or(SetupEvidence::Unknown),
        _ => SetupEvidence::Unknown,
    };
    Ok(TargetIdentity {
        uid: obj.get("uid").and_then(|v| v.as_u64()).unwrap_or(65534) as u32,
        user: obj
            .get("user")
            .and_then(|v| v.as_str())
            .map(|s| sanitize_token(s, 64))
            .unwrap_or_else(|| "unknown".into()),
        root: obj.get("root").and_then(|v| v.as_bool()).unwrap_or(false),
        installed_version: obj
            .get("installed_version")
            .and_then(|v| v.as_str())
            .map(|s| sanitize_token(s, 32)),
        firmware: obj
            .get("firmware")
            .and_then(|v| v.as_str())
            .map(|s| sanitize_token(s, 64)),
        wave: obj
            .get("wave")
            .and_then(|v| v.as_str())
            .map(|s| sanitize_token(s, 32)),
        hardware: obj
            .get("hardware")
            .and_then(|v| v.as_array())
            .map(|a| {
                a.iter()
                    .filter_map(|v| v.as_str())
                    .map(|s| sanitize_token(s, 64))
                    .filter(|s| !s.is_empty())
                    .take(16)
                    .collect()
            })
            .unwrap_or_default(),
        boot_id: obj
            .get("boot_id")
            .and_then(|v| v.as_str())
            .map(|s| sanitize_token(s, 128))
            .unwrap_or_default(),
        root_mount_readonly: obj
            .get("root_mount_readonly")
            .and_then(|v| v.as_bool())
            .unwrap_or(false),
        overlay_mounted: obj
            .get("overlay_mounted")
            .and_then(|v| v.as_bool())
            .unwrap_or(false),
        open_my_nac,
        user_reported_open_my_nac: false,
        state_digest: obj
            .get("state_digest")
            .and_then(|v| v.as_str())
            .map(|s| s.to_string()),
    })
}

fn parse_checks(
    value: &Value,
) -> Result<(Vec<CheckResult>, bool, Option<String>, Option<String>), WorkerError> {
    let checks: Vec<CheckResult> = serde_json::from_value(
        value.get("checks").cloned().unwrap_or(Value::Null),
    )
    .map_err(|_| {
        WorkerError::new("checks_parse_failed", "Read-only check results could not be parsed.", RetryClass::FreshCheckRequired)
    })?;
    let existing = value
        .get("existing_install")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    let stock_sha = value
        .get("stock_sha256")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());
    let state_digest = value
        .get("state_digest")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());
    Ok((checks, existing, stock_sha, state_digest))
}

fn map_helper_error(err: HelperError) -> WorkerError {
    let retry = match err.code.as_str() {
        code if code.starts_with("release_")
            || code.starts_with("stock_digest")
            || code == "helper_repo_invalid"
            || code == "helper_repo_missing"
            || code == "helper_missing" =>
        {
            RetryClass::Permanent
        }
        "invalid_argument" | "unknown_operation" | "browse_unavailable" => RetryClass::UserAction,
        "stock_page_mismatch" | "stock_digest_mismatch" | "stock_missing" | "stock_too_large" => {
            RetryClass::FreshCheckRequired
        }
        _ if err.retryable => RetryClass::FreshCheckRequired,
        _ => RetryClass::UserAction,
    };
    WorkerError {
        code: err.code,
        message: err.message,
        retry,
        mutation_started: false,
    }
}

fn map_backup_exit(code: u32) -> WorkerError {
    match code {
        40 => WorkerError::new("lock_busy", "Another installer operation is using the target. Wait for it to finish or restart the NAC, then try again.", RetryClass::UserAction),
        42 => WorkerError::new("insufficient_permissions", "Root SSH authorization is required to back up manager data.", RetryClass::UserAction),
        43 => WorkerError::new("operation_marker_present", "An unfinished operation marker exists on the target. Inspect recovery steps before continuing.", RetryClass::RecoveryRequired).mutation(),
        51 => WorkerError::new("state_changed", "The target's managed data changed since the checks. Recheck and try again.", RetryClass::FreshCheckRequired),
        52 => WorkerError::new("not_reinstall", "The existing installation is not in a recognized state for backup.", RetryClass::FreshCheckRequired),
        57 => WorkerError::new("backup_empty", "No managed data paths were found to back up.", RetryClass::FreshCheckRequired),
        _ => WorkerError::new("backup_failed", "The target could not produce a consistent backup stream. Nothing was accepted.", RetryClass::FreshCheckRequired),
    }
}

fn map_stage_exit(code: u32) -> WorkerError {
    match code {
        42 => WorkerError::new("insufficient_permissions", "Root SSH authorization is required.", RetryClass::UserAction),
        44 => WorkerError::new("bundle_digest_mismatch", "The transferred bundle did not match its verified digest. Nothing was installed.", RetryClass::FreshCheckRequired),
        45 => WorkerError::new("bundle_extract_failed", "The bundle could not be unpacked on the target. Nothing was installed.", RetryClass::FreshCheckRequired),
        46 => WorkerError::new("bundle_manifest_mismatch", "The unpacked bundle failed its file checksum manifest. Nothing was installed.", RetryClass::FreshCheckRequired),
        47 => WorkerError::new("bundle_unsafe_entry", "The bundle contained a link or special file and was rejected.", RetryClass::Permanent),
        58 => WorkerError::new("staging_conflict", "The private target staging path already exists. Wait or restart the NAC, then try again.", RetryClass::FreshCheckRequired),
        _ => WorkerError::new("transfer_failed", "The bundle transfer or validation failed before any mutation.", RetryClass::FreshCheckRequired),
    }
}

fn map_commit_exit(code: u32) -> WorkerError {
    let before = |code: &str, message: &str, retry: RetryClass| WorkerError::new(code, message, retry);
    let after = |code: &str, message: &str, retry: RetryClass| WorkerError {
        code: code.to_string(),
        message: message.to_string(),
        retry,
        mutation_started: true,
    };
    match code {
        40 => before("lock_busy", "Another installer operation is using the target. Wait for it to finish, then try again.", RetryClass::UserAction),
        42 => before("insufficient_permissions", "Root SSH authorization is required.", RetryClass::UserAction),
        43 => after("operation_marker_present", "An unfinished target operation marker exists. Outcome unknown; inspect before any retry.", RetryClass::RecoveryRequired),
        44 => before("bundle_digest_mismatch", "The staged bundle digest changed on the target. Nothing was changed.", RetryClass::FreshCheckRequired),
        45 => before("bundle_extract_failed", "The staged bundle could not be validated under the target lock.", RetryClass::FreshCheckRequired),
        46 => before("bundle_manifest_mismatch", "The staged bundle failed its checksum manifest under the lock.", RetryClass::FreshCheckRequired),
        47 => before("bundle_unsafe_entry", "The bundle contained an unsafe entry.", RetryClass::Permanent),
        48 | 49 | 50 => before("stock_changed", "The target's original Applications page changed or no longer matches the release-approved stock digest. Nothing was changed.", RetryClass::FreshCheckRequired),
        51 => before("state_changed", "Managed target data changed after the backup. Recheck and back up again; nothing was changed.", RetryClass::FreshCheckRequired),
        52 | 53 => before("install_state_conflict", "The install destination changed since the checks. Recheck before retrying.", RetryClass::FreshCheckRequired),
        54 => after("install_failed", "The target install script failed during commit. An operation marker remains; outcome unknown. Follow recovery instructions.", RetryClass::RecoveryRequired),
        55 => after("version_mismatch", "The deployed version did not match after commit. Inspect the target before retrying.", RetryClass::RecoveryRequired),
        56 => after("reinstall_journal_present", "The reinstall journal remains after commit. Outcome unknown; inspect before retrying.", RetryClass::RecoveryRequired),
        58 | 59 => before("staging_conflict", "The staged bundle or operation marker could not be prepared safely. Nothing was changed.", RetryClass::FreshCheckRequired),
        _ => after("commit_outcome_unknown", "The commit result was not confirmed. Outcome unknown; inspect the target before retrying.", RetryClass::RecoveryRequired),
    }
}

fn stdout_has_marker(out: &ExecOutput, marker: &str) -> bool {
    let text = String::from_utf8_lossy(&out.stdout);
    text.lines().any(|line| line.trim() == marker)
}

fn phase_label(phase: InstallPhase) -> &'static str {
    match phase {
        InstallPhase::PreparePages => "prepare_pages",
        InstallPhase::Build => "build",
        InstallPhase::Transfer => "transfer",
        InstallPhase::Validate => "validate",
        InstallPhase::Commit => "commit",
        InstallPhase::Inspect => "inspect",
    }
}

/// Handle local report saves in the UI layer by synthesizing the standard
/// worker events, keeping the controller's event path uniform.
pub fn local_event(run_id: &str, payload: WorkerEventPayload) -> WorkerEvent {
    WorkerEvent {
        run_id: run_id.to_string(),
        seq: 0,
        payload,
    }
}
