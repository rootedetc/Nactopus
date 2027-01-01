//! Pinned-host-key SSH transport using russh.
//!
//! Two phases keep credentials away from an unverified server:
//! 1. `probe_host_key` completes key exchange with a handler that captures the
//!    presented host key and rejects it, so no authentication is attempted.
//! 2. After the user confirms/pins the key, `connect_verified` only accepts the
//!    exact pinned key and then authenticates with an explicit agent identity,
//!    key file or session-only password.

use crate::endpoint::{Endpoint, scope_id_for};
use crate::model::{AgentIdentity as ModelAgentIdentity, AuthChoice, HostKey, WorkerError};
use base64::Engine;
use russh::client::{self, Config, Handle, Handler};
use russh::keys::agent::client::AgentClient;
use russh::keys::{HashAlg, PrivateKeyWithHashAlg, PublicKeyOrCertificate, load_secret_key};
use russh::{ChannelMsg, Disconnect};
use std::net::{Ipv4Addr, Ipv6Addr, SocketAddr, SocketAddrV4, SocketAddrV6};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::net::TcpStream;
use zeroize::Zeroizing;

#[derive(Clone, Debug)]
pub struct SshError {
    pub code: String,
    pub message: String,
    pub retryable: bool,
}

impl SshError {
    pub fn new(code: &str, message: impl Into<String>, retryable: bool) -> Self {
        Self {
            code: code.to_string(),
            message: message.into(),
            retryable,
        }
    }
}

impl From<SshError> for WorkerError {
    fn from(value: SshError) -> Self {
        let retry = match value.code.as_str() {
            "connection_unavailable" | "no_route" | "ambiguous_route" => crate::model::RetryClass::FreshCheckRequired,
            "auth_rejected" | "agent_unavailable" | "agent_identity_missing" | "key_load_failed" | "wrong_service" | "insufficient_permissions" => crate::model::RetryClass::UserAction,
            "host_key_changed" => crate::model::RetryClass::UserAction,
            _ if value.retryable => crate::model::RetryClass::FreshCheckRequired,
            _ => crate::model::RetryClass::UserAction,
        };
        WorkerError {
            code: value.code,
            message: value.message,
            retry,
            mutation_started: false,
        }
    }
}

pub struct KeyHandler {
    expected: Option<HostKey>,
    probe_reject: bool,
    captured: Arc<Mutex<Option<HostKey>>>,
}

impl KeyHandler {
    fn new(expected: Option<HostKey>, probe_reject: bool, captured: Arc<Mutex<Option<HostKey>>>) -> Self {
        Self {
            expected,
            probe_reject,
            captured,
        }
    }
}

pub fn host_key_from_public_key(key: &russh::keys::PublicKey) -> Result<HostKey, SshError> {
    let openssh = key
        .to_openssh()
        .map_err(|_| SshError::new("host_key_invalid", "The NAC returned an invalid host key.", false))?;
    let mut fields = openssh.split_whitespace();
    let algorithm = fields.next().unwrap_or("unknown").to_string();
    let blob = fields.next().unwrap_or("");
    let public_key = format!("{algorithm} {blob}");
    let fingerprint = key.fingerprint(HashAlg::Sha256).to_string();
    let host_key = HostKey {
        algorithm,
        fingerprint,
        public_key,
    };
    crate::hostkey::validate_host_key(&host_key)
        .map_err(|_| SshError::new("host_key_invalid", "The NAC returned an invalid host key.", false))?;
    Ok(host_key)
}

impl Handler for KeyHandler {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        server_public_key: &PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        let public = server_public_key.public_key();
        let presented = match host_key_from_public_key(&public) {
            Ok(key) => key,
            Err(_) => return Ok(false),
        };
        if let Ok(mut captured) = self.captured.lock() {
            *captured = Some(presented.clone());
        }
        if self.probe_reject {
            return Ok(false);
        }
        match &self.expected {
            Some(expected) => Ok(expected.fingerprint == presented.fingerprint
                && expected.public_key == presented.public_key),
            None => Ok(false),
        }
    }
}

