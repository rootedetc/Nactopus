//! Launches and talks to the bundled Python 3.10+ helper over the private,
//! versioned framed pipe.

use crate::protocol::{Frame, PROTOCOL_VERSION, ProtocolError, read_frame, write_frame};
use serde_json::{Value, json};
use std::ffi::OsString;
use std::io::{BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};

#[derive(Clone, Debug)]
pub struct HelperError {
    pub code: String,
    pub message: String,
    pub retryable: bool,
}

impl HelperError {
    pub fn new(code: &str, message: impl Into<String>, retryable: bool) -> Self {
        Self {
            code: code.to_string(),
            message: message.into(),
            retryable,
        }
    }
}

impl std::fmt::Display for HelperError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}: {}", self.code, self.message)
    }
}

impl std::error::Error for HelperError {}

pub struct HelperClient {
    child: Option<Child>,
    stdin: Option<ChildStdin>,
    stdout: Option<BufReader<ChildStdout>>,
    next_id: u64,
    launch: Result<LaunchSpec, HelperError>,
}

#[derive(Clone, Debug)]
struct LaunchSpec {
    program: OsString,
    prefix_args: Vec<OsString>,
    repo_root: PathBuf,
    policy: PathBuf,
}

fn exe_dir() -> Option<PathBuf> {
    std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(|d| d.to_path_buf()))
}

fn default_python_command() -> &'static str {
    if cfg!(windows) {
        "python"
    } else {
        "python3"
    }
}

fn candidate_repo_roots() -> Vec<PathBuf> {
    let mut out = vec![];
    if let Ok(value) = std::env::var("NACTOPUS_REPO_ROOT") {
        if !value.trim().is_empty() {
            out.push(PathBuf::from(value));
        }
    }
    if let Some(dir) = exe_dir() {
        out.push(dir.join("nactopus-repo"));
        out.push(dir.join("../Resources/nactopus"));
        out.push(dir.join("../lib/nactopus/repo"));
        out.push(dir.join("Resources/nactopus"));
        out.push(dir.join("../repo"));
    }
    out.push(Path::new(env!("CARGO_MANIFEST_DIR")).join(".."));
    out
}

fn resolve_launch() -> Result<LaunchSpec, HelperError> {
    let repo_root = candidate_repo_roots()
        .into_iter()
        .find(|root| root.join("tools/deploy.py").is_file())
        .ok_or_else(|| {
            HelperError::new(
                "helper_repo_missing",
                "The bundled Nactopus release files could not be found.",
                false,
            )
        })?;
    let repo_root = repo_root
        .canonicalize()
        .unwrap_or(repo_root);
    let policy = match std::env::var("NACTOPUS_RELEASE_POLICY") {
        Ok(v) if !v.trim().is_empty() => PathBuf::from(v),
        _ => {
            let desktop = repo_root.join("desktop/release/release-policy.json");
            if desktop.is_file() {
                desktop
            } else {
                exe_dir()
                    .map(|d| d.join("../Resources/release-policy.json"))
                    .unwrap_or_else(|| desktop.clone())
            }
        }
    };
    if let Ok(helper) = std::env::var("NACTOPUS_HELPER") {
        if !helper.trim().is_empty() {
            let path = PathBuf::from(&helper);
            if helper.ends_with(".py") {
                let python = std::env::var("NACTOPUS_PYTHON")
                    .unwrap_or_else(|_| default_python_command().into());
                return Ok(LaunchSpec {
                    program: python.into(),
                    prefix_args: vec![path.into_os_string()],
                    repo_root,
                    policy,
                });
            }
            return Ok(LaunchSpec {
                program: path.into_os_string(),
                prefix_args: vec![],
                repo_root,
                policy,
            });
        }
    }
    let exe_name = if cfg!(windows) {
        "nactopus-helper.exe"
    } else {
        "nactopus-helper"
    };
    let mut bundled_candidates = vec![];
    if let Some(dir) = exe_dir() {
        bundled_candidates.push(dir.join(exe_name));
        bundled_candidates.push(dir.join("../Resources/helper").join(exe_name));
        bundled_candidates.push(dir.join("../lib/nactopus").join(exe_name));
        bundled_candidates.push(dir.join("Resources/helper").join(exe_name));
    }
    for candidate in bundled_candidates {
        if candidate.is_file() {
            return Ok(LaunchSpec {
                program: candidate.into_os_string(),
                prefix_args: vec![],
                repo_root,
                policy,
            });
        }
    }
    let script = repo_root.join("desktop/helper/nactopus_helper.py");
    if script.is_file() {
        let python = std::env::var("NACTOPUS_PYTHON")
            .unwrap_or_else(|_| default_python_command().into());
        return Ok(LaunchSpec {
            program: python.into(),
            prefix_args: vec![script.into_os_string()],
            repo_root,
            policy,
        });
    }
    Err(HelperError::new(
        "helper_missing",
        "The Nactopus helper is missing from this installation.",
        false,
    ))
}

impl HelperClient {
    pub fn new() -> Self {
        Self {
            child: None,
            stdin: None,
            stdout: None,
            next_id: 1,
            launch: resolve_launch(),
        }
    }

