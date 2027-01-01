//! Typed, transport-independent wizard controller.
//!
//! The controller owns the state machine, staleness rules, consent and the
//! bounded allowlisted operation log. It returns `Effect` values for the UI
//! layer to hand to the worker; it never performs I/O itself.

use crate::diagnostics::{
    DiagnosticsSummary, Report, ReportBackup, log_entry_from_safe_event, now_unix, report_checks,
};
use crate::endpoint::{AddressError, Endpoint, parse_endpoint, validate_endpoint};
use crate::hostkey::validate_host_key;
use crate::model::*;
use std::collections::VecDeque;
use std::path::PathBuf;
use std::time::Instant;
use zeroize::Zeroizing;

pub const MAX_LOG_ENTRIES: usize = 200;
pub const CHECKS_TTL_SECONDS: u64 = 120;
pub const CANDIDATE_TTL_MS: u64 = 30_000;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ReleaseStatus {
    Pending,
    Verifying,
    Verified,
    Failed,
}

#[derive(Clone, Debug)]
pub struct ReleaseState {
    pub status: ReleaseStatus,
    pub info: Option<ReleaseInfo>,
    pub error: Option<WorkerError>,
}

#[derive(Clone, Debug, Default)]
pub struct PrepareState {
    pub ack_parked: bool,
    pub ack_power: bool,
    pub ack_permission: bool,
}