fn socket_addr_for(endpoint: &Endpoint) -> Result<SocketAddr, SshError> {
    if let Some(rest) = endpoint.host.strip_prefix('[') {
        let _ = rest;
        return Err(SshError::new("invalid_endpoint", "Use an unbracketed literal address.", false));
    }
    let (host_part, scope) = match endpoint.host.split_once('%') {
        Some((h, s)) => (h, Some(s)),
        None => (endpoint.host.as_str(), None),
    };
    if let Ok(ip4) = host_part.parse::<Ipv4Addr>() {
        if scope.is_some() {
            return Err(SshError::new("invalid_endpoint", "IPv4 address cannot carry a scope.", false));
        }
        return Ok(SocketAddr::V4(SocketAddrV4::new(ip4, endpoint.port)));
    }
    if let Ok(ip6) = host_part.parse::<Ipv6Addr>() {
        let scope_id = match scope {
            Some(name) => scope_id_for(name).ok_or_else(|| {
                SshError::new(
                    "no_route",
                    "The IPv6 interface scope does not exist on this computer.",
                    true,
                )
            })?,
            None => 0,
        };
        return Ok(SocketAddr::V6(SocketAddrV6::new(ip6, endpoint.port, 0, scope_id)));
    }
    Err(SshError::new(
        "invalid_endpoint",
        "Only literal private or link-local addresses are accepted.",
        false,
    ))
}

async fn open_tcp(endpoint: &Endpoint) -> Result<TcpStream, SshError> {
    let addr = socket_addr_for(endpoint)?;
    let stream = tokio::time::timeout(Duration::from_secs(10), TcpStream::connect(addr))
        .await
        .map_err(|_| {
            SshError::new(
                "connection_unavailable",
                "Connection timed out. Check the NAC network, power and address.",
                true,
            )
        })?
        .map_err(|err| {
            let detail = match err.kind() {
                std::io::ErrorKind::ConnectionRefused => "Connection refused",
                std::io::ErrorKind::HostUnreachable | std::io::ErrorKind::NetworkUnreachable => {
                    "No route to host"
                }
                std::io::ErrorKind::TimedOut => "Connection timed out",
                _ => "Connection unavailable",
            };
            SshError::new(
                "connection_unavailable",
                format!("{detail}. Check the NAC network, power and address."),
                true,
            )
        })?;
    let _ = stream.set_nodelay(true);
    Ok(stream)
}

fn ssh_config() -> Arc<Config> {
    let mut config = Config::default();
    config.inactivity_timeout = None;
    config.keepalive_interval = Some(Duration::from_secs(15));
    config.keepalive_max = 4;
    config.nodelay = true;
    Arc::new(config)
}

fn classify_handshake_error(err: russh::Error) -> SshError {
    match err {
        russh::Error::ConnectionTimeout | russh::Error::InactivityTimeout | russh::Error::KeepaliveTimeout => {
            SshError::new(
                "connection_unavailable",
                "The SSH connection timed out. Check the NAC network, power and address.",
                true,
            )
        }
        russh::Error::IO(io) => {
            let detail = match io.kind() {
                std::io::ErrorKind::ConnectionRefused => "Connection refused",
                std::io::ErrorKind::ConnectionReset | std::io::ErrorKind::UnexpectedEof => {
                    "The service closed the connection"
                }
                std::io::ErrorKind::TimedOut => "Connection timed out",
                _ => "Connection unavailable",
            };
            SshError::new(
                "connection_unavailable",
                format!("{detail}. Check the NAC network, power and address."),
                true,
            )
        }
        _ => SshError::new(
            "wrong_service",
            "The service at this address did not complete an SSH handshake. Check that this is the NAC SSH port.",
            false,
        ),
    }
}

