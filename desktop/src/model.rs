//! Shared domain types for the Nactopus desktop installer.
//!
//! Everything in this module is plain data so the controller can be tested
//! without a window, a network or a target.

use serde::{Deserialize, Serialize};
use std::fmt;

pub const APP_VERSION: &str = env!("CARGO_PKG_VERSION");
pub const TARGET_FIRMWARE: &str = "44.07.33.32";
pub const TARGET_WAVE: &str = "Wave 4";
pub const OFFICIAL_FEED_URL: &str =
    "https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json";
pub const OPEN_MY_NAC_URL: &str = "https://github.com/ludwig-v/open-my-nac#readme";
pub const DESIGN_REFERENCE_URL: &str =
    "https://github.com/Omelnyk55/nac_unchained/issues/128";
pub const FLINT_URL: &str = "https://flintsystem.design/";

/// The six manager data paths that a reinstall must preserve.
pub const MANAGED_PATHS: [&str; 6] = [
    "etc/sources.json",
    "etc/keys",
    "etc/nactopus.conf",
    "packages",
    "config",
    "state",
];

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Step {
    Prepare = 1,
    Find = 2,
    Connect = 3,
    Check = 4,
    Review = 5,
    Install = 6,
    Restart = 7,
    Finish = 8,
}

impl Step {
    pub const ALL: [Step; 8] = [
        Step::Prepare,
        Step::Find,
        Step::Connect,
        Step::Check,
        Step::Review,
        Step::Install,
        Step::Restart,
        Step::Finish,
    ];

    pub fn number(self) -> u8 {
        self as u8
    }

    pub fn index(self) -> usize {
        (self as u8 - 1) as usize
    }