    pub fn repo_root(&self) -> Option<&Path> {
        self.launch.as_ref().ok().map(|l| l.repo_root.as_path())
    }

    fn ensure_started(&mut self) -> Result<(), HelperError> {
        if self.child.is_some() {
            return Ok(());
        }
        let launch = self.launch.clone()?;
        let mut command = Command::new(&launch.program);
        command.args(&launch.prefix_args);
        command.arg("--repo-root").arg(&launch.repo_root);
        command.arg("--policy").arg(&launch.policy);
        command.stdin(Stdio::piped());
        command.stdout(Stdio::piped());
        command.stderr(Stdio::null());
        let mut child = command.spawn().map_err(|_| {
            HelperError::new(
                "helper_spawn_failed",
                "Could not start the Nactopus helper process.",
                true,
            )
        })?;
        let stdin = child.stdin.take().ok_or_else(|| {
            HelperError::new("helper_spawn_failed", "Helper stdin is unavailable.", true)
        })?;
        let stdout = child.stdout.take().ok_or_else(|| {
            HelperError::new("helper_spawn_failed", "Helper stdout is unavailable.", true)
        })?;
        self.child = Some(child);
        self.stdin = Some(stdin);
        self.stdout = Some(BufReader::new(stdout));
        Ok(())
    }

    pub fn kill(&mut self) {
        self.stdin.take();
        self.stdout.take();
        if let Some(mut child) = self.child.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }

    /// Send one request and wait for its matching response. Any protocol or
    /// I/O problem resets the helper process so the next request starts clean.
    pub fn request(&mut self, payload: Value) -> Result<Value, HelperError> {
        let result = self.request_inner(payload);
        if result.is_err() {
            self.kill();
        }
        result
    }

    fn request_inner(&mut self, payload: Value) -> Result<Value, HelperError> {
        self.ensure_started()?;
        let id = self.next_id;
        self.next_id += 1;
        let frame = Frame::new(id, payload);
        {
            let stdin = self.stdin.as_mut().ok_or_else(|| {
                HelperError::new("helper_protocol_error", "Helper stdin closed.", true)
            })?;
            write_frame(stdin, &frame).map_err(protocol_error)?;
        }
        let stdout = self.stdout.as_mut().ok_or_else(|| {
            HelperError::new("helper_protocol_error", "Helper stdout closed.", true)
        })?;
        let response = read_frame(stdout).map_err(protocol_error)?;
        if response.id != id {
            return Err(HelperError::new(
                "helper_protocol_error",
                "Helper response did not match the request.",
                true,
            ));
        }
        if response.v != PROTOCOL_VERSION {
            return Err(HelperError::new(
                "helper_protocol_error",
                "Helper response version mismatch.",
                true,
            ));
        }
        let object = response.payload.as_object().ok_or_else(|| {
            HelperError::new("helper_protocol_error", "Helper response is invalid.", true)
        })?;
        match object.get("ok").and_then(|v| v.as_bool()) {
            Some(true) => Ok(response.payload),
            Some(false) => {
                let err = object.get("error").and_then(|v| v.as_object());
                let code = err
                    .and_then(|e| e.get("code"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("helper_error");
                let message = err
                    .and_then(|e| e.get("message"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("The helper operation failed.");
                let retryable = err
                    .and_then(|e| e.get("retryable"))
                    .and_then(|v| v.as_bool())
                    .unwrap_or(false);
                Err(HelperError::new(
                    &sanitize_code(code),
                    sanitize_message(message),
                    retryable,
                ))
            }
            None => Err(HelperError::new(
                "helper_protocol_error",
                "Helper response is missing its status.",
                true,
            )),
        }
    }

    pub fn ping(&mut self) -> Result<Value, HelperError> {
        self.request(json!({"op": "ping"}))
    }

    pub fn shutdown(&mut self) {
        let _ = self.request(json!({"op": "shutdown"}));
        self.kill();
    }
}

impl Default for HelperClient {
    fn default() -> Self {
        Self::new()
    }
}

impl Drop for HelperClient {
    fn drop(&mut self) {
        self.kill();
    }
}

fn protocol_error(err: ProtocolError) -> HelperError {
    let code = match &err {
        ProtocolError::UnsupportedVersion(_) | ProtocolError::VersionMismatch { .. } => {
            "helper_protocol_version"
        }
        ProtocolError::TooLarge(_) => "helper_protocol_too_large",
        ProtocolError::BadMagic | ProtocolError::InvalidJson(_) | ProtocolError::IdMismatch { .. } => {
            "helper_protocol_error"
        }
        ProtocolError::Io(_) => "helper_process_failed",
    };
    HelperError::new(code, err.to_string(), true)
}

fn sanitize_code(code: &str) -> String {
    let clean: String = code
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '_')
        .take(48)
        .collect();
    if clean.is_empty() {
        "helper_error".into()
    } else {
        clean
    }
}

fn sanitize_message(message: &str) -> String {
    let clean: String = message
        .chars()
        .filter(|c| !c.is_control())
        .take(300)
        .collect();
    if clean.is_empty() {
        "The helper operation failed.".into()
    } else {
        clean
    }
}

#[allow(dead_code)]
fn _write_unused(_: &mut impl Write) {}