/// Read the host key without authenticating. The handler rejects the key so
/// the server never sees an authentication attempt.
pub async fn probe_host_key(endpoint: &Endpoint) -> Result<HostKey, SshError> {
    let stream = open_tcp(endpoint).await?;
    let captured = Arc::new(Mutex::new(None));
    let handler = KeyHandler::new(None, true, captured.clone());
    let result = tokio::time::timeout(
        Duration::from_secs(15),
        client::connect_stream(ssh_config(), stream, handler),
    )
    .await;
    if let Some(key) = captured.lock().ok().and_then(|mut c| c.take()) {
        return Ok(key);
    }
    match result {
        Err(_) => Err(SshError::new(
            "connection_unavailable",
            "The SSH handshake timed out. Check the NAC network, power and address.",
            true,
        )),
        Ok(Ok(handle)) => {
            let _ = handle
                .disconnect(Disconnect::ByApplication, "probe complete", "en")
                .await;
            Err(SshError::new(
                "wrong_service",
                "The service did not present an SSH host key.",
                false,
            ))
        }
        Ok(Err(err)) => Err(classify_handshake_error(err)),
    }
}

fn agent_fingerprint(key: &russh::keys::PublicKey) -> String {
    key.fingerprint(HashAlg::Sha256).to_string()
}

fn sanitize_comment(comment: &str) -> String {
    comment
        .chars()
        .filter(|c| !c.is_control() && !matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}'))
        .take(80)
        .collect::<String>()
        .trim()
        .to_string()
}

fn convert_agent_identities(ids: Vec<russh::keys::agent::AgentIdentity>) -> Vec<ModelAgentIdentity> {
    let mut out = vec![];
    for id in ids {
        if let russh::keys::agent::AgentIdentity::PublicKey { key, comment } = id {
            let openssh = key.to_openssh().unwrap_or_default();
            let mut fields = openssh.split_whitespace();
            let algo = fields.next().unwrap_or("unknown").to_string();
            let blob = fields.next().unwrap_or("");
            out.push(ModelAgentIdentity {
                fingerprint: agent_fingerprint(&key),
                algorithm: algo.clone(),
                comment: sanitize_comment(&comment),
                public_key: format!("{algo} {blob}"),
            });
        }
    }
    out
}

pub async fn list_agent_identities() -> Result<Vec<ModelAgentIdentity>, SshError> {
    #[cfg(unix)]
    {
        let mut agent = AgentClient::connect_env().await.map_err(|_| {
            SshError::new(
                "agent_unavailable",
                "No SSH agent is available. Start ssh-agent and load a key, or choose a key file or session password.",
                false,
            )
        })?;
        let ids = agent.request_identities().await.map_err(|_| {
            SshError::new(
                "agent_unavailable",
                "The SSH agent did not return its identities.",
                false,
            )
        })?;
        Ok(convert_agent_identities(ids))
    }
    #[cfg(windows)]
    {
        let mut agent = AgentClient::connect_named_pipe(r"\\.\pipe\openssh-ssh-agent")
            .await
            .map_err(|_| {
                SshError::new(
                    "agent_unavailable",
                    "The OpenSSH Authentication Agent named pipe is unavailable. Start the ssh-agent service or choose a key file or session password.",
                    false,
                )
            })?;
        let ids = agent.request_identities().await.map_err(|_| {
            SshError::new(
                "agent_unavailable",
                "The SSH agent did not return its identities.",
                false,
            )
        })?;
        Ok(convert_agent_identities(ids))
    }
}