    pub fn label(self) -> &'static str {
        match self {
            Step::Prepare => "Prepare",
            Step::Find => "Find",
            Step::Connect => "Connect",
            Step::Check => "Check",
            Step::Review => "Review",
            Step::Install => "Install",
            Step::Restart => "Restart",
            Step::Finish => "Finish",
        }
    }

    pub fn title(self) -> &'static str {
        match self {
            Step::Prepare => "Prepare your NAC",
            Step::Find => "Find your NAC",
            Step::Connect => "Connect and verify",
            Step::Check => "Check compatibility",
            Step::Review => "Protect and review",
            Step::Install => "Install Nactopus",
            Step::Restart => "Restart and verify",
            Step::Finish => "Finish",
        }
    }

    pub fn next(self) -> Option<Step> {
        match self {
            Step::Prepare => Some(Step::Find),
            Step::Find => Some(Step::Connect),
            Step::Connect => Some(Step::Check),
            Step::Check => Some(Step::Review),
            Step::Review => Some(Step::Install),
            Step::Install => Some(Step::Restart),
            Step::Restart => Some(Step::Finish),
            Step::Finish => None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CheckStatus {
    Pending,
    Pass,
    Blocked,
    RecoveryRequired,
    Unknown,
}

impl CheckStatus {
    pub fn label(self) -> &'static str {
        match self {
            CheckStatus::Pending => "Pending",
            CheckStatus::Pass => "Pass",
            CheckStatus::Blocked => "Blocked",
            CheckStatus::RecoveryRequired => "Recovery required",
            CheckStatus::Unknown => "Unknown",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct CheckResult {
    pub id: String,
    pub title: String,
    pub status: CheckStatus,
    pub mandatory: bool,
    pub observed: String,
    pub expected: String,
    pub detail: String,
}

impl CheckResult {
    pub fn new(
        id: impl Into<String>,
        title: impl Into<String>,
        status: CheckStatus,
        observed: impl Into<String>,
        expected: impl Into<String>,
        detail: impl Into<String>,
    ) -> Self {
        Self {
            id: id.into(),
            title: title.into(),
            status,
            mandatory: true,
            observed: observed.into(),
            expected: expected.into(),
            detail: detail.into(),
        }
    }

    pub fn optional(mut self) -> Self {
        self.mandatory = false;
        self
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum InstallMode {
    Fresh,
    Reinstall,
}

impl InstallMode {
    pub fn label(self) -> &'static str {
        match self {
            InstallMode::Fresh => "Fresh install",
            InstallMode::Reinstall => "Reinstall · keep my data",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TilePlacement {
    Tab,
    Connectivity,
    Vehicle,
}

impl TilePlacement {
    pub const ALL: [TilePlacement; 3] = [
        TilePlacement::Tab,
        TilePlacement::Connectivity,
        TilePlacement::Vehicle,
    ];

    pub fn label(self) -> &'static str {
        match self {
            TilePlacement::Tab => "Applications › Nactopus",
            TilePlacement::Connectivity => "Connectivity tile",
            TilePlacement::Vehicle => "Vehicle tile",
        }
    }

    pub fn cli_value(self) -> &'static str {
        match self {
            TilePlacement::Tab => "tab",
            TilePlacement::Connectivity => "connectivity",
            TilePlacement::Vehicle => "vehicle",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReleaseInfo {
    pub version: String,
    pub firmware: String,
    pub wave: String,
    pub digest: String,
    pub signed: bool,
    pub signer: String,
    pub files: usize,
    pub checks: Vec<CheckResult>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct HostKey {
    /// Negotiated host key algorithm, e.g. `ssh-ed25519` or `rsa-sha2-512`.
    pub algorithm: String,
    /// OpenSSH-style `SHA256:...` fingerprint of the host key.
    pub fingerprint: String,
    /// OpenSSH public key line (used for exact pin comparison).
    pub public_key: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Candidate {
    pub endpoint: crate::endpoint::Endpoint,
    pub interface: String,
    pub advertised_name: String,
    pub last_seen_ms: u64,
    pub source: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct InterfaceInfo {
    pub name: String,
    pub addresses: Vec<String>,
    pub private: bool,
    pub up: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TargetIdentity {
    pub uid: u32,
    pub user: String,
    pub root: bool,
    pub installed_version: Option<String>,
    pub firmware: Option<String>,
    pub wave: Option<String>,
    pub hardware: Vec<String>,
    pub boot_id: String,
    pub root_mount_readonly: bool,
    pub overlay_mounted: bool,
    pub open_my_nac: SetupEvidence,
    pub user_reported_open_my_nac: bool,
    pub state_digest: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SetupEvidence {
    /// A documented version-specific marker was read after authentication.
    Detected(String),
    /// No marker was validated; an SSID, banner or root shell is not proof.
    Unknown,
}

impl SetupEvidence {
    pub fn label(&self) -> &'static str {
        match self {
            SetupEvidence::Detected(_) => "Detected",
            SetupEvidence::Unknown => "Unknown",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum AuthChoice {
    Agent { identity: String },
    KeyFile { path: String },
    Password,
}

impl AuthChoice {
    pub fn label(&self) -> &'static str {
        match self {
            AuthChoice::Agent { .. } => "SSH agent identity",
            AuthChoice::KeyFile { .. } => "Private key file",
            AuthChoice::Password => "Session password",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AgentIdentity {
    pub fingerprint: String,
    pub algorithm: String,
    pub comment: String,
    pub public_key: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum InstallPhase {
    PreparePages,
    Build,
    Transfer,
    Validate,
    Commit,
    Inspect,
}

impl InstallPhase {
    pub fn label(self) -> &'static str {
        match self {
            InstallPhase::PreparePages => "Prepare pages",
            InstallPhase::Build => "Build bundle",
            InstallPhase::Transfer => "Transfer bundle",
            InstallPhase::Validate => "Validate on target",
            InstallPhase::Commit => "Commit install",
            InstallPhase::Inspect => "Inspect result",
        }
    }

    pub fn is_commit_or_later(self) -> bool {
        matches!(self, InstallPhase::Commit | InstallPhase::Inspect)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct BackupInfo {
    pub format: String,
    pub entries: usize,
    pub original_bytes: u64,
    pub ciphertext_bytes: u64,
    pub archive_sha256: String,
    pub source_digest: String,
    pub created_unix: u64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeployVerification {
    pub version: String,
    pub stock_md5: String,
    pub stock_sha256: String,
    pub files_verified: usize,
    pub service_links_ok: bool,
    pub root_readonly: bool,
    pub data_preserved: bool,
    pub boot_id_before: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct PostRestartVerification {
    pub boot_id_after: String,
    pub new_boot: bool,
    pub expected_version: String,
    pub observed_version: Option<String>,
    pub overlay_mounted: bool,
    pub daemon_healthy: bool,
    pub guard_healthy: bool,
    pub rescue_watcher_healthy: bool,
    pub rescue_status_clean: bool,
    pub rescue_status: String,
    pub state_snapshot_valid: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FinalOutcome {
    Verified,
    PendingUserCheck,
    NeedsRecovery,
}

impl FinalOutcome {
    pub fn title(self) -> &'static str {
        match self {
            FinalOutcome::Verified => "Installed and verified",
            FinalOutcome::PendingUserCheck => "Pending your on-screen check",
            FinalOutcome::NeedsRecovery => "Needs recovery",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ReceiptPhase {
    AwaitingRestart,
    Reconnecting,
    AwaitingUserCheck,
    Verified,
    NeedsRecovery,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Receipt {
    pub format_version: u32,
    pub app_version: String,
    pub target_pin: String,
    pub run_id: String,
    pub release_digest: String,
    /// Release-approved stock page digest, never the stock content itself.
    pub stock_sha256: String,
    /// Digest of the six preserved data paths before mutation (reinstall only).
    pub state_digest: Option<String>,
    /// Digest of the installed file inventory after commit.
    pub install_digest: Option<String>,
    pub expected_version: String,
    pub firmware: String,
    pub mode: InstallMode,
    pub boot_id_before: String,
    pub phase: ReceiptPhase,
    pub created_unix: u64,
    pub updated_unix: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RetryClass {
    /// Safe to retry after a fresh check, no mutation happened.
    FreshCheckRequired,
    /// Requires user input or a different credential.
    UserAction,
    /// Target needs manual recovery; never auto retry.
    RecoveryRequired,
    /// No retry; e.g. blocked by policy.
    Permanent,
}

impl RetryClass {
    pub fn label(self) -> &'static str {
        match self {
            RetryClass::FreshCheckRequired => "Retry after a fresh check",
            RetryClass::UserAction => "Needs your input",
            RetryClass::RecoveryRequired => "Manual recovery required",
            RetryClass::Permanent => "Not retryable",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkerError {
    pub code: String,
    pub message: String,
    pub retry: RetryClass,
    pub mutation_started: bool,
}

impl WorkerError {
    pub fn new(code: &str, message: impl Into<String>, retry: RetryClass) -> Self {
        Self {
            code: code.to_string(),
            message: message.into(),
            retry,
            mutation_started: false,
        }
    }

    pub fn mutation(mut self) -> Self {
        self.mutation_started = true;
        self
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct SafeEvent {
    pub seq: u64,
    pub elapsed_ms: u64,
    pub phase: String,
    pub kind: String,
    pub code: Option<String>,
    pub detail: Option<String>,
    pub bytes_done: Option<u64>,
    pub bytes_total: Option<u64>,
}

/// One entry in the bounded in-memory operation log. Construct via the
/// allowlisted helpers so raw output, credentials and paths cannot leak.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct LogEntry {
    pub seq: u64,
    pub elapsed_ms: u64,
    pub phase: String,
    pub kind: String,
    pub code: Option<String>,
    pub detail: Option<String>,
}

impl LogEntry {
    pub fn phase(seq: u64, elapsed_ms: u64, phase: impl Into<String>) -> Self {
        Self {
            seq,
            elapsed_ms,
            phase: phase.into(),
            kind: "phase".into(),
            code: None,
            detail: None,
        }
    }

    pub fn error(
        seq: u64,
        elapsed_ms: u64,
        phase: impl Into<String>,
        code: impl Into<String>,
    ) -> Self {
        Self {
            seq,
            elapsed_ms,
            phase: phase.into(),
            kind: "error".into(),
            code: Some(code.into()),
            detail: None,
        }
    }

    pub fn info(
        seq: u64,
        elapsed_ms: u64,
        phase: impl Into<String>,
        detail: impl Into<String>,
    ) -> Self {
        Self {
            seq,
            elapsed_ms,
            phase: phase.into(),
            kind: "info".into(),
            code: None,
            detail: Some(sanitize_token(&detail.into(), 160)),
        }
    }
}

/// Sanitize an untrusted short label: drop control/bidi characters, collapse
/// whitespace, bound the length.
pub fn sanitize_token(input: &str, max_chars: usize) -> String {
    let mut out = String::new();
    let mut last_space = false;
    for ch in input.chars() {
        if out.chars().count() >= max_chars {
            break;
        }
        if ch.is_control()
            || matches!(ch, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}' | '\u{200e}' | '\u{200f}')
        {
            continue;
        }
        if ch.is_whitespace() {
            if !last_space && !out.is_empty() {
                out.push(' ');
                last_space = true;
            }
        } else {
            out.push(ch);
            last_space = false;
        }
    }
    out.trim().to_string()
}

impl fmt::Display for Step {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.label())
    }
}
