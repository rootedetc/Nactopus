//! Bounded, allowlisted diagnostics and local report export.
//!
//! Remote output is untrusted. Only fixed key/value facts produced by the
//! helper's allowlisted parser are represented here; raw stdout/stderr,
//! credentials, keys, VIN, addresses, identifiers, private paths, source
//! tokens and stock content are never carried into reports.

use crate::model::{CheckResult, FinalOutcome, LogEntry, SafeEvent, sanitize_token};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

pub const MAX_REPORT_EVENTS: usize = 200;
pub const MAX_DIAG_FACTS: usize = 64;

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct DiagnosticsSummary {
    pub captured_unix: u64,
    /// Safe fixed facts such as `unit.nactopusd=active` or `rescue.overlay-disabled=no`.
    pub facts: BTreeMap<String, String>,
    pub notes: Vec<String>,
}

impl DiagnosticsSummary {
    pub fn sanitize(mut self) -> Self {
        let mut facts = BTreeMap::new();
        for (key, value) in std::mem::take(&mut self.facts).into_iter().take(MAX_DIAG_FACTS) {
            let key_clean = sanitize_token(&key, 64)
                .chars()
                .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'))
                .collect::<String>();
            if key_clean.is_empty() {
                continue;
            }
            facts.insert(key_clean, sanitize_token(&value, 160));
        }
        self.facts = facts;
        self.notes = self
            .notes
            .into_iter()
            .take(16)
            .map(|n| sanitize_token(&n, 200))
            .filter(|n| !n.is_empty())
            .collect();
        self
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ReportCheck {
    pub id: String,
    pub title: String,
    pub status: String,
    pub observed: String,
    pub expected: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Report {
    pub format: String,
    pub app_version: String,
    pub generated_unix: u64,
    pub outcome: String,
    pub step: String,
    pub target_pin: Option<String>,
    pub host_key_algorithm: Option<String>,
    pub release_version: String,
    pub release_digest: Option<String>,
    pub release_signed: bool,
    pub firmware: String,
    pub mode: Option<String>,
    pub checks: Vec<ReportCheck>,
    pub backup: Option<ReportBackup>,
    pub verification: Vec<String>,
    pub events: Vec<LogEntry>,
    pub diagnostics: Option<DiagnosticsSummary>,
    pub recovery_required: bool,
    pub user_confirmation: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ReportBackup {
    pub format: String,
    pub entries: usize,
    pub original_bytes: u64,
    pub ciphertext_bytes: u64,
    pub archive_sha256: String,
    pub source_digest: String,
    pub created_unix: u64,
    pub verified: bool,
}

pub fn now_unix() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

pub fn report_checks(checks: &[CheckResult]) -> Vec<ReportCheck> {
    checks
        .iter()
        .map(|c| ReportCheck {
            id: sanitize_token(&c.id, 64),
            title: sanitize_token(&c.title, 120),
            status: c.status.label().to_string(),
            observed: sanitize_token(&c.observed, 160),
            expected: sanitize_token(&c.expected, 160),
        })
        .collect()
}

impl Report {
    pub fn to_pretty_json(&self) -> String {
        serde_json::to_string_pretty(self).unwrap_or_else(|_| "{}".to_string())
    }

    pub fn summary_text(&self) -> String {
        let mut out = String::new();
        out.push_str("Nactopus Installer report\n");
        out.push_str(&format!("Version: {}\n", self.app_version));
        out.push_str(&format!("Outcome: {}\n", self.outcome));
        out.push_str(&format!("Step: {}\n", self.step));
        if let Some(pin) = &self.target_pin {
            out.push_str(&format!("Target host key pin: {pin}\n"));
        }
        if let Some(algo) = &self.host_key_algorithm {
            out.push_str(&format!("Host key algorithm: {algo}\n"));
        }
        out.push_str(&format!(
            "Release: {} ({}), firmware {}\n",
            self.release_version,
            if self.release_signed { "signed" } else { "unsigned" },
            self.firmware
        ));
        if let Some(mode) = &self.mode {
            out.push_str(&format!("Mode: {mode}\n"));
        }
        if let Some(backup) = &self.backup {
            out.push_str(&format!(
                "Backup: {} entries, {} original bytes, {} ciphertext bytes, verified={}, sha256={}\n",
                backup.entries, backup.original_bytes, backup.ciphertext_bytes, backup.verified, backup.archive_sha256
            ));
        }
        for v in &self.verification {
            out.push_str(&format!("Verification: {v}\n"));
        }
        if !self.checks.is_empty() {
            out.push_str("Checks:\n");
            for c in &self.checks {
                out.push_str(&format!("- {}: {} (observed: {}; expected: {})\n", c.title, c.status, c.observed, c.expected));
            }
        }
        if !self.events.is_empty() {
            out.push_str("Operation log:\n");
            for e in &self.events {
                out.push_str(&format!("- {}ms {} {}{}\n", e.elapsed_ms, e.phase, e.kind, e.code.as_ref().map(|c| format!(" [{c}]")).unwrap_or_default()));
            }
        }
        if let Some(diag) = &self.diagnostics {
            if !diag.facts.is_empty() {
                out.push_str("Diagnostics:\n");
                for (k, v) in &diag.facts {
                    out.push_str(&format!("- {k}: {v}\n"));
                }
            }
        }
        out
    }
}

/// Write a report to an explicit local path, never overwriting silently.
pub fn export_report(path: &Path, contents: &str) -> Result<(), String> {
    if contents.len() > 2 * 1024 * 1024 {
        return Err("report_too_large".into());
    }
    if path.as_os_str().is_empty() {
        return Err("report_path_empty".into());
    }
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent).map_err(|e| format!("report_io_error: {e}"))?;
        }
    }
    let mut options = OpenOptions::new();
    options.create_new(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options
        .open(path)
        .map_err(|e| format!("report_io_error: {e}"))?;
    file.write_all(contents.as_bytes())
        .map_err(|e| format!("report_io_error: {e}"))?;
    file.sync_all()
        .map_err(|e| format!("report_io_error: {e}"))?;
    Ok(())
}

/// Convert a controller installation event into a LogEntry without ever
/// copying free-form remote text.
pub fn log_entry_from_safe_event(seq: u64, event: &SafeEvent) -> LogEntry {
    let code = event.code.as_ref().map(|c| sanitize_token(c, 48));
    let detail = event.detail.as_ref().map(|d| sanitize_token(d, 120));
    LogEntry {
        seq,
        elapsed_ms: event.elapsed_ms,
        phase: sanitize_token(&event.phase, 32),
        kind: sanitize_token(&event.kind, 32),
        code,
        detail,
    }
}

pub fn outcome_label(outcome: Option<FinalOutcome>) -> Option<String> {
    outcome.map(|o| o.title().to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sanitizes_control_characters_and_bidi() {
        let summary = DiagnosticsSummary {
            captured_unix: 1,
            facts: BTreeMap::from([
                ("unit.nactopusd".into(), "active\u{202e}evil\n".into()),
                ("bad key\n".into(), "value".into()),
            ]),
            notes: vec!["line\u{0007}one\t two".into(), "   ".into()],
        }
        .sanitize();
        assert_eq!(summary.facts.get("unit.nactopusd").unwrap(), "activeevil");
        assert!(!summary.facts.contains_key("bad key\n"));
        assert_eq!(summary.notes, vec!["lineone two".to_string()]);
    }

    #[test]
    fn report_export_refuses_overwrite() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("report.txt");
        export_report(&path, "hello").unwrap();
        assert!(export_report(&path, "again").is_err());
        assert_eq!(fs::read_to_string(path).unwrap(), "hello");
    }
}