async fn authenticate_agent_client<S>(
    handle: &mut Handle<KeyHandler>,
    agent: &mut AgentClient<S>,
    identity_fingerprint: &str,
) -> Result<(), SshError>
where
    S: russh::keys::agent::client::AgentStream + Send + Unpin,
{
    let ids = agent.request_identities().await.map_err(|_| {
        SshError::new("agent_unavailable", "The SSH agent did not return its identities.", false)
    })?;
    let selected = ids.into_iter().find_map(|id| match id {
        russh::keys::agent::AgentIdentity::PublicKey { key, .. }
            if agent_fingerprint(&key) == identity_fingerprint =>
        {
            Some(key)
        }
        _ => None,
    });
    let key = selected.ok_or_else(|| {
        SshError::new(
            "agent_identity_missing",
            "The selected agent identity is no longer available. Refresh the agent identities and choose again.",
            false,
        )
    })?;
    let best = handle
        .best_supported_rsa_hash()
        .await
        .map_err(|_| SshError::new("auth_failed", "SSH authentication negotiation failed.", true))?
        .flatten();
    let result = handle
        .authenticate_publickey_with("root", key, best, agent)
        .await
        .map_err(|_| SshError::new("auth_failed", "SSH agent authentication failed.", true))?;
    if result.success() {
        Ok(())
    } else {
        Err(SshError::new(
            "auth_rejected",
            "The SSH agent identity was rejected. Choose another identity or credential.",
            false,
        ))
    }
}

async fn authenticate(
    handle: &mut Handle<KeyHandler>,
    auth: &AuthChoice,
    password: Option<&Zeroizing<String>>,
) -> Result<(), SshError> {
    match auth {
        AuthChoice::Password => {
            let secret = password.ok_or_else(|| {
                SshError::new("password_required", "Enter the SSH password for this session.", false)
            })?;
            if secret.is_empty() {
                return Err(SshError::new(
                    "password_required",
                    "Enter the SSH password for this session.",
                    false,
                ));
            }
            let result = handle
                .authenticate_password("root", secret.as_str())
                .await
                .map_err(|_| SshError::new("auth_failed", "SSH password authentication failed.", true))?;
            if result.success() {
                Ok(())
            } else {
                Err(SshError::new(
                    "auth_rejected",
                    "Authentication was rejected. Choose credentials and try again.",
                    false,
                ))
            }
        }
        AuthChoice::KeyFile { path } => {
            if path.trim().is_empty() || path.contains('\0') {
                return Err(SshError::new(
                    "key_load_failed",
                    "Choose a private key file.",
                    false,
                ));
            }
            let passphrase = password
                .map(|p| p.as_str())
                .filter(|p| !p.is_empty());
            let key = load_secret_key(path, passphrase).map_err(|_| {
                SshError::new(
                    "key_load_failed",
                    "Could not load the private key. Check the path and its passphrase, or use the SSH agent.",
                    false,
                )
            })?;
            let best = handle
                .best_supported_rsa_hash()
                .await
                .map_err(|_| SshError::new("auth_failed", "SSH authentication negotiation failed.", true))?
                .flatten();
            let with_hash = PrivateKeyWithHashAlg::new(Arc::new(key), best);
            let result = handle
                .authenticate_publickey("root", with_hash)
                .await
                .map_err(|_| SshError::new("auth_failed", "SSH public-key authentication failed.", true))?;
            if result.success() {
                Ok(())
            } else {
                Err(SshError::new(
                    "auth_rejected",
                    "The key was rejected for root SSH. Choose another credential or key.",
                    false,
                ))
            }
        }
        AuthChoice::Agent { identity } => {
            #[cfg(unix)]
            {
                let mut agent = AgentClient::connect_env().await.map_err(|_| {
                    SshError::new(
                        "agent_unavailable",
                        "No SSH agent is available. Start ssh-agent or choose another credential.",
                        false,
                    )
                })?;
                authenticate_agent_client(handle, &mut agent, identity).await
            }
            #[cfg(windows)]
            {
                let mut agent = AgentClient::connect_named_pipe(r"\\.\pipe\openssh-ssh-agent")
                    .await
                    .map_err(|_| {
                        SshError::new(
                            "agent_unavailable",
                            "The OpenSSH Authentication Agent named pipe is unavailable.",
                            false,
                        )
                    })?;
                authenticate_agent_client(handle, &mut agent, identity).await
            }
        }
    }
}