impl PrepareState {
    pub fn all_acked(&self) -> bool {
        self.ack_parked && self.ack_power && self.ack_permission
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BrowseStatus {
    Idle,
    Listening,
    Candidates,
    Empty,
    Failed,
}

#[derive(Clone, Debug)]
pub struct FindState {
    pub interfaces: Vec<InterfaceInfo>,
    pub selected_interface: Option<String>,
    pub browse: BrowseStatus,
    pub browse_run_id: Option<String>,
    pub browse_error: Option<WorkerError>,
    pub candidates: Vec<Candidate>,
    pub manual_host: String,
    pub manual_port: String,
    pub manual_error: Option<AddressError>,
    pub selected: Option<Endpoint>,
    pub selected_from_manual: bool,
    pub notice: Option<String>,
}

impl Default for FindState {
    fn default() -> Self {
        Self {
            interfaces: Vec::new(),
            selected_interface: None,
            browse: BrowseStatus::Idle,
            browse_run_id: None,
            browse_error: None,
            candidates: Vec::new(),
            manual_host: String::new(),
            manual_port: "22".into(),
            manual_error: None,
            selected: None,
            selected_from_manual: false,
            notice: None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ConnectPhase {
    Idle,
    ProbingIdentity,
    FirstUseTrust,
    AwaitingCredentials,
    Authenticating,
    Connected,
    HostKeyChanged,
    InsufficientPermissions,
    Failed,
}

impl ConnectPhase {
    pub fn label(self) -> &'static str {
        match self {
            ConnectPhase::Idle => "Not connected",
            ConnectPhase::ProbingIdentity => "Connecting and reading host key",
            ConnectPhase::FirstUseTrust => "Compare the host key fingerprint",
            ConnectPhase::AwaitingCredentials => "Choose how to authenticate",
            ConnectPhase::Authenticating => "Authenticating and identifying",
            ConnectPhase::Connected => "Connected read-only",
            ConnectPhase::HostKeyChanged => "Host key changed — blocked",
            ConnectPhase::InsufficientPermissions => "Insufficient permissions",
            ConnectPhase::Failed => "Connection unavailable",
        }
    }
}

#[derive(Clone, Debug)]
pub struct ConnectState {
    pub endpoint: Option<Endpoint>,
    pub phase: ConnectPhase,
    pub run_id: Option<String>,
    pub probe_run_id: Option<String>,
    pub host_key: Option<HostKey>,
    pub pinned_key: Option<HostKey>,
    pub trust_compared: bool,
    pub auth_choice: Option<AuthChoice>,
    pub auth_error: Option<WorkerError>,
    pub error: Option<WorkerError>,
    pub identity: Option<TargetIdentity>,
    pub user_reported_open_my_nac: bool,
    pub notice: Option<String>,
    pub agent_identities: Vec<AgentIdentity>,
    pub not_root_message: Option<String>,
}

impl Default for ConnectState {
    fn default() -> Self {
        Self {
            endpoint: None,
            phase: ConnectPhase::Idle,
            run_id: None,
            probe_run_id: None,
            host_key: None,
            pinned_key: None,
            trust_compared: false,
            auth_choice: None,
            auth_error: None,
            error: None,
            identity: None,
            user_reported_open_my_nac: false,
            notice: None,
            agent_identities: Vec::new(),
            not_root_message: None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ChecksStatus {
    Idle,
    Running,
    Ready,
}

#[derive(Clone, Debug)]
pub struct ChecksState {
    pub status: ChecksStatus,
    pub generation: u64,
    pub run_id: Option<String>,
    pub checks: Vec<CheckResult>,
    pub checked_at: Option<Instant>,
    pub expired: bool,
    pub error: Option<WorkerError>,
    pub existing_install: bool,
    pub stock_sha256: Option<String>,
    pub state_digest: Option<String>,
    pub notice: Option<String>,
}

impl Default for ChecksState {
    fn default() -> Self {
        Self {
            status: ChecksStatus::Idle,
            generation: 0,
            run_id: None,
            checks: Vec::new(),
            checked_at: None,
            expired: false,
            error: None,
            existing_install: false,
            stock_sha256: None,
            state_digest: None,
            notice: None,
        }
    }
}

#[derive(Clone, Debug)]
pub enum BackupStatus {
    NotRequired,
    Needed,
    Running,
    Verified(BackupInfo),
    Failed(WorkerError),
}

#[derive(Clone, Debug)]
pub struct ReviewState {
    pub mode: InstallMode,
    pub reinstall_confirmed: bool,
    pub tile: TilePlacement,
    pub backup_dest: String,
    pub backup_status: BackupStatus,
    pub backup_run_id: Option<String>,
    pub confirm_fresh: bool,
    pub notice: Option<String>,
    pub error: Option<String>,
}

impl Default for ReviewState {
    fn default() -> Self {
        Self {
            mode: InstallMode::Fresh,
            reinstall_confirmed: false,
            tile: TilePlacement::Tab,
            backup_dest: String::new(),
            backup_status: BackupStatus::NotRequired,
            backup_run_id: None,
            confirm_fresh: false,
            notice: None,
            error: None,
        }
    }
}

#[derive(Clone, Debug)]
pub struct InstallState {
    pub active: bool,
    pub run_id: Option<String>,
    pub phase: InstallPhase,
    pub phase_started: Instant,
    pub started_at: Instant,
    pub elapsed_ms: u64,
    pub bytes_done: Option<u64>,
    pub bytes_total: Option<u64>,
    pub cancel_requested: bool,
    pub lock_cancel: bool,
    pub error: Option<WorkerError>,
    pub outcome_unknown: bool,
    pub verification: Option<DeployVerification>,
    pub install_digest: Option<String>,
    pub stock_sha256: Option<String>,
    pub details: Vec<LogEntry>,
    pub notice: Option<String>,
}

impl Default for InstallState {
    fn default() -> Self {
        let now = Instant::now();
        Self {
            active: false,
            run_id: None,
            phase: InstallPhase::PreparePages,
            phase_started: now,
            started_at: now,
            elapsed_ms: 0,
            bytes_done: None,
            bytes_total: None,
            cancel_requested: false,
            lock_cancel: false,
            error: None,
            outcome_unknown: false,
            verification: None,
            install_digest: None,
            stock_sha256: None,
            details: Vec::new(),
            notice: None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RestartStatus {
    AwaitRestart,
    AwaitingReconnect,
    Reconnecting,
    AwaitingUserCheck,
    NeedsRecovery,
    OutcomeUnknown,
}

impl RestartStatus {
    pub fn label(self) -> &'static str {
        match self {
            RestartStatus::AwaitRestart => "Awaiting restart",
            RestartStatus::AwaitingReconnect => "Waiting to reconnect",
            RestartStatus::Reconnecting => "Reconnecting and checking services",
            RestartStatus::AwaitingUserCheck => "Confirm Nactopus opens on screen",
            RestartStatus::NeedsRecovery => "Needs recovery",
            RestartStatus::OutcomeUnknown => "Outcome unknown",
        }
    }
}

#[derive(Clone, Debug)]
pub struct RestartState {
    pub status: RestartStatus,
    pub run_id: Option<String>,
    pub post: Option<PostRestartVerification>,
    pub error: Option<WorkerError>,
    pub rescue: Option<DiagnosticsSummary>,
    pub notice: Option<String>,
    pub recredential_error: Option<String>,
}

impl RestartState {
    fn awaiting_restart() -> Self {
        Self {
            status: RestartStatus::AwaitRestart,
            run_id: None,
            post: None,
            error: None,
            rescue: None,
            notice: None,
            recredential_error: None,
        }
    }
}

impl Default for RestartState {
    fn default() -> Self {
        Self::awaiting_restart()
    }
}

#[derive(Clone, Debug)]
pub struct FinishState {
    pub outcome: Option<FinalOutcome>,
    pub user_confirmation: Option<String>,
    pub report_preview: Option<String>,
    pub report_text_preview: Option<String>,
    pub report_path: String,
    pub report_error: Option<String>,
    pub report_saved: bool,
    pub tour_step: usize,
    pub tour_seen: bool,
}

impl Default for FinishState {
    fn default() -> Self {
        Self {
            outcome: None,
            user_confirmation: None,
            report_preview: None,
            report_text_preview: None,
            report_path: String::new(),
            report_error: None,
            report_saved: false,
            tour_step: 0,
            tour_seen: false,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Dialog {
    About,
    Diagnostics,
    Tour,
    ConfirmInstall,
    ConfirmCancel,
    ReplaceHostKey { new_key: HostKey },
    FinishingSafeStep,
    RecoveryInstructions,
    PreviewReport,
    AuthHelp,
}

#[derive(Clone, Debug)]
pub struct TargetStrip {
    pub address: String,
    pub fingerprint: String,
    pub algorithm: String,
    pub firmware: String,
    pub version: String,
    pub mode: Option<InstallMode>,
}

#[derive(Clone, Debug)]
pub struct RecoveryInfo {
    pub title: String,
    pub summary: String,
    pub instructions: Vec<String>,
    pub rescue: Option<DiagnosticsSummary>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CloseDecision {
    Allow,
    Block,
}

/// Effects the UI layer must dispatch to the worker or local store.
pub enum Effect {
    VerifyRelease,
    RefreshInterfaces,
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
        endpoint: Endpoint,
        key: HostKey,
        replace: bool,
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
    },
    ListAgentIdentities {
        run_id: String,
    },
    SaveReceipt(Receipt),
    ClearReceipt,
    SaveReport {
        path: PathBuf,
        contents: String,
    },
}

/// Events delivered from the worker/helper. `run_id` identifies the operation;
/// events for stale or unknown runs are ignored by the controller.
#[derive(Clone, Debug)]
pub enum WorkerEventPayload {
    ReleaseVerified(Result<ReleaseInfo, WorkerError>),
    Interfaces(Vec<InterfaceInfo>),
    BrowseFinished {
        candidates: Vec<Candidate>,
        error: Option<WorkerError>,
    },
    HostKeyProbed {
        key: HostKey,
        pinned: Option<HostKey>,
    },
    HostKeyError(WorkerError),
    PinStored {
        endpoint: Endpoint,
        key: HostKey,
    },
    PinFailed(WorkerError),
    AgentIdentities(Vec<AgentIdentity>),
    AgentIdentitiesFailed(WorkerError),
    Connected {
        identity: TargetIdentity,
    },
    ConnectFailed(WorkerError),
    ChecksReady {
        checks: Vec<CheckResult>,
        existing_install: bool,
        stock_sha256: Option<String>,
        state_digest: Option<String>,
    },
    ChecksFailed(WorkerError),
    BackupFinished {
        info: BackupInfo,
        state_digest: String,
    },
    BackupFailed(WorkerError),
    InstallEvent(SafeEvent),
    InstallPhase(InstallPhase),
    InstallProgress {
        phase: InstallPhase,
        done: Option<u64>,
        total: Option<u64>,
    },
    InstallFinished {
        verification: DeployVerification,
        install_digest: String,
        stock_sha256: String,
    },
    InstallFailed(WorkerError),
    InstallCancelled,
    ReconnectFinished(PostRestartVerification),
    ReconnectFailed(WorkerError),
    OutcomeInspected {
        state: OutcomeState,
        verification: Option<DeployVerification>,
        rescue: DiagnosticsSummary,
    },
    OutcomeInspectFailed(WorkerError),
    DiagnosticsReady(DiagnosticsSummary),
    DiagnosticsFailed(WorkerError),
    ReportSaved {
        path: PathBuf,
    },
    ReportSaveFailed(String),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OutcomeState {
    Committed,
    RolledBack,
    Partial,
    MarkerPresent,
    Unknown,
}

#[derive(Clone, Debug)]
pub struct WorkerEvent {
    pub run_id: String,
    pub seq: u64,
    pub payload: WorkerEventPayload,
}

pub struct Controller {
    pub step: Step,
    pub max_step: Step,
    pub release: ReleaseState,
    pub prepare: PrepareState,
    pub find: FindState,
    pub connect: ConnectState,
    pub checks: ChecksState,
    pub review: ReviewState,
    pub install: InstallState,
    pub restart: RestartState,
    pub finish: FinishState,
    pub dialog: Option<Dialog>,
    pub target: Option<TargetStrip>,
    pub log: VecDeque<LogEntry>,
    pub log_seq: u64,
    pub generation: u64,
    next_run: u64,
    receipt: Option<Receipt>,
    pub pending_resume: Option<Receipt>,
    pub diagnostics: Option<DiagnosticsSummary>,
    pub diagnostics_error: Option<WorkerError>,
    pub recovery: Option<RecoveryInfo>,
    pub status_message: Option<String>,
    pub release_check_run: Option<String>,
    pub restore_hint: Option<String>,
    last_tick: Instant,
}

impl Default for Controller {
    fn default() -> Self {
        Self::new()
    }
}

impl Controller {
    pub fn new() -> Self {
        Self {
            step: Step::Prepare,
            max_step: Step::Prepare,
            release: ReleaseState {
                status: ReleaseStatus::Pending,
                info: None,
                error: None,
            },
            prepare: PrepareState::default(),
            find: FindState::default(),
            connect: ConnectState::default(),
            checks: ChecksState::default(),
            review: ReviewState::default(),
            install: InstallState::default(),
            restart: RestartState::default(),
            finish: FinishState {
                report_path: default_report_path(),
                ..Default::default()
            },
            dialog: None,
            target: None,
            log: VecDeque::new(),
            log_seq: 0,
            generation: 1,
            next_run: 1,
            receipt: None,
            pending_resume: None,
            diagnostics: None,
            diagnostics_error: None,
            recovery: None,
            status_message: None,
            release_check_run: None,
            restore_hint: None,
            last_tick: Instant::now(),
        }
    }

    /// Load a resumable receipt from the private desktop store. It does not
    /// contain credentials, addresses or paths; resumption requires selecting
    /// an endpoint whose pinned host key matches `target_pin`.
    pub fn load_receipt(&mut self, receipt: Option<Receipt>) {
        self.receipt = receipt.clone();
        self.pending_resume = receipt;
    }

    pub fn receipt(&self) -> Option<&Receipt> {
        self.receipt.as_ref()
    }

    fn run_id(&mut self, tag: &str) -> String {
        let id = format!("{tag}-{}-{}", self.generation, self.next_run);
        self.next_run += 1;
        id
    }

    fn log(&mut self, entry: LogEntry) {
        self.log_seq += 1;
        let mut entry = entry;
        entry.seq = self.log_seq;
        if self.log.len() >= MAX_LOG_ENTRIES {
            self.log.pop_front();
        }
        self.log.push_back(entry);
    }

    fn log_info(&mut self, phase: &str, detail: &str) {
        let seq = self.log_seq + 1;
        self.log(LogEntry::info(seq, 0, phase, detail));
    }

    fn log_error(&mut self, phase: &str, code: &str) {
        let seq = self.log_seq + 1;
        self.log(LogEntry::error(seq, 0, phase, code));
    }

    fn log_phase(&mut self, phase: &str) {
        let seq = self.log_seq + 1;
        self.log(LogEntry::phase(seq, 0, phase));
    }

    pub fn dismiss_dialog(&mut self) {
        match self.dialog {
            Some(Dialog::FinishingSafeStep) => {}
            _ => self.dialog = None,
        }
    }

    pub fn open_about(&mut self) {
        self.dialog = Some(Dialog::About);
    }

    pub fn open_recovery(&mut self) {
        if self.recovery.is_none() {
            self.recovery = Some(default_recovery_info());
        }
        self.dialog = Some(Dialog::RecoveryInstructions);
    }

    // ------------------------------------------------------------------
    // Step 1: Prepare
    // ------------------------------------------------------------------

    pub fn begin(&mut self) -> Vec<Effect> {
        if self.release.status == ReleaseStatus::Pending {
            self.release.status = ReleaseStatus::Verifying;
            self.log_phase("release");
            let run_id = self.run_id("release");
            self.release_check_run = Some(run_id);
            return vec![Effect::VerifyRelease, Effect::RefreshInterfaces];
        }
        vec![Effect::RefreshInterfaces]
    }

    pub fn set_ack_parked(&mut self, value: bool) {
        self.prepare.ack_parked = value;
    }

    pub fn set_ack_power(&mut self, value: bool) {
        self.prepare.ack_power = value;
    }

    pub fn set_ack_permission(&mut self, value: bool) {
        self.prepare.ack_permission = value;
    }

    pub fn retry_release_verification(&mut self) -> Vec<Effect> {
        self.release.status = ReleaseStatus::Verifying;
        self.release.error = None;
        self.log_phase("release");
        let run_id = self.run_id("release");
        self.release_check_run = Some(run_id);
        vec![Effect::VerifyRelease]
    }

    pub fn discovery_only(&self) -> bool {
        self.release.status == ReleaseStatus::Failed && self.release.error.as_ref().is_some_and(|e|
            matches!(e.code.as_str(), "release_signing_unconfigured" | "release_stock_digest_unconfigured"))
    }

    pub fn prepare_can_continue(&self) -> bool {
        self.prepare.all_acked() && (self.discovery_only()
            || (self.release.status == ReleaseStatus::Verified && self.release.info.is_some()))
    }

    pub fn prepare_continue(&mut self) -> Vec<Effect> {
        if self.step != Step::Prepare || !self.prepare_can_continue() {
            return vec![];
        }
        self.step = Step::Find;
        self.max_step = self.max_step.max(Step::Find);
        self.log_phase("find");
        vec![Effect::RefreshInterfaces]
    }

    // ------------------------------------------------------------------
    // Step 2: Find
    // ------------------------------------------------------------------

    pub fn set_network_interface(&mut self, iface: Option<String>) -> Vec<Effect> {
        if self.find.selected_interface == iface {
            return vec![];
        }
        self.find.selected_interface = iface;
        self.find.candidates.clear();
        self.find.browse = BrowseStatus::Idle;
        self.find.selected = None;
        self.find.notice = Some("Interface changed. Choose the NAC address again.".into());
        self.invalidate_from_connect()
    }

    pub fn manual_set_host(&mut self, host: &str) -> Vec<Effect> {
        self.find.manual_host = host.to_string();
        self.find.manual_error = None;
        self.refresh_manual_selection()
    }

    pub fn manual_set_port(&mut self, port: &str) -> Vec<Effect> {
        self.find.manual_port = port.to_string();
        self.find.manual_error = None;
        self.refresh_manual_selection()
    }

    fn refresh_manual_selection(&mut self) -> Vec<Effect> {
        match parse_endpoint(&self.find.manual_host, &self.find.manual_port) {
            Ok(endpoint) => {
                let mut effects = vec![];
                if self.find.selected.as_ref() != Some(&endpoint) {
                    effects.extend(self.invalidate_from_connect());
                    self.find.selected = Some(endpoint);
                    self.find.selected_from_manual = true;
                    self.find.notice = None;
                }
                effects
            }
            Err(_err) if self.find.manual_host.trim().is_empty() => {
                self.find.manual_error = None;
                if self.find.selected_from_manual {
                    let effects = self.invalidate_from_connect();
                    self.find.selected = None;
                    self.find.selected_from_manual = false;
                    return effects;
                }
                vec![]
            }
            Err(err) => {
                self.find.manual_error = Some(err);
                if self.find.selected_from_manual {
                    let effects = self.invalidate_from_connect();
                    self.find.selected = None;
                    self.find.selected_from_manual = false;
                    return effects;
                }
                vec![]
            }
        }
    }

    pub fn browse_services(&mut self) -> Vec<Effect> {
        if !self.prepare_can_continue() || self.step != Step::Find {
            return vec![];
        }
        if self.find.browse == BrowseStatus::Listening {
            return vec![];
        }
        let run_id = self.run_id("browse");
        self.find.browse = BrowseStatus::Listening;
        self.find.browse_run_id = Some(run_id.clone());
        self.find.browse_error = None;
        self.find.notice = None;
        self.find.candidates.clear();
        self.log_phase("browse");
        vec![Effect::BrowseServices {
            run_id,
            interface: self.find.selected_interface.clone(),
        }]
    }

    pub fn expire_stale_candidates(&mut self, now_ms: u64) {
        let before = self.find.candidates.len();
        self.find
            .candidates
            .retain(|c| now_ms.saturating_sub(c.last_seen_ms) <= CANDIDATE_TTL_MS);
        if before != self.find.candidates.len() {
            if self.find.candidates.is_empty() && self.find.browse == BrowseStatus::Candidates {
                self.find.browse = BrowseStatus::Empty;
            }
            let selected = self.find.selected.clone();
            if let Some(sel) = selected {
                if self.find.selected_from_manual == false
                    && !self.find.candidates.iter().any(|c| c.endpoint == sel)
                {
                    self.find.selected = None;
                    let _ = self.invalidate_from_connect();
                }
            }
        }
    }

    pub fn select_candidate(&mut self, endpoint: &Endpoint) -> Vec<Effect> {
        let normalized = match validate_endpoint(endpoint) {
            Ok(e) => e,
            Err(_) => return vec![],
        };
        if !self.find.candidates.iter().any(|c| c.endpoint == normalized) {
            return vec![];
        }
        let mut effects = vec![];
        if self.find.selected.as_ref() != Some(&normalized) {
            effects.extend(self.invalidate_from_connect());
            self.find.selected = Some(normalized);
            self.find.selected_from_manual = false;
            self.find.notice = None;
        }
        effects
    }

    pub fn find_confirm_connect(&mut self) -> Vec<Effect> {
        if self.step != Step::Find {
            return vec![];
        }
        let endpoint = match self.find.selected.clone() {
            Some(e) if validate_endpoint(&e).is_ok() => e,
            _ => return vec![],
        };
        let run_id = self.run_id("probe");
        self.connect = ConnectState {
            endpoint: Some(endpoint.clone()),
            phase: ConnectPhase::ProbingIdentity,
            probe_run_id: Some(run_id.clone()),
            notice: Some("Reading the host key before any credentials are sent.".into()),
            ..Default::default()
        };
        self.checks = ChecksState::default();
        self.review = ReviewState::default();
        self.install = InstallState::default();
        self.restart = RestartState::default();
        self.finish = FinishState::default();
        self.target = Some(TargetStrip {
            address: endpoint.display(),
            fingerprint: "Not read yet".into(),
            algorithm: "—".into(),
            firmware: TARGET_FIRMWARE.into(),
            version: APP_VERSION.into(),
            mode: None,
        });
        self.step = Step::Connect;
        self.max_step = self.max_step.max(Step::Connect);
        self.log_phase("connect");
        vec![Effect::ProbeHostKey {
            run_id,
            endpoint,
            interface: self.find.selected_interface.clone(),
        }]
    }

    // ------------------------------------------------------------------
    // Step 3: Connect
    // ------------------------------------------------------------------

    pub fn set_connect_trust_checkbox(&mut self, value: bool) {
        self.connect.trust_compared = value;
    }

    pub fn confirm_first_use_trust(&mut self) -> Vec<Effect> {
        if self.connect.phase != ConnectPhase::FirstUseTrust || !self.connect.trust_compared {
            return vec![];
        }
        let (endpoint, key) = match (&self.connect.endpoint, &self.connect.host_key) {
            (Some(e), Some(k)) if validate_host_key(k).is_ok() && self.connect.pinned_key.is_none() => {
                (e.clone(), k.clone())
            }
            _ => return vec![],
        };
        self.connect.pinned_key = Some(key.clone());
        self.connect.phase = ConnectPhase::AwaitingCredentials;
        self.connect.trust_compared = false;
        self.connect.notice = Some("Host key pinned for this address.".into());
        self.update_target_strip_key(&key);
        self.log_info("connect", "host key pinned");
        vec![Effect::PinHostKey {
            endpoint,
            key,
            replace: false,
        }]
    }

    pub fn request_replace_host_key(&mut self) -> Vec<Effect> {
        if self.connect.phase != ConnectPhase::HostKeyChanged {
            return vec![];
        }
        if let Some(key) = self.connect.host_key.clone() {
            self.dialog = Some(Dialog::ReplaceHostKey { new_key: key });
        }
        vec![]
    }

    pub fn confirm_replace_host_key(&mut self) -> Vec<Effect> {
        let new_key = match &self.dialog {
            Some(Dialog::ReplaceHostKey { new_key }) => new_key.clone(),
            _ => return vec![],
        };
        if self.connect.phase != ConnectPhase::HostKeyChanged {
            return vec![];
        }
        let endpoint = match &self.connect.endpoint {
            Some(e) => e.clone(),
            None => return vec![],
        };
        if validate_host_key(&new_key).is_err() {
            return vec![];
        }
        self.dialog = None;
        self.connect.pinned_key = Some(new_key.clone());
        self.connect.host_key = Some(new_key.clone());
        self.connect.phase = ConnectPhase::AwaitingCredentials;
        self.connect.auth_error = None;
        self.connect.trust_compared = false;
        self.connect.notice = Some(
            "Pinned host key deliberately replaced after separate re-verification.".into(),
        );
        self.update_target_strip_key(&new_key);
        self.log_info("connect", "host key replaced with explicit consent");
        vec![Effect::PinHostKey {
            endpoint,
            key: new_key,
            replace: true,
        }]
    }

    pub fn set_connect_auth_choice(&mut self, auth: AuthChoice) {
        if self.connect.phase == ConnectPhase::AwaitingCredentials {
            self.connect.auth_choice = Some(auth);
            self.connect.auth_error = None;
        }
    }

    pub fn set_connect_agent_identities(&mut self, identities: Vec<AgentIdentity>) {
        self.connect.agent_identities = identities;
        let needs_default = match &self.connect.auth_choice {
            None => true,
            Some(AuthChoice::Agent { identity }) => identity.is_empty(),
            _ => false,
        };
        if needs_default {
            if let Some(first) = self.connect.agent_identities.first() {
                self.connect.auth_choice = Some(AuthChoice::Agent {
                    identity: first.fingerprint.clone(),
                });
            }
        }
    }

    pub fn set_user_reported_open_my_nac(&mut self, value: bool) {
        self.connect.user_reported_open_my_nac = value;
        if let Some(identity) = &mut self.connect.identity {
            identity.user_reported_open_my_nac = value;
        }
    }

    pub fn connect_authenticate(&mut self, password: Option<Zeroizing<String>>) -> Vec<Effect> {
        if self.connect.phase != ConnectPhase::AwaitingCredentials {
            return vec![];
        }
        let auth = match &self.connect.auth_choice {
            Some(a) => a.clone(),
            None => {
                self.connect.auth_error = Some(WorkerError::new(
                    "auth_choice_required",
                    "Choose an SSH agent identity, a key file, or a session password.",
                    RetryClass::UserAction,
                ));
                return vec![];
            }
        };
        if matches!(auth, AuthChoice::Password)
            && password.as_ref().map(|p| p.is_empty()).unwrap_or(true)
        {
            self.connect.auth_error = Some(WorkerError::new(
                "password_required",
                "Enter the SSH password for this session only.",
                RetryClass::UserAction,
            ));
            return vec![];
        }
        if matches!(auth, AuthChoice::KeyFile { ref path } if path.trim().is_empty()) {
            self.connect.auth_error = Some(WorkerError::new(
                "key_path_required",
                "Choose a private key file, or use the SSH agent instead.",
                RetryClass::UserAction,
            ));
            return vec![];
        }
        let endpoint = match &self.connect.endpoint {
            Some(e) => e.clone(),
            None => return vec![],
        };
        let pin = match &self.connect.pinned_key {
            Some(k) if validate_host_key(k).is_ok() => k.clone(),
            _ => {
                self.connect.error = Some(WorkerError::new(
                    "host_key_not_trusted",
                    "The host key must be verified and pinned before credentials are sent.",
                    RetryClass::UserAction,
                ));
                return vec![];
            }
        };
        let run_id = self.run_id("connect");
        self.connect.run_id = Some(run_id.clone());
        self.connect.phase = ConnectPhase::Authenticating;
        self.connect.auth_error = None;
        self.connect.error = None;
        self.connect.notice = Some("Authenticating; no writes are performed.".into());
        self.log_phase("auth");
        vec![Effect::Connect {
            run_id,
            endpoint,
            pin,
            auth,
            password,
        }]
    }

    pub fn connect_retry_probe(&mut self) -> Vec<Effect> {
        let endpoint = match &self.find.selected {
            Some(e) => e.clone(),
            None => return vec![],
        };
        let run_id = self.run_id("probe");
        self.connect = ConnectState {
            endpoint: Some(endpoint.clone()),
            phase: ConnectPhase::ProbingIdentity,
            probe_run_id: Some(run_id.clone()),
            notice: Some("Reading the host key again before any credentials are sent.".into()),
            ..Default::default()
        };
        self.log_phase("connect");
        vec![Effect::ProbeHostKey {
            run_id,
            endpoint,
            interface: self.find.selected_interface.clone(),
        }]
    }

    pub fn connect_change_address(&mut self) -> Vec<Effect> {
        let effects = self.cancel_active_jobs();
        self.step = Step::Find;
        self.max_step = Step::Find;
        self.invalidate_from_connect_no_cancel();
        self.find.notice = Some("Choose or enter the NAC address again.".into());
        effects
    }

    pub fn list_agent_identities(&mut self) -> Vec<Effect> {
        if self.connect.phase != ConnectPhase::AwaitingCredentials {
            return vec![];
        }
        let run_id = self.run_id("agent");
        vec![Effect::ListAgentIdentities { run_id }]
    }

    // ------------------------------------------------------------------
    // Step 4: Check
    // ------------------------------------------------------------------

    fn issue_checks(&mut self) -> Vec<Effect> {
        let endpoint = match &self.connect.endpoint {
            Some(e) => e.clone(),
            None => return vec![],
        };
        let pin = match &self.connect.pinned_key {
            Some(k) => k.clone(),
            None => return vec![],
        };
        let run_id = self.run_id("checks");
        self.checks = ChecksState {
            status: ChecksStatus::Running,
            generation: self.generation,
            run_id: Some(run_id.clone()),
            notice: None,
            ..Default::default()
        };
        self.review = ReviewState::default();
        self.log_phase("check");
        vec![Effect::RunChecks {
            run_id,
            endpoint,
            pin,
        }]
    }

    pub fn recheck(&mut self) -> Vec<Effect> {
        self.checks = ChecksState::default();
        self.review = ReviewState::default();
        self.step = Step::Check;
        let effects = self.issue_checks();
        if effects.is_empty() {
            self.checks.notice = Some("Connection is not established. Return to Connect.".into());
        }
        effects
    }

    pub fn checks_passed(&self) -> bool {
        self.checks.status == ChecksStatus::Ready
            && !self.checks.expired
            && self.checks.generation == self.generation
            && !self.checks.checks.is_empty()
            && self
                .checks
                .checks
                .iter()
                .filter(|c| c.mandatory)
                .all(|c| c.status == CheckStatus::Pass)
    }

    pub fn blocking_checks(&self) -> Vec<&CheckResult> {
        self.checks
            .checks
            .iter()
            .filter(|c| c.mandatory && c.status != CheckStatus::Pass)
            .collect()
    }

    pub fn checks_continue(&mut self) -> Vec<Effect> {
        if self.step != Step::Check || !self.checks_passed() {
            return vec![];
        }
        let existing = self.checks.existing_install;
        let backup_dest = self.default_backup_dest();
        self.review = ReviewState {
            mode: if existing {
                InstallMode::Reinstall
            } else {
                InstallMode::Fresh
            },
            backup_status: if existing {
                BackupStatus::Needed
            } else {
                BackupStatus::NotRequired
            },
            backup_dest,
            ..Default::default()
        };
        self.step = Step::Review;
        self.max_step = self.max_step.max(Step::Review);
        self.update_target_strip_mode(Some(self.review.mode));
        self.log_phase("review");
        vec![]
    }

    // ------------------------------------------------------------------
    // Step 5: Review and protect
    // ------------------------------------------------------------------

    /// Derive a filesystem-safe target tag from the connected identity.
    /// Uses the target wave (e.g. "Wave 4" -> "wave-4"); falls back to
    /// the compiled-in target wave, then to "nac".
    fn backup_target_tag(&self) -> String {
        let raw = self
            .connect
            .identity
            .as_ref()
            .and_then(|i| i.wave.clone())
            .filter(|w| !w.trim().is_empty())
            .unwrap_or_else(|| TARGET_WAVE.to_string());
        let mut tag = String::new();
        let mut last_dash = false;
        for ch in raw.to_lowercase().chars() {
            if ch.is_alphanumeric() {
                tag.push(ch);
                last_dash = false;
            } else if !last_dash && !tag.is_empty() {
                tag.push('-');
                last_dash = true;
            }
        }
        let tag = tag.trim_end_matches('-').to_string();
        if tag.is_empty() { "nac".into() } else { tag }
    }

    /// Compute the default backup destination for the current target:
    /// `<default_backup_dir()>/<target_tag>-<YYYY-MM-DD>.nacback`.
    ///
    /// The date-stamped, target-tagged filename prevents accidental
    /// collisions between backups of different targets or on different
    /// days. The user can still override this via `review_set_backup_dest`;
    /// all validation in `review_start_backup` applies unchanged.
    fn default_backup_dest(&self) -> String {
        let dir = default_backup_dir();
        let tag = self.backup_target_tag();
        let date = iso_date_from_unix(now_unix());
        dir.join(format!("{tag}-{date}.nacback"))
            .to_string_lossy()
            .to_string()
    }

    pub fn review_confirm_reinstall(&mut self, value: bool) {
        if self.review.mode == InstallMode::Reinstall {
            self.review.reinstall_confirmed = value;
            self.review.confirm_fresh = false;
            if !value {
                self.review.backup_status = BackupStatus::Needed;
                self.review.backup_run_id = None;
            } else if matches!(self.review.backup_status, BackupStatus::NotRequired) {
                self.review.backup_status = BackupStatus::Needed;
            }
            self.review.notice = None;
        }
    }

    pub fn review_set_tile(&mut self, tile: TilePlacement) {
        if self.review.tile != tile {
            self.review.tile = tile;
            self.review.confirm_fresh = false;
            self.dialog = None;
            self.review.notice =
                Some("Installation placement changed. Confirm again before writing.".into());
        }
    }

    pub fn review_set_backup_dest(&mut self, dest: &str) {
        if self.review.backup_dest != dest {
            self.review.backup_dest = dest.to_string();
            self.review.confirm_fresh = false;
            if self.review.mode == InstallMode::Reinstall {
                self.review.backup_status = BackupStatus::Needed;
                self.review.backup_run_id = None;
            }
            self.review.error = None;
        }
    }

    pub fn review_start_backup(&mut self, passphrase: Zeroizing<String>) -> Vec<Effect> {
        if self.step != Step::Review
            || self.review.mode != InstallMode::Reinstall
            || matches!(self.review.backup_status, BackupStatus::Running)
        {
            return vec![];
        }
        if !self.review.reinstall_confirmed {
            self.review.error =
                Some("Confirm that you want to reinstall and keep existing data first.".into());
            return vec![];
        }
        let dest = self.review.backup_dest.trim().to_string();
        if dest.is_empty() {
            self.review.error = Some("Choose where to save the encrypted backup.".into());
            return vec![];
        }
        if passphrase.chars().count() < 8 {
            self.review.error =
                Some("Use a backup passphrase of at least 8 characters. It is never stored.".into());
            return vec![];
        }
        let run_id = self.run_id("backup");
        self.review.backup_run_id = Some(run_id.clone());
        self.review.backup_status = BackupStatus::Running;
        self.review.confirm_fresh = false;
        self.review.error = None;
        self.review.notice = Some("Backing up and verifying every data entry off-device.".into());
        self.log_phase("backup");
        vec![Effect::RunBackup {
            run_id,
            destination: PathBuf::from(dest),
            passphrase,
        }]
    }

    pub fn review_set_confirm(&mut self, value: bool) {
        self.review.confirm_fresh = value;
        self.review.notice = None;
        if !value {
            self.dialog = None;
        }
    }

    pub fn backup_verified(&self) -> Option<&BackupInfo> {
        match &self.review.backup_status {
            BackupStatus::Verified(info) => Some(info),
            _ => None,
        }
    }

    pub fn review_can_install(&self) -> bool {
        if self.step != Step::Review || !self.checks_passed() || !self.review.confirm_fresh {
            return false;
        }
        if self.connect.identity.as_ref().map(|i| !i.root).unwrap_or(true) {
            return false;
        }
        if self.target.is_none() {
            return false;
        }
        if self.release.status != ReleaseStatus::Verified {
            return false;
        }
        match self.review.mode {
            InstallMode::Fresh => !self.checks.existing_install && self.backup_status_is_not_required(),
            InstallMode::Reinstall => {
                if !self.checks.existing_install || !self.review.reinstall_confirmed {
                    return false;
                }
                let backup = match self.backup_verified() {
                    Some(b) => b,
                    None => return false,
                };
                // Reinstall requires a consistent backup of the exact state
                // observed by the checks.
                if let Some(state_digest) = &self.checks.state_digest {
                    if backup.source_digest != *state_digest {
                        return false;
                    }
                }
                self.checks.stock_sha256.is_some()
            }
        }
    }

    fn backup_status_is_not_required(&self) -> bool {
        matches!(self.review.backup_status, BackupStatus::NotRequired)
    }

    pub fn review_request_install(&mut self) -> Vec<Effect> {
        if !self.review_can_install() {
            return vec![];
        }
        self.dialog = Some(Dialog::ConfirmInstall);
        vec![]
    }

    pub fn confirm_install_dialog(&mut self) -> Vec<Effect> {
        if !matches!(self.dialog, Some(Dialog::ConfirmInstall)) {
            return vec![];
        }
        self.tick();
        if !self.review_can_install() {
            self.dialog = None;
            self.review.error = Some(
                "The checks are stale or no longer valid. Recheck before installing.".into(),
            );
            self.review.confirm_fresh = false;
            return vec![];
        }
        let (release_digest, stock_sha256) = match (
            &self.release.info,
            &self.checks.stock_sha256,
        ) {
            (Some(r), Some(s)) => (r.digest.clone(), s.clone()),
            _ => return vec![],
        };
        let run_id = self.run_id("install");
        let mode = self.review.mode;
        self.dialog = None;
        self.step = Step::Install;
        self.max_step = self.max_step.max(Step::Install);
        let now = Instant::now();
        self.install = InstallState {
            active: true,
            run_id: Some(run_id.clone()),
            phase: InstallPhase::PreparePages,
            phase_started: now,
            started_at: now,
            ..Default::default()
        };
        self.log_phase("install");
        vec![Effect::RunInstall {
            run_id,
            mode,
            tile: self.review.tile,
            release_digest,
            stock_sha256: stock_sha256.clone(),
            state_digest: if mode == InstallMode::Reinstall {
                self.checks.state_digest.clone()
            } else {
                None
            },
            expected_version: APP_VERSION.into(),
        }]
    }

    // ------------------------------------------------------------------
    // Step 6: Install
    // ------------------------------------------------------------------

    pub fn install_cancel_requested(&mut self) -> Vec<Effect> {
        if self.step != Step::Install {
            return vec![];
        }
        if self.install.lock_cancel || self.install.phase.is_commit_or_later() {
            self.install.lock_cancel = true;
            self.dialog = Some(Dialog::FinishingSafeStep);
            self.install.notice = Some("Finishing a safe step. Do not close or power off the NAC.".into());
            return vec![];
        }
        if !self.install.active {
            return vec![];
        }
        if self.install.cancel_requested {
            return vec![];
        }
        self.install.cancel_requested = true;
        self.install.notice = Some("Cancelling safely before any change is written…".into());
        self.log_info("install", "cancellation requested before mutation");
        match &self.install.run_id {
            Some(run) => vec![Effect::CancelJob {
                run_id: run.clone(),
            }],
            None => vec![],
        }
    }

    fn lock_for_commit(&mut self) {
        self.install.lock_cancel = true;
        if self.install.cancel_requested {
            self.install.phase = InstallPhase::Commit;
            self.install.notice = Some(
                "Finishing a safe step. The target is completing or unwinding its current change; Cancel and close stay disabled."
                    .into(),
            );
            self.dialog = Some(Dialog::FinishingSafeStep);
        }
    }

    pub fn install_retry_pre_mutation(&mut self) -> Vec<Effect> {
        if self.step != Step::Install || self.install.outcome_unknown || self.install.active {
            return vec![];
        }
        let can_retry = self
            .install
            .error
            .as_ref()
            .map(|e| !e.mutation_started && e.retry == RetryClass::FreshCheckRequired)
            .unwrap_or(false);
        if !can_retry {
            return vec![];
        }
        self.install = InstallState::default();
        self.review.confirm_fresh = false;
        self.checks = ChecksState::default();
        self.step = Step::Check;
        self.log_info("install", "fresh check requested after safe cancellation");
        let effects = self.issue_checks();
        if effects.is_empty() {
            self.step = Step::Connect;
        }
        effects
    }

    pub fn install_acknowledge_recovery(&mut self) -> Vec<Effect> {
        self.enter_recovery("outcome_unknown");
        vec![]
    }

    // ------------------------------------------------------------------
    // Step 7: Restart and verify
    // ------------------------------------------------------------------

    pub fn restart_later(&mut self) -> Vec<Effect> {
        if self.step != Step::Restart || self.restart.status != RestartStatus::AwaitRestart {
            return vec![];
        }
        self.finish.outcome = Some(FinalOutcome::PendingUserCheck);
        self.finish.user_confirmation = None;
        self.step = Step::Finish;
        self.max_step = self.max_step.max(Step::Finish);
        self.log_info("restart", "restart deferred; receipt retained");
        let mut effects = vec![];
        if let Some(receipt) = self.receipt.clone() {
            effects.push(Effect::SaveReceipt(receipt));
        }
        effects
    }

    pub fn manual_restart_done(&mut self) {
        if self.step == Step::Restart && self.restart.status == RestartStatus::AwaitRestart {
            self.restart.status = RestartStatus::AwaitingReconnect;
            self.restart.notice = None;
        }
    }

    pub fn restart_reconnect(&mut self, password: Option<Zeroizing<String>>) -> Vec<Effect> {
        if self.step != Step::Restart {
            return vec![];
        }
        if self.restart.status != RestartStatus::AwaitingReconnect
            && self.restart.status != RestartStatus::OutcomeUnknown
        {
            return vec![];
        }
        // Reconnecting from "Outcome unknown" inspects the target before any
        // retry; it never resends install or reboot.
        if self.restart.status == RestartStatus::OutcomeUnknown {
            return self.inspect_outcome();
        }
        let endpoint = match &self.connect.endpoint {
            Some(e) => e.clone(),
            None => {
                self.restart.error = Some(WorkerError::new(
                    "endpoint_missing",
                    "Re-enter the NAC address to reconnect.",
                    RetryClass::UserAction,
                ));
                return vec![];
            }
        };
        let pin = match &self.connect.pinned_key {
            Some(k) => k.clone(),
            None => return vec![],
        };
        let auth = match &self.connect.auth_choice {
            Some(a) => a.clone(),
            None => {
                self.restart.error = Some(WorkerError::new(
                    "auth_choice_required",
                    "Choose an authentication method again.",
                    RetryClass::UserAction,
                ));
                return vec![];
            }
        };
        if matches!(auth, AuthChoice::Password)
            && password.as_ref().map(|p| p.is_empty()).unwrap_or(true)
        {
            self.restart.recredential_error =
                Some("Enter the SSH password again to reconnect after restart.".into());
            return vec![];
        }
        // A resumed SSH session may already be on the new boot.
        let boot_before = self.receipt.as_ref()
            .map(|r| r.boot_id_before.clone())
            .filter(|id| !id.is_empty())
            .or_else(|| self.connect.identity.as_ref().map(|i| i.boot_id.clone()))
            .unwrap_or_default();
        let run_id = self.run_id("reconnect");
        self.restart.run_id = Some(run_id.clone());
        self.restart.status = RestartStatus::Reconnecting;
        self.restart.recredential_error = None;
        self.restart.error = None;
        self.restart.notice = Some("Reconnecting to the same host key pin and checking services.".into());
        self.log_phase("reconnect");
        let expected_version = self
            .receipt
            .as_ref()
            .map(|r| r.expected_version.clone())
            .unwrap_or_else(|| APP_VERSION.into());
        vec![Effect::Reconnect {
            run_id,
            endpoint,
            pin,
            auth,
            password,
            boot_before,
            expected_version,
        }]
    }

    pub fn restart_confirm_user_check(&mut self) -> Vec<Effect> {
        if self.step != Step::Restart || self.restart.status != RestartStatus::AwaitingUserCheck {
            return vec![];
        }
        self.finish.user_confirmation =
            Some("User confirmed Nactopus opened from Applications on the NAC".into());
        self.finish.outcome = Some(FinalOutcome::Verified);
        self.step = Step::Finish;
        self.max_step = Step::Finish;
        self.log_info("verify", "user confirmed Nactopus opens on screen");
        self.receipt = None;
        self.pending_resume = None;
        vec![Effect::ClearReceipt]
    }

    pub fn restart_finish_pending(&mut self) -> Vec<Effect> {
        if self.step != Step::Restart || self.restart.status != RestartStatus::AwaitingUserCheck {
            return vec![];
        }
        self.finish.outcome = Some(FinalOutcome::PendingUserCheck);
        self.finish.user_confirmation = None;
        self.step = Step::Finish;
        self.max_step = Step::Finish;
        self.log_info("verify", "finished pending user screen check");
        let mut effects = vec![];
        if let Some(receipt) = &mut self.receipt {
            receipt.phase = ReceiptPhase::AwaitingUserCheck;
            receipt.updated_unix = now_unix();
        }
        if let Some(receipt) = self.receipt.clone() {
            effects.push(Effect::SaveReceipt(receipt));
        }
        effects
    }

    pub fn restart_continue_recovery(&mut self) -> Vec<Effect> {
        if self.step != Step::Restart {
            return vec![];
        }
        if !matches!(
            self.restart.status,
            RestartStatus::NeedsRecovery | RestartStatus::OutcomeUnknown
        ) {
            return vec![];
        }
        self.finish.outcome = Some(FinalOutcome::NeedsRecovery);
        self.step = Step::Finish;
        self.max_step = Step::Finish;
        if let Some(receipt) = &mut self.receipt {
            receipt.phase = ReceiptPhase::NeedsRecovery;
            receipt.updated_unix = now_unix();
        }
        let mut effects = vec![];
        if let Some(receipt) = self.receipt.clone() {
            effects.push(Effect::SaveReceipt(receipt));
        }
        effects
    }

    pub fn inspect_outcome(&mut self) -> Vec<Effect> {
        if self.step != Step::Restart
            || !matches!(
                self.restart.status,
                RestartStatus::OutcomeUnknown | RestartStatus::NeedsRecovery
            )
        {
            return vec![];
        }
        let run_id = self.run_id("inspect");
        self.restart.run_id = Some(run_id.clone());
        self.restart.notice = Some("Reconnecting read-only to inspect the target marker and rescue status.".into());
        vec![Effect::InspectOutcome { run_id }]
    }

    // ------------------------------------------------------------------
    // Step 8: Finish, report, tour
    // ------------------------------------------------------------------

    pub fn open_tour(&mut self) {
        self.finish.tour_step = 0;
        self.finish.tour_seen = true;
        self.dialog = Some(Dialog::Tour);
    }

    pub fn tour_next(&mut self) {
        if self.finish.tour_step + 1 < crate::tour::TOUR_STEPS.len() {
            self.finish.tour_step += 1;
        }
    }

    pub fn tour_prev(&mut self) {
        self.finish.tour_step = self.finish.tour_step.saturating_sub(1);
    }

    pub fn set_report_path(&mut self, path: &str) {
        self.finish.report_path = path.to_string();
        self.finish.report_saved = false;
        self.finish.report_error = None;
    }

    pub fn refresh_report_preview(&mut self) {
        let report = self.build_report();
        self.finish.report_preview = Some(report.to_pretty_json());
        self.finish.report_text_preview = Some(report.summary_text());
        self.dialog = Some(Dialog::PreviewReport);
    }

    pub fn export_report(&mut self) -> Vec<Effect> {
        let report = self.build_report();
        let contents = report.summary_text() + "\n---\n" + &report.to_pretty_json() + "\n";
        let path = self.finish.report_path.trim().to_string();
        if path.is_empty() {
            self.finish.report_error = Some("Choose a local path for the report.".into());
            return vec![];
        }
        self.finish.report_error = None;
        self.log_info("report", "local report export requested");
        vec![Effect::SaveReport {
            path: PathBuf::from(path),
            contents,
        }]
    }

    pub fn build_report(&self) -> Report {
        let outcome = self.finish.outcome;
        let recovery_required = outcome == Some(FinalOutcome::NeedsRecovery)
            || self.install.outcome_unknown
            || self.restart.status == RestartStatus::NeedsRecovery;
        let checks = report_checks(&self.checks.checks);
        let backup = self.backup_verified().map(|b| ReportBackup {
            format: b.format.clone(),
            entries: b.entries,
            original_bytes: b.original_bytes,
            ciphertext_bytes: b.ciphertext_bytes,
            archive_sha256: b.archive_sha256.clone(),
            source_digest: b.source_digest.clone(),
            created_unix: b.created_unix,
            verified: true,
        });
        let mut verification = vec![];
        if let Some(v) = &self.install.verification {
            verification.push(format!(
                "deployed version {} with {} files verified; service links ok={}; root read-only={}; data preserved={}",
                v.version, v.files_verified, v.service_links_ok, v.root_readonly, v.data_preserved
            ));
        }
        if let Some(post) = &self.restart.post {
            verification.push(format!(
                "new boot evaluated={}; overlay mounted={}; daemon healthy={}; guard healthy={}; rescue watcher healthy={}; rescue status clean={}; state snapshot valid={}",
                post.new_boot,
                post.overlay_mounted,
                post.daemon_healthy,
                post.guard_healthy,
                post.rescue_watcher_healthy,
                post.rescue_status_clean,
                post.state_snapshot_valid
            ));
        }
        Report {
            format: "nactopus-installer-report-v1".into(),
            app_version: APP_VERSION.into(),
            generated_unix: now_unix(),
            outcome: outcome
                .map(|o| o.title().to_string())
                .unwrap_or_else(|| "In progress".into()),
            step: self.step.label().into(),
            target_pin: self
                .connect
                .pinned_key
                .as_ref()
                .map(|k| k.fingerprint.clone()),
            host_key_algorithm: self
                .connect
                .pinned_key
                .as_ref()
                .map(|k| k.algorithm.clone()),
            release_version: self
                .release
                .info
                .as_ref()
                .map(|r| r.version.clone())
                .unwrap_or_else(|| APP_VERSION.into()),
            release_digest: self.release.info.as_ref().map(|r| r.digest.clone()),
            release_signed: self.release.info.as_ref().map(|r| r.signed).unwrap_or(false),
            firmware: self
                .connect
                .identity
                .as_ref()
                .and_then(|i| i.firmware.clone())
                .unwrap_or_else(|| TARGET_FIRMWARE.into()),
            mode: self.target.as_ref().and_then(|t| t.mode).map(|m| m.label().to_string()),
            checks,
            backup,
            verification,
            events: self.log.iter().cloned().collect(),
            diagnostics: self.diagnostics.clone(),
            recovery_required,
            user_confirmation: self.finish.user_confirmation.clone(),
        }
    }

    // ------------------------------------------------------------------
    // Cancel / back / close
    // ------------------------------------------------------------------

    pub fn request_cancel(&mut self) -> Vec<Effect> {
        if self.step == Step::Install {
            return self.install_cancel_requested();
        }
        self.dialog = Some(Dialog::ConfirmCancel);
        vec![]
    }

    pub fn confirm_cancel_dialog(&mut self) -> Vec<Effect> {
        if !matches!(self.dialog, Some(Dialog::ConfirmCancel)) {
            return vec![];
        }
        let effects = self.cancel_active_jobs();
        self.reset_wizard_keep_release();
        self.status_message = Some("Cancelled. No target changes were requested.".into());
        effects
    }

    fn cancel_active_jobs(&mut self) -> Vec<Effect> {
        let mut run_ids = vec![];
        if let Some(r) = self.find.browse_run_id.take() {
            run_ids.push(r);
        }
        if let Some(r) = self.connect.probe_run_id.take() {
            run_ids.push(r);
        }
        if let Some(r) = self.connect.run_id.take() {
            run_ids.push(r);
        }
        if let Some(r) = self.checks.run_id.take() {
            run_ids.push(r);
        }
        if let Some(r) = self.review.backup_run_id.take() {
            run_ids.push(r);
        }
        if let Some(r) = self.install.run_id.take() {
            run_ids.push(r);
        }
        run_ids
            .into_iter()
            .map(|run_id| Effect::CancelJob { run_id })
            .collect()
    }

    fn reset_wizard_keep_release(&mut self) {
        let keep_release = self.release.clone();
        let keep_prepare = self.prepare.clone();
        let keep_receipt = self.receipt.clone();
        let keep_pending = self.pending_resume.clone();
        let generation = self.generation + 1;
        let log = std::mem::take(&mut self.log);
        let log_seq = self.log_seq;
        let next_run = self.next_run;
        *self = Controller::new();
        self.release = keep_release;
        self.prepare = keep_prepare;
        self.receipt = keep_receipt;
        self.pending_resume = keep_pending;
        self.generation = generation;
        self.log = log;
        self.log_seq = log_seq;
        self.next_run = next_run;
        self.dialog = None;
        self.step = Step::Prepare;
        self.max_step = Step::Prepare;
    }

    pub fn reset_to_prepare(&mut self) -> Vec<Effect> {
        let effects = self.cancel_active_jobs();
        self.reset_wizard_keep_release();
        self.status_message = None;
        effects
    }

    pub fn go_back(&mut self) -> Vec<Effect> {
        match self.step {
            Step::Prepare | Step::Finish => vec![],
            Step::Find => {
                self.step = Step::Prepare;
                vec![]
            }
            Step::Connect => {
                let mut effects = vec![];
                if let Some(run) = self.connect.probe_run_id.take() {
                    effects.push(Effect::CancelJob { run_id: run });
                }
                if let Some(run) = self.connect.run_id.take() {
                    effects.push(Effect::CancelJob { run_id: run });
                }
                self.connect = ConnectState::default();
                self.step = Step::Find;
                self.max_step = Step::Find;
                effects
            }
            Step::Check => {
                self.step = Step::Connect;
                self.max_step = Step::Connect;
                vec![]
            }
            Step::Review => {
                self.review.confirm_fresh = false;
                self.review.notice = None;
                self.dialog = None;
                self.step = Step::Check;
                self.max_step = Step::Check;
                vec![]
            }
            Step::Install | Step::Restart => vec![],
        }
    }

    /// Called by the window close hook. Returns whether closing is allowed.
    pub fn close_requested(&mut self) -> CloseDecision {
        if self.step == Step::Install && self.install.active {
            if self.install.lock_cancel || self.install.phase.is_commit_or_later() {
                self.install.lock_cancel = true;
                self.install.notice =
                    Some("Finishing a safe step. Closing is disabled until the target completes or unwinds.".into());
                self.dialog = Some(Dialog::FinishingSafeStep);
            } else {
                self.dialog = Some(Dialog::ConfirmCancel);
            }
            return CloseDecision::Block;
        }
        if self.dialog.is_some() {
            self.dismiss_dialog();
            return CloseDecision::Block;
        }
        CloseDecision::Allow
    }

    // ------------------------------------------------------------------
    // Invalidation
    // ------------------------------------------------------------------

    fn invalidate_from_connect(&mut self) -> Vec<Effect> {
        let effects = self.cancel_active_jobs();
        self.invalidate_from_connect_no_cancel();
        effects
    }

    fn invalidate_from_connect_no_cancel(&mut self) {
        self.generation += 1;
        self.connect = ConnectState::default();
        self.checks = ChecksState::default();
        self.review = ReviewState::default();
        self.install = InstallState::default();
        self.restart = RestartState::default();
        self.finish = FinishState::default();
        self.target = None;
        self.recovery = None;
        self.dialog = None;
        if self.step > Step::Find {
            self.step = Step::Find;
        }
        self.max_step = self.max_step.min(Step::Find);
    }

    fn update_target_strip_key(&mut self, key: &HostKey) {
        if let Some(target) = &mut self.target {
            target.fingerprint = key.fingerprint.clone();
            target.algorithm = key.algorithm.clone();
        }
    }

    fn update_target_strip_mode(&mut self, mode: Option<InstallMode>) {
        if let Some(target) = &mut self.target {
            target.mode = mode;
        }
    }

    pub fn tick(&mut self) {
        let now = Instant::now();
        self.last_tick = now;
        if self.checks.status == ChecksStatus::Ready && !self.checks.expired {
            if let Some(at) = self.checks.checked_at {
                if now.duration_since(at).as_secs() >= CHECKS_TTL_SECONDS {
                    self.checks.expired = true;
                    self.checks.notice =
                        Some("Checks expired. Recheck immediately before writing.".into());
                    self.review.confirm_fresh = false;
                    if matches!(self.dialog, Some(Dialog::ConfirmInstall)) {
                        self.dialog = None;
                    }
                    self.log_info("check", "checks expired");
                }
            }
        }
        if self.install.active {
            self.install.elapsed_ms = now
                .duration_since(self.install.started_at)
                .as_millis() as u64;
        }
    }

    fn enter_recovery(&mut self, code: &str) {
        let rescue = self.diagnostics.clone();
        self.recovery = Some(RecoveryInfo {
            title: "Outcome unknown — inspect before any retry".into(),
            summary: "The target may have a partial installation or an unverified rollback. Normal retry is blocked. Reconnect read-only, inspect the operation marker, boot ID, inventory and rescue status; do not reset rescue counters automatically.".into(),
            instructions: default_recovery_info().instructions,
            rescue,
        });
        self.install.outcome_unknown = true;
        self.install.active = false;
        self.install.lock_cancel = true;
        self.restart.status = if self.restart.status == RestartStatus::NeedsRecovery {
            RestartStatus::NeedsRecovery
        } else {
            RestartStatus::OutcomeUnknown
        };
        self.finish.outcome = Some(FinalOutcome::NeedsRecovery);
        self.log_error("install", code);
    }

    // ------------------------------------------------------------------
    // Worker events
    // ------------------------------------------------------------------

    pub fn apply_worker_event(&mut self, event: WorkerEvent) -> Vec<Effect> {
        let WorkerEvent {
            run_id,
            seq,
            payload,
        } = event;
        match payload {
            WorkerEventPayload::ReleaseVerified(result) => {
                if self.release_check_run.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                match result {
                    Ok(info) => {
                        let previous_digest = self.release.info.as_ref().map(|r| r.digest.clone());
                        if previous_digest.is_some() && previous_digest != Some(info.digest.clone()) {
                            let effects = self.invalidate_from_connect();
                            self.status_message =
                                Some("Release changed. Reconnect and check again.".into());
                            self.release.info = Some(info);
                            self.release.status = ReleaseStatus::Verified;
                            self.release.error = None;
                            return effects;
                        }
                        self.release.info = Some(info);
                        self.release.status = ReleaseStatus::Verified;
                        self.release.error = None;
                        self.log_info("release", "local release verified");
                    }
                    Err(err) => {
                        self.release.status = ReleaseStatus::Failed;
                        self.release.error = Some(err.clone());
                        self.release.info = None;
                        self.log_error("release", &err.code);
                    }
                }
            }
            WorkerEventPayload::Interfaces(interfaces) => {
                self.find.interfaces = interfaces;
                let usable = |i: &&InterfaceInfo| i.private && i.up;
                let current = self.find.selected_interface.as_deref();
                if !self.find.interfaces.iter().filter(usable).any(|i| Some(i.name.as_str()) == current) {
                    self.find.selected_interface = self.find.interfaces.iter().filter(usable)
                        .min_by_key(|i| !i.name.starts_with("en")).map(|i| i.name.clone());
                }
            }
            WorkerEventPayload::BrowseFinished { candidates, error } => {
                if self.find.browse_run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                if let Some(err) = error {
                    self.find.browse = BrowseStatus::Failed;
                    self.find.browse_error = Some(err);
                    self.find.candidates.clear();
                } else {
                    let mut seen = std::collections::HashSet::new();
                    let mut clean = vec![];
                    for mut c in candidates {
                        if validate_endpoint(&c.endpoint).is_err() {
                            continue;
                        }
                        c.advertised_name = sanitize_token(&c.advertised_name, 64);
                        if seen.insert(c.endpoint.key()) {
                            clean.push(c);
                        }
                    }
                    self.find.candidates = clean;
                    self.find.browse = if self.find.candidates.is_empty() {
                        BrowseStatus::Empty
                    } else {
                        BrowseStatus::Candidates
                    };
                }
            }
            WorkerEventPayload::HostKeyProbed { key, pinned } => {
                if self.connect.probe_run_id.as_deref() != Some(run_id.as_str())
                    && self.connect.run_id.as_deref() != Some(run_id.as_str())
                {
                    return vec![];
                }
                if validate_host_key(&key).is_err() {
                    self.connect.phase = ConnectPhase::Failed;
                    self.connect.error = Some(WorkerError::new(
                        "host_key_invalid",
                        "The NAC returned an invalid host key.",
                        RetryClass::UserAction,
                    ));
                    return vec![];
                }
                self.connect.host_key = Some(key.clone());
                self.update_target_strip_key(&key);
                match pinned {
                    Some(existing) if existing.fingerprint == key.fingerprint => {
                        self.connect.pinned_key = Some(existing);
                        self.connect.phase = ConnectPhase::AwaitingCredentials;
                        self.connect.notice = Some(
                            "Host key matches the pin stored for this address.".into(),
                        );
                    }
                    Some(existing) => {
                        self.connect.pinned_key = Some(existing);
                        self.connect.phase = ConnectPhase::HostKeyChanged;
                        self.connect.error = Some(WorkerError::new(
                            "host_key_changed",
                            "The host key for this address changed. Connection is blocked until you independently re-verify it and deliberately replace the pin.",
                            RetryClass::UserAction,
                        ));
                        self.log_error("connect", "host_key_changed");
                    }
                    None => {
                        self.connect.pinned_key = None;
                        self.connect.phase = ConnectPhase::FirstUseTrust;
                        self.connect.trust_compared = false;
                        self.connect.notice = Some(
                            "Compare this fingerprint with the NAC using an independent channel before continuing.".into(),
                        );
                    }
                }
            }
            WorkerEventPayload::HostKeyError(err) => {
                if self.connect.probe_run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                self.connect.phase = ConnectPhase::Failed;
                self.connect.error = Some(err.clone());
                self.log_error("connect", &err.code);
            }
            WorkerEventPayload::PinStored { endpoint, key } => {
                if self.connect.endpoint.as_ref() != Some(&endpoint) {
                    return vec![];
                }
                self.connect.pinned_key = Some(key.clone());
                self.update_target_strip_key(&key);
            }
            WorkerEventPayload::PinFailed(err) => {
                self.connect.phase = ConnectPhase::Failed;
                self.connect.error = Some(err.clone());
                self.log_error("connect", &err.code);
            }
            WorkerEventPayload::AgentIdentities(ids) => {
                self.set_connect_agent_identities(ids);
            }
            WorkerEventPayload::AgentIdentitiesFailed(err) => {
                self.connect.auth_error = Some(err);
            }
            WorkerEventPayload::Connected { identity } => {
                if self.connect.run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                self.connect.identity = Some(identity.clone());
                self.connect.phase = ConnectPhase::Connected;
                self.connect.error = None;
                if let Some(target) = &mut self.target {
                    target.firmware = identity.firmware.clone().unwrap_or_else(|| TARGET_FIRMWARE.into());
                    if let Some(v) = &identity.installed_version {
                        target.version = v.clone();
                    }
                }
                self.log_info("connect", "authenticated and identified read-only");
                if !identity.root {
                    self.connect.phase = ConnectPhase::InsufficientPermissions;
                    self.connect.not_root_message = Some(format!(
                        "Signed in as '{}' (uid {}), not root. Nactopus needs existing authorized root SSH. This installer never attempts privilege escalation.",
                        identity.user, identity.uid
                    ));
                    return vec![];
                }
                // Resume a pending receipt only when the pinned host key matches.
                if let Some(receipt) = self.pending_resume.clone() {
                    if self
                        .connect
                        .pinned_key
                        .as_ref()
                        .map(|k| k.fingerprint == receipt.target_pin)
                        .unwrap_or(false)
                    {
                        self.receipt = Some(receipt.clone());
                        self.pending_resume = None;
                        match receipt.phase {
                            ReceiptPhase::AwaitingRestart => {
                                self.step = Step::Restart;
                                self.max_step = Step::Restart;
                                self.restart = RestartState::awaiting_restart();
                                if !receipt.boot_id_before.is_empty() && self.connect.identity.as_ref()
                                    .is_some_and(|i| !i.boot_id.is_empty() && i.boot_id != receipt.boot_id_before)
                                {
                                    self.manual_restart_done();
                                }
                                return vec![];
                            }
                            ReceiptPhase::AwaitingUserCheck | ReceiptPhase::NeedsRecovery => {
                                self.step = Step::Restart;
                                self.max_step = Step::Restart;
                                self.restart = RestartState::awaiting_restart();
                                self.restart.status = if receipt.phase == ReceiptPhase::NeedsRecovery {
                                    RestartStatus::NeedsRecovery
                                } else {
                                    RestartStatus::AwaitingReconnect
                                };
                                self.restart.notice = Some(
                                    "Resumed from the private receipt with the same pinned NAC.".into(),
                                );
                                return vec![];
                            }
                            ReceiptPhase::Verified => {
                                self.finish.outcome = Some(FinalOutcome::Verified);
                                self.step = Step::Finish;
                                self.max_step = Step::Finish;
                                return vec![];
                            }
                            ReceiptPhase::Reconnecting => {}
                        }
                    }
                }
                self.step = Step::Check;
                self.max_step = self.max_step.max(Step::Check);
                return self.issue_checks();
            }
            WorkerEventPayload::ConnectFailed(err) => {
                if self.connect.run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                self.log_error("connect", &err.code);
                match err.code.as_str() {
                    "auth_rejected" => {
                        self.connect.phase = ConnectPhase::AwaitingCredentials;
                        self.connect.auth_error = Some(err);
                        self.connect.notice =
                            Some("Authentication was rejected. Choose credentials and try again.".into());
                    }
                    "host_key_changed" | "host_key_not_pinned" => {
                        self.connect.phase = ConnectPhase::HostKeyChanged;
                        self.connect.error = Some(err);
                    }
                    "insufficient_permissions" => {
                        self.connect.phase = ConnectPhase::InsufficientPermissions;
                        self.connect.error = Some(err);
                    }
                    _ => {
                        self.connect.phase = ConnectPhase::Failed;
                        self.connect.error = Some(err);
                    }
                }
            }
            WorkerEventPayload::ChecksReady {
                checks,
                existing_install,
                stock_sha256,
                state_digest,
            } => {
                if self.checks.run_id.as_deref() != Some(run_id.as_str())
                    || self.checks.generation != self.generation
                {
                    return vec![];
                }
                self.checks.status = ChecksStatus::Ready;
                self.checks.checks = checks;
                self.checks.checked_at = Some(Instant::now());
                self.checks.expired = false;
                self.checks.existing_install = existing_install;
                self.checks.stock_sha256 = stock_sha256;
                self.checks.state_digest = state_digest;
                self.checks.error = None;
                self.log_info("check", "read-only checks completed");
            }
            WorkerEventPayload::ChecksFailed(err) => {
                if self.checks.run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                self.checks.status = ChecksStatus::Ready;
                self.checks.error = Some(err.clone());
                self.checks.checked_at = Some(Instant::now());
                self.checks.checks.push(CheckResult::new(
                    "access",
                    "Read-only checks completed",
                    if err.retry == RetryClass::RecoveryRequired {
                        CheckStatus::RecoveryRequired
                    } else {
                        CheckStatus::Blocked
                    },
                    err.code.clone(),
                    "All mandatory checks must pass",
                    err.message.clone(),
                ));
                self.log_error("check", &err.code);
            }
            WorkerEventPayload::BackupFinished { info, state_digest } => {
                if self.review.backup_run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                if let Some(expected) = &self.checks.state_digest {
                    if *expected != state_digest || info.source_digest != state_digest {
                        self.review.backup_status = BackupStatus::Failed(WorkerError::new(
                            "backup_state_changed",
                            "The backup was verified, but the target data changed since the checks. Recheck and back up again.",
                            RetryClass::FreshCheckRequired,
                        ));
                        self.review.confirm_fresh = false;
                        return vec![];
                    }
                }
                self.review.backup_status = BackupStatus::Verified(info);
                self.review.notice =
                    Some("Encrypted backup created, reopened and verified entry by entry.".into());
                self.log_info("backup", "backup verified");
            }
            WorkerEventPayload::BackupFailed(err) => {
                if self.review.backup_run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                self.review.backup_status = BackupStatus::Failed(err.clone());
                self.review.confirm_fresh = false;
                self.review.error = Some(err.message.clone());
                self.log_error("backup", &err.code);
            }
            WorkerEventPayload::InstallEvent(ev) => {
                if self.install.run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                let entry = log_entry_from_safe_event(self.log_seq + 1, &ev);
                if self.install.details.len() >= MAX_LOG_ENTRIES {
                    self.install.details.remove(0);
                }
                self.install.details.push(entry.clone());
                self.log(entry);
                if ev.kind == "phase" && ev.phase == "commit" {
                    self.lock_for_commit();
                    self.install.phase = InstallPhase::Commit;
                    self.install.phase_started = Instant::now();
                }
            }
            WorkerEventPayload::InstallPhase(phase) => {
                if self.install.run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                if phase.is_commit_or_later() {
                    self.lock_for_commit();
                }
                if self.install.phase != phase {
                    self.install.phase = phase;
                    self.install.phase_started = Instant::now();
                }
            }
            WorkerEventPayload::InstallProgress {
                phase,
                done,
                total,
            } => {
                if self.install.run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                if self.install.phase != phase {
                    self.install.phase = phase;
                    self.install.phase_started = Instant::now();
                }
                if phase.is_commit_or_later() {
                    self.lock_for_commit();
                }
                self.install.bytes_done = done;
                self.install.bytes_total = total;
            }
            WorkerEventPayload::InstallFinished {
                verification,
                install_digest,
                stock_sha256,
            } => {
                if self.install.run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                self.install.active = false;
                self.install.phase = InstallPhase::Inspect;
                self.install.verification = Some(verification.clone());
                self.install.install_digest = Some(install_digest.clone());
                self.install.stock_sha256 = Some(stock_sha256.clone());
                self.install.bytes_done = self.install.bytes_total;
                self.install.notice =
                    Some("Transfer, commit and pre-restart verification completed.".into());
                self.log_info("install", "pre-restart verification passed");
                let firmware = self
                    .connect
                    .identity
                    .as_ref()
                    .and_then(|i| i.firmware.clone())
                    .unwrap_or_else(|| TARGET_FIRMWARE.into());
                let mode = self.review.mode;
                let receipt = Receipt {
                    format_version: 1,
                    app_version: APP_VERSION.into(),
                    target_pin: self
                        .connect
                        .pinned_key
                        .as_ref()
                        .map(|k| k.fingerprint.clone())
                        .unwrap_or_default(),
                    run_id: run_id.clone(),
                    release_digest: self
                        .release
                        .info
                        .as_ref()
                        .map(|r| r.digest.clone())
                        .unwrap_or_default(),
                    stock_sha256,
                    state_digest: if mode == InstallMode::Reinstall {
                        self.checks.state_digest.clone()
                    } else {
                        None
                    },
                    install_digest: Some(install_digest),
                    expected_version: verification.version.clone(),
                    firmware,
                    mode,
                    boot_id_before: verification.boot_id_before.clone(),
                    phase: ReceiptPhase::AwaitingRestart,
                    created_unix: now_unix(),
                    updated_unix: now_unix(),
                };
                self.receipt = Some(receipt.clone());
                self.pending_resume = None;
                self.restart = RestartState::awaiting_restart();
                self.restart.status = RestartStatus::AwaitRestart;
                self.step = Step::Restart;
                self.max_step = self.max_step.max(Step::Restart);
                self.log_phase("restart");
                return vec![Effect::SaveReceipt(receipt)];
            }
            WorkerEventPayload::InstallFailed(err) => {
                if self.install.run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                self.install.active = false;
                self.install.error = Some(err.clone());
                if err.mutation_started || err.retry == RetryClass::RecoveryRequired {
                    self.enter_recovery(if err.code.is_empty() {
                        "install_failed_after_mutation"
                    } else {
                        &err.code
                    });
                    self.restart.status = RestartStatus::OutcomeUnknown;
                    self.step = Step::Restart;
                    self.max_step = self.max_step.max(Step::Restart);
                    self.install.notice = Some(
                        "Outcome unknown. Inspect the target before any retry; install and reboot are never resent automatically."
                            .into(),
                    );
                    let receipt = Receipt {
                        format_version: 1,
                        app_version: APP_VERSION.into(),
                        target_pin: self
                            .connect
                            .pinned_key
                            .as_ref()
                            .map(|k| k.fingerprint.clone())
                            .unwrap_or_default(),
                        run_id: run_id.clone(),
                        release_digest: self
                            .release
                            .info
                            .as_ref()
                            .map(|r| r.digest.clone())
                            .unwrap_or_default(),
                        stock_sha256: self.checks.stock_sha256.clone().unwrap_or_default(),
                        state_digest: if self.review.mode == InstallMode::Reinstall {
                            self.checks.state_digest.clone()
                        } else {
                            None
                        },
                        install_digest: None,
                        expected_version: APP_VERSION.into(),
                        firmware: self
                            .connect
                            .identity
                            .as_ref()
                            .and_then(|i| i.firmware.clone())
                            .unwrap_or_else(|| TARGET_FIRMWARE.into()),
                        mode: self.review.mode,
                        boot_id_before: self
                            .connect
                            .identity
                            .as_ref()
                            .map(|i| i.boot_id.clone())
                            .unwrap_or_default(),
                        phase: ReceiptPhase::NeedsRecovery,
                        created_unix: now_unix(),
                        updated_unix: now_unix(),
                    };
                    self.receipt = Some(receipt.clone());
                    let run = self.run_id("inspect");
                    self.restart.run_id = Some(run.clone());
                    return vec![
                        Effect::SaveReceipt(receipt),
                        Effect::InspectOutcome { run_id: run },
                    ];
                }
                self.install.notice = Some(
                    "Stopped before mutation. Safe to retry after a fresh check.".into(),
                );
                self.log_error("install", &err.code);
            }
            WorkerEventPayload::InstallCancelled => {
                if self.install.run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                if self.install.phase.is_commit_or_later() || self.install.lock_cancel {
                    self.install.lock_cancel = true;
                    self.install.notice = Some(
                        "Finishing a safe step. The target is completing or unwinding its current change."
                            .into(),
                    );
                    return vec![];
                }
                self.install = InstallState::default();
                self.review.confirm_fresh = false;
                self.step = Step::Check;
                self.max_step = Step::Check;
                self.checks.expired = true;
                self.checks.notice = Some("Cancelled before mutation. Recheck before trying again.".into());
                self.log_info("install", "cancelled before mutation");
            }
            WorkerEventPayload::ReconnectFinished(verification) => {
                if self.restart.run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                let clean = verification.new_boot
                    && verification.expected_version == verification.observed_version.clone().unwrap_or_default()
                    && verification.expected_version == APP_VERSION
                    && verification.overlay_mounted
                    && verification.daemon_healthy
                    && verification.guard_healthy
                    && verification.rescue_watcher_healthy
                    && verification.rescue_status_clean
                    && verification.state_snapshot_valid;
                self.restart.post = Some(verification);
                if clean {
                    self.restart.status = RestartStatus::AwaitingUserCheck;
                    self.restart.notice = Some(
                        "Services verified after a new boot. Open Applications on the NAC, launch Nactopus, then confirm here."
                            .into(),
                    );
                    self.log_info("verify", "services verified after new boot");
                    if let Some(receipt) = &mut self.receipt {
                        receipt.phase = ReceiptPhase::AwaitingUserCheck;
                        receipt.updated_unix = now_unix();
                    }
                    if let Some(receipt) = self.receipt.clone() {
                        return vec![Effect::SaveReceipt(receipt)];
                    }
                } else {
                    self.restart.status = RestartStatus::NeedsRecovery;
                    self.restart.error = Some(WorkerError::new(
                        "post_restart_verification_failed",
                        "Reconnected, but one or more post-restart checks did not pass.",
                        RetryClass::RecoveryRequired,
                    ));
                    self.finish.outcome = Some(FinalOutcome::NeedsRecovery);
                    self.log_error("verify", "post_restart_verification_failed");
                }
            }
            WorkerEventPayload::ReconnectFailed(err) => {
                if self.restart.run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                if err.code == "host_key_changed" {
                    self.restart.status = RestartStatus::NeedsRecovery;
                    self.restart.error = Some(err);
                    self.finish.outcome = Some(FinalOutcome::NeedsRecovery);
                } else if err.code == "auth_rejected" {
                    self.restart.status = RestartStatus::AwaitingReconnect;
                    self.restart.recredential_error =
                        Some("Authentication was rejected. Enter credentials again.".into());
                    self.restart.error = Some(err);
                } else {
                    self.restart.status = RestartStatus::AwaitingReconnect;
                    self.restart.error = Some(err.clone());
                    self.restart.notice = Some(
                        "Still waiting to reconnect. Check network and power, then reconnect to the same pin."
                            .into(),
                    );
                    self.log_error("reconnect", &err.code);
                }
            }
            WorkerEventPayload::OutcomeInspected {
                state,
                verification,
                rescue,
            } => {
                if self.restart.run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                self.diagnostics = Some(rescue.clone());
                self.restart.rescue = Some(rescue.clone());
                match state {
                    OutcomeState::Committed => {
                        if let Some(v) = verification {
                            let mode = self.review.mode;
                            let run = self
                                .install
                                .run_id
                                .clone()
                                .unwrap_or_else(|| run_id.clone());
                            self.install.outcome_unknown = false;
                            self.install.active = false;
                            self.install.error = None;
                            self.install.verification = Some(v.clone());
                            self.install.notice = Some(
                                "Read-only inspection found a consistent commit; restart when ready."
                                    .into(),
                            );
                            let receipt = Receipt {
                                format_version: 1,
                                app_version: APP_VERSION.into(),
                                target_pin: self
                                    .connect
                                    .pinned_key
                                    .as_ref()
                                    .map(|k| k.fingerprint.clone())
                                    .unwrap_or_default(),
                                run_id: run,
                                release_digest: self
                                    .release
                                    .info
                                    .as_ref()
                                    .map(|r| r.digest.clone())
                                    .unwrap_or_default(),
                                stock_sha256: self.checks.stock_sha256.clone().unwrap_or_default(),
                                state_digest: if mode == InstallMode::Reinstall {
                                    self.checks.state_digest.clone()
                                } else {
                                    None
                                },
                                install_digest: None,
                                expected_version: v.version.clone(),
                                firmware: self
                                    .connect
                                    .identity
                                    .as_ref()
                                    .and_then(|i| i.firmware.clone())
                                    .unwrap_or_else(|| TARGET_FIRMWARE.into()),
                                mode,
                                boot_id_before: v.boot_id_before.clone(),
                                phase: ReceiptPhase::AwaitingRestart,
                                created_unix: now_unix(),
                                updated_unix: now_unix(),
                            };
                            self.receipt = Some(receipt.clone());
                            self.restart = RestartState::awaiting_restart();
                            self.step = Step::Restart;
                            self.max_step = self.max_step.max(Step::Restart);
                            self.finish.outcome = None;
                            return vec![Effect::SaveReceipt(receipt)];
                        } else {
                            self.restart.status = RestartStatus::NeedsRecovery;
                        }
                    }
                    OutcomeState::RolledBack
                    | OutcomeState::Partial
                    | OutcomeState::MarkerPresent
                    | OutcomeState::Unknown => {
                        self.restart.status = RestartStatus::NeedsRecovery;
                        self.install.outcome_unknown = true;
                        self.finish.outcome = Some(FinalOutcome::NeedsRecovery);
                        self.log_error("recovery", "outcome_not_committed");
                    }
                }
                self.recovery = Some(RecoveryInfo {
                    title: "Recovery required".into(),
                    summary: match state {
                        OutcomeState::RolledBack => "Read-only inspection indicates a rollback. Normal retry stays blocked until you review the recovery instructions and recheck.".into(),
                        OutcomeState::Partial => "Partial state was found. Activation and normal retry are blocked. Follow the reviewed recovery procedure.".into(),
                        OutcomeState::MarkerPresent => "An operation marker is still present. The install did not prove a consistent commit or rollback. Do not retry or reboot automatically.".into(),
                        _ => "The target outcome could not be verified. Do not retry automatically.".into(),
                    },
                    instructions: default_recovery_info().instructions,
                    rescue: Some(rescue),
                });
            }
            WorkerEventPayload::OutcomeInspectFailed(err) => {
                if self.restart.run_id.as_deref() != Some(run_id.as_str()) {
                    return vec![];
                }
                self.restart.status = RestartStatus::NeedsRecovery;
                self.restart.error = Some(err.clone());
                self.finish.outcome = Some(FinalOutcome::NeedsRecovery);
                self.enter_recovery(&err.code);
                self.restart.status = RestartStatus::NeedsRecovery;
            }
            WorkerEventPayload::DiagnosticsReady(summary) => {
                self.diagnostics = Some(summary.sanitize());
                self.diagnostics_error = None;
            }
            WorkerEventPayload::DiagnosticsFailed(err) => {
                self.diagnostics_error = Some(err);
            }
            WorkerEventPayload::ReportSaved { path } => {
                self.finish.report_saved = true;
                self.finish.report_error = None;
                self.finish.report_path = path.to_string_lossy().to_string();
                self.log_info("report", "local report saved");
            }
            WorkerEventPayload::ReportSaveFailed(err) => {
                self.finish.report_saved = false;
                self.finish.report_error = Some(sanitize_token(&err, 160));
            }
        }
        let _ = seq;
        vec![]
    }

    pub fn request_diagnostics(&mut self) -> Vec<Effect> {
        self.dialog = Some(Dialog::Diagnostics);
        self.diagnostics = None;
        self.diagnostics_error = None;
        let run_id = self.run_id("diag");
        vec![Effect::ReadDiagnostics { run_id }]
    }

    /// Record the result of loading pinned hosts at startup. Used only to give
    /// the UI a list of endpoints for resuming a receipt.
    pub fn resume_receipt(&mut self, receipt: Receipt) {
        self.pending_resume = Some(receipt);
        self.step = Step::Find;
        self.max_step = Step::Find;
        self.find.notice = Some(
            "Enter or select the same NAC. Its host key must match the saved pin before the pending run is resumed."
                .into(),
        );
    }
}

/// Per-OS conventional directory for Nactopus backups.
///
/// macOS and Windows use `~/Documents/Nactopus/`; Linux and other platforms
/// use `~/Nactopus/`. The worker is responsible for creating this directory
/// and any missing parents before writing the backup file; the controller
/// only computes the path and never performs I/O.
pub fn default_backup_dir() -> PathBuf {
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    {
        if let Some(user) = directories::UserDirs::new() {
            if let Some(docs) = user.document_dir() {
                return docs.join("Nactopus");
            }
        }
    }
    if let Some(base) = directories::BaseDirs::new() {
        return base.home_dir().join("Nactopus");
    }
    let home = std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."));
    home.join("Nactopus")
}

/// Default backup location shown as a UI placeholder. Returns the per-OS
/// conventional backup directory; the controller overrides this with a
/// target-specific, date-stamped file path when the Review step is reached.
pub fn default_backup_path() -> String {
    default_backup_dir().to_string_lossy().to_string()
}

/// Convert unix seconds to an ISO `YYYY-MM-DD` date string using the
/// civil-calendar algorithm (Howard Hinnant). No external date dependency.
fn iso_date_from_unix(secs: u64) -> String {
    let days = (secs / 86_400) as i64;
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe as i64 + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    format!("{y:04}-{m:02}-{d:02}")
}

pub fn default_report_path() -> String {
    let home = std::env::var("HOME").unwrap_or_else(|_| ".".into());
    format!("{home}/Nactopus-installer-report.txt")
}

pub fn default_recovery_info() -> RecoveryInfo {
    RecoveryInfo {
        title: "Recovery required".into(),
        summary: "Follow these reviewed read-only steps before any repair or removal. Rescue stays independent of the daemon and self-update. Never reset rescue counters automatically, and never retry install or reboot automatically."
            .into(),
        instructions: vec![
            "Keep the NAC powered from a stable supply and do not power it off during a mount or unit change.".into(),
            "Over existing authorized root SSH, run `python3 tools/deploy.py rescue-status` and `python3 tools/deploy.py diag --lines 100` from a trusted checkout, or use Diagnostics here while connected.".into(),
            "Confirm the pinned target address and host key fingerprint match the receipt. A changed key blocks recovery.".into(),
            "Inspect the operation marker, boot ID, installed version, preserved data and overlay mount state before deciding on repair or removal.".into(),
            "Rescue disables the overlay after two failed boots and managed package activation after three; confirm the boot counter (`nactopus-rescue.sh confirm`) only after a verified healthy boot.".into(),
            "A clean recovery needs the compatible reviewed procedure from docs/OPERATIONS.md. Restoring a backup requires explicit selection of the verified encrypted backup and the matching passphrase. Backup covers manager data only.".into(),
            "Uninstall removes all of /opt/nactopus, /tmp/nactopus and /run/nactopus including packages, sources, configuration and state. Back up anything you need first.".into(),
        ],
        rescue: None,
    }
}

pub fn make_receipt(
    target_pin: &str,
    run_id: &str,
    release_digest: &str,
    boot_id_before: &str,
) -> Receipt {
    Receipt {
        format_version: 1,
        app_version: APP_VERSION.into(),
        target_pin: target_pin.into(),
        run_id: run_id.into(),
        release_digest: release_digest.into(),
        stock_sha256: String::new(),
        state_digest: None,
        install_digest: None,
        expected_version: APP_VERSION.into(),
        firmware: TARGET_FIRMWARE.into(),
        mode: InstallMode::Fresh,
        boot_id_before: boot_id_before.into(),
        phase: ReceiptPhase::AwaitingRestart,
        created_unix: now_unix(),
        updated_unix: now_unix(),
    }
}