/// Connect with strict host key verification, then authenticate. Returns the
/// session handle and the accepted host key. The caller must close/disconnect
/// it when done.
pub async fn connect_verified(
    endpoint: &Endpoint,
    expected_pin: &HostKey,
    auth: &AuthChoice,
    password: Option<&Zeroizing<String>>,
) -> Result<(Handle<KeyHandler>, HostKey), SshError> {
    let stream = open_tcp(endpoint).await?;
    let captured = Arc::new(Mutex::new(None));
    let handler = KeyHandler::new(Some(expected_pin.clone()), false, captured.clone());
    let mut handle = match tokio::time::timeout(
        Duration::from_secs(15),
        client::connect_stream(ssh_config(), stream, handler),
    )
    .await
    {
        Err(_) => {
            return Err(SshError::new(
                "connection_unavailable",
                "The SSH handshake timed out. Check the NAC network, power and address.",
                true,
            ))
        }
        Ok(Ok(handle)) => handle,
        Ok(Err(err)) => {
            if matches!(err, russh::Error::UnknownKey) {
                if let Some(presented) = captured.lock().ok().and_then(|mut c| c.take()) {
                    if presented.fingerprint != expected_pin.fingerprint
                        || presented.public_key != expected_pin.public_key
                    {
                        return Err(SshError::new(
                            "host_key_changed",
                            "The NAC presented a different host key than the pinned one. Connection blocked.",
                            false,
                        ));
                    }
                }
            }
            return Err(classify_handshake_error(err));
        }
    };
    let accepted = captured
        .lock()
        .ok()
        .and_then(|mut c| c.take())
        .unwrap_or_else(|| expected_pin.clone());
    if accepted.fingerprint != expected_pin.fingerprint
        || accepted.public_key != expected_pin.public_key
    {
        let _ = handle
            .disconnect(Disconnect::ByApplication, "host key mismatch", "en")
            .await;
        return Err(SshError::new(
            "host_key_changed",
            "The NAC presented a different host key than the pinned one. Connection blocked.",
            false,
        ));
    }
    authenticate(&mut handle, auth, password).await?;
    Ok((handle, accepted))
}

pub struct ExecOutput {
    pub code: Option<u32>,
    pub stdout: Vec<u8>,
    pub stderr_bytes: usize,
}

/// Run a fixed command over an authenticated session. `command` always comes
/// from the helper's fixed templates or deploy.py helpers, never from UI
/// strings. Standard input is optional and bounded by the caller.
pub async fn exec(
    handle: &Handle<KeyHandler>,
    command: &str,
    input: Option<&[u8]>,
    max_stdout: usize,
    cancel: Option<&std::sync::atomic::AtomicBool>,
    timeout: Duration,
    mut on_progress: Option<&mut dyn FnMut(u64, u64)>,
) -> Result<ExecOutput, SshError> {
    let future = async {
        let mut channel = handle
            .channel_open_session()
            .await
            .map_err(|_| SshError::new("ssh_channel_failed", "Could not open an SSH session.", true))?;
        channel
            .exec(true, command.as_bytes().to_vec())
            .await
            .map_err(|_| SshError::new("ssh_exec_failed", "Could not start the remote operation.", true))?;
        if let Some(data) = input {
            let total = data.len() as u64;
            let mut done = 0u64;
            for chunk in data.chunks(32 * 1024) {
                if let Some(flag) = cancel {
                    if flag.load(std::sync::atomic::Ordering::SeqCst) {
                        let _ = channel.close().await;
                        return Err(SshError::new("cancelled", "Cancelled before any target change.", false));
                    }
                }
                if channel.data_bytes(chunk.to_vec()).await.is_err() {
                    break;
                }
                done += chunk.len() as u64;
                if let Some(cb) = on_progress.as_deref_mut() {
                    cb(done, total);
                }
            }
            let _ = channel.eof().await;
        }
        let mut stdout = Vec::new();
        let mut stderr_bytes = 0usize;
        let mut code = None;
        loop {
            let msg = match channel.wait().await {
                Some(m) => m,
                None => break,
            };
            match msg {
                ChannelMsg::Data { data } => {
                    if stdout.len() + data.len() > max_stdout {
                        return Err(SshError::new(
                            "remote_output_too_large",
                            "Remote output exceeded the allowed size.",
                            false,
                        ));
                    }
                    stdout.extend_from_slice(&data);
                }
                ChannelMsg::ExtendedData { data, .. } => {
                    stderr_bytes = stderr_bytes.saturating_add(data.len());
                }
                ChannelMsg::ExitStatus { exit_status } => code = Some(exit_status),
                ChannelMsg::ExitSignal { .. } => {
                    if code.is_none() {
                        code = Some(255);
                    }
                }
                ChannelMsg::Close => {}
                _ => {}
            }
        }
        Ok(ExecOutput {
            code,
            stdout,
            stderr_bytes,
        })
    };
    match tokio::time::timeout(timeout, future).await {
        Err(_) => Err(SshError::new(
            "operation_timeout",
            "The remote operation timed out.",
            true,
        )),
        Ok(result) => result,
    }
}

pub async fn close(handle: &Handle<KeyHandler>) {
    let _ = handle
        .disconnect(Disconnect::ByApplication, "closing", "en")
        .await;
}

/// Normalize a public key line for display tests and helper utilities.
pub fn normalize_public_key(line: &str) -> Option<String> {
    let mut fields = line.split_whitespace();
    let algo = fields.next()?;
    let blob = fields.next()?;
    let decoded = base64::engine::general_purpose::STANDARD.decode(blob).ok()?;
    if decoded.is_empty() {
        return None;
    }
    Some(format!("{algo} {blob}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl test@fixture";

    #[test]
    fn host_key_from_russh_public_key_matches_openssh_fingerprint() {
        let key = russh::keys::PublicKey::from_openssh(SAMPLE).unwrap();
        let host_key = host_key_from_public_key(&key).unwrap();
        let (_, fp) = crate::hostkey::fingerprint_from_openssh(SAMPLE).unwrap();
        assert_eq!(host_key.fingerprint, fp);
        assert_eq!(host_key.algorithm, "ssh-ed25519");
        assert!(host_key.public_key.starts_with("ssh-ed25519 "));
        assert!(!host_key.public_key.contains("test@fixture"));
    }

    #[test]
    fn socket_address_parsing_handles_ipv4_and_ula() {
        let ep4 = crate::endpoint::parse_endpoint("192.168.4.2", "22").unwrap();
        assert!(matches!(socket_addr_for(&ep4).unwrap(), SocketAddr::V4(_)));
        let ep6 = crate::endpoint::parse_endpoint("fd00::1", "2222").unwrap();
        assert!(matches!(socket_addr_for(&ep6).unwrap(), SocketAddr::V6(_)));
        let bad = Endpoint {
            host: "not-an-ip".into(),
            port: 22,
        };
        assert_eq!(socket_addr_for(&bad).unwrap_err().code, "invalid_endpoint");
    }

    #[test]
    fn public_key_normalization_rejects_garbage() {
        assert!(normalize_public_key(SAMPLE).is_some());
        assert!(normalize_public_key("ssh-ed25519 !!!").is_none());
        assert!(normalize_public_key("onlyonefield").is_none());
    }

    #[test]
    fn error_mapping_keeps_stable_codes() {
        let err: WorkerError = SshError::new("connection_unavailable", "x", true).into();
        assert_eq!(err.code, "connection_unavailable");
        assert_eq!(err.retry, crate::model::RetryClass::FreshCheckRequired);
        let err: WorkerError = SshError::new("auth_rejected", "x", false).into();
        assert_eq!(err.retry, crate::model::RetryClass::UserAction);
    }
}
