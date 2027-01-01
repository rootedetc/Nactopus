//! Host key fingerprints and per-endpoint pin storage.
//!
//! Pins live in a private application store (mode 0600 on Unix). A changed
//! key is never silently accepted: the only way to update a pin is an explicit
//! `replace: true` call after independent re-verification.

use crate::endpoint::Endpoint;
use crate::model::HostKey;
use base64::Engine;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub const KNOWN_HOSTS_FORMAT: &str = "nactopus-known-hosts-v1";

#[derive(Clone, Debug)]
pub enum PinError {
    Changed { pinned: HostKey, presented: HostKey },
    InvalidKey(String),
    Io(String),
    Corrupt(String),
}

impl PinError {
    pub fn code(&self) -> &'static str {
        match self {
            PinError::Changed { .. } => "host_key_changed",
            PinError::InvalidKey(_) => "host_key_invalid",
            PinError::Io(_) => "pin_store_io_error",
            PinError::Corrupt(_) => "pin_store_corrupt",
        }
    }
}

impl std::fmt::Display for PinError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PinError::Changed { .. } => write!(
                f,
                "The NAC presented a different host key than the one pinned for this address."
            ),
            PinError::InvalidKey(m) => write!(f, "Invalid host key: {m}"),
            PinError::Io(m) => write!(f, "Could not access the pin store: {m}"),
            PinError::Corrupt(m) => write!(f, "The pin store is corrupted: {m}"),
        }
    }
}

/// Compute the OpenSSH SHA-256 fingerprint of a public key line.
/// Returns `(key_algorithm, "SHA256:...")`.
pub fn fingerprint_from_openssh(public_key: &str) -> Result<(String, String), PinError> {
    let mut fields = public_key.split_whitespace();
    let algo = fields
        .next()
        .ok_or_else(|| PinError::InvalidKey("missing algorithm".into()))?;
    let blob_b64 = fields
        .next()
        .ok_or_else(|| PinError::InvalidKey("missing key blob".into()))?;
    if algo.len() > 64
        || !algo
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '@' | '.' | '_'))
    {
        return Err(PinError::InvalidKey("invalid algorithm name".into()));
    }
    let blob = base64::engine::general_purpose::STANDARD
        .decode(blob_b64)
        .map_err(|_| PinError::InvalidKey("invalid base64 key blob".into()))?;
    if blob.is_empty() || blob.len() > 16 * 1024 {
        return Err(PinError::InvalidKey("invalid key blob size".into()));
    }
    let digest = Sha256::digest(&blob);
    let fp = base64::engine::general_purpose::STANDARD_NO_PAD.encode(digest);
    Ok((algo.to_string(), format!("SHA256:{fp}")))
}

/// Recompute and check a HostKey's fingerprint against its public key.
pub fn validate_host_key(key: &HostKey) -> Result<(), PinError> {
    if key.algorithm.is_empty()
        || key.algorithm.len() > 64
        || !key
            .algorithm
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '@' | '.' | '_'))
    {
        return Err(PinError::InvalidKey("invalid negotiated algorithm".into()));
    }
    let (_, fp) = fingerprint_from_openssh(&key.public_key)?;
    if fp != key.fingerprint {
        return Err(PinError::InvalidKey("fingerprint does not match key".into()));
    }
    if !key.fingerprint.starts_with("SHA256:") || key.fingerprint.len() > 128 {
        return Err(PinError::InvalidKey("invalid fingerprint format".into()));
    }
    Ok(())
}

#[derive(Clone, Debug, Serialize, Deserialize)]
struct PinnedRecord {
    algorithm: String,
    fingerprint: String,
    public_key: String,
    pinned_unix: u64,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct KnownHostsFile {
    format: String,
    hosts: BTreeMap<String, PinnedRecord>,
}

pub struct PinStore {
    path: PathBuf,
    hosts: BTreeMap<String, PinnedRecord>,
}

impl PinStore {
    pub fn load(path: PathBuf) -> Result<Self, PinError> {
        if !path.exists() {
            return Ok(Self {
                path,
                hosts: BTreeMap::new(),
            });
        }
        let data = fs::read(&path).map_err(|e| PinError::Io(e.to_string()))?;
        let file: KnownHostsFile =
            serde_json::from_slice(&data).map_err(|e| PinError::Corrupt(e.to_string()))?;
        if file.format != KNOWN_HOSTS_FORMAT {
            return Err(PinError::Corrupt("unsupported pin store format".into()));
        }
        Ok(Self {
            path,
            hosts: file.hosts,
        })
    }

    pub fn load_or_empty(path: PathBuf) -> Self {
        Self::load(path.clone()).unwrap_or_else(|_| Self {
            path,
            hosts: BTreeMap::new(),
        })
    }

    pub fn lookup(&self, endpoint: &Endpoint) -> Option<HostKey> {
        self.hosts.get(&endpoint.key()).map(|r| HostKey {
            algorithm: r.algorithm.clone(),
            fingerprint: r.fingerprint.clone(),
            public_key: r.public_key.clone(),
        })
    }

    pub fn pin(
        &mut self,
        endpoint: &Endpoint,
        key: &HostKey,
        replace: bool,
    ) -> Result<(), PinError> {
        validate_host_key(key)?;
        let entry_key = endpoint.key();
        if let Some(existing) = self.hosts.get(&entry_key) {
            let existing_key = HostKey {
                algorithm: existing.algorithm.clone(),
                fingerprint: existing.fingerprint.clone(),
                public_key: existing.public_key.clone(),
            };
            if existing_key.fingerprint != key.fingerprint
                || existing_key.public_key != key.public_key
            {
                if !replace {
                    return Err(PinError::Changed {
                        pinned: existing_key,
                        presented: key.clone(),
                    });
                }
            }
        }
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        self.hosts.insert(
            entry_key,
            PinnedRecord {
                algorithm: key.algorithm.clone(),
                fingerprint: key.fingerprint.clone(),
                public_key: key.public_key.clone(),
                pinned_unix: now,
            },
        );
        self.save()
    }

    pub fn endpoints(&self) -> Vec<String> {
        self.hosts.keys().cloned().collect()
    }

    fn save(&self) -> Result<(), PinError> {
        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent).map_err(|e| PinError::Io(e.to_string()))?;
        }
        let file = KnownHostsFile {
            format: KNOWN_HOSTS_FORMAT.to_string(),
            hosts: self.hosts.clone(),
        };
        let body = serde_json::to_vec_pretty(&file).map_err(|e| PinError::Io(e.to_string()))?;
        let tmp = self.path.with_extension(format!("tmp{}", std::process::id()));
        {
            let mut options = OpenOptions::new();
            options.create(true).truncate(true).write(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options.mode(0o600);
            }
            let mut out = options.open(&tmp).map_err(|e| PinError::Io(e.to_string()))?;
            out.write_all(&body).map_err(|e| PinError::Io(e.to_string()))?;
            out.sync_all().map_err(|e| PinError::Io(e.to_string()))?;
        }
        fs::rename(&tmp, &self.path).map_err(|e| PinError::Io(e.to_string()))?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&self.path, fs::Permissions::from_mode(0o600));
        }
        Ok(())
    }
}

/// Private application data directory. Overridable only through the
/// `NACTOPUS_DESKTOP_DATA_DIR` environment variable for packaging/tests.
pub fn data_dir() -> PathBuf {
    if let Ok(value) = std::env::var("NACTOPUS_DESKTOP_DATA_DIR") {
        if !value.trim().is_empty() {
            return PathBuf::from(value);
        }
    }
    if let Some(dirs) = directories::ProjectDirs::from("design", "Nactopus", "NactopusInstaller") {
        return dirs.data_dir().to_path_buf();
    }
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."));
    home.join(".local/share/nactopus-installer")
}

pub fn pin_store_path() -> PathBuf {
    data_dir().join("known_hosts.json")
}

pub fn receipt_path() -> PathBuf {
    data_dir().join("receipt.json")
}

pub fn report_dir() -> PathBuf {
    data_dir().join("reports")
}

pub fn path_file_name(path: &Path) -> String {
    path.file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("file")
        .to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::endpoint::parse_endpoint;

    const SAMPLE_KEY: &str = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl test@fixture";

    #[test]
    fn fingerprint_is_sha256_of_key_blob() {
        let (algo, fp) = fingerprint_from_openssh(SAMPLE_KEY).unwrap();
        assert_eq!(algo, "ssh-ed25519");
        assert!(fp.starts_with("SHA256:"));
        assert_eq!(fp.len(), 7 + 43);
        let key = HostKey {
            algorithm: "ssh-ed25519".into(),
            fingerprint: fp,
            public_key: SAMPLE_KEY.into(),
        };
        validate_host_key(&key).unwrap();
        let mut bad = key.clone();
        bad.fingerprint = "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA".into();
        assert!(validate_host_key(&bad).is_err());
    }

    #[test]
    fn pin_store_refuses_silent_replacement() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("known_hosts.json");
        let mut store = PinStore::load(path.clone()).unwrap();
        let endpoint = parse_endpoint("192.168.4.2", "22").unwrap();
        let (_, fp) = fingerprint_from_openssh(SAMPLE_KEY).unwrap();
        let key = HostKey {
            algorithm: "ssh-ed25519".into(),
            fingerprint: fp,
            public_key: SAMPLE_KEY.into(),
        };
        store.pin(&endpoint, &key, false).unwrap();
        let reloaded = PinStore::load(path).unwrap();
        assert_eq!(reloaded.lookup(&endpoint).unwrap(), key);
        assert!(store.pin(&endpoint, &key, false).is_ok());
        // Invalid changed key is rejected even before replacement; craft a
        // valid-fingerprint but different key to test the pin policy.
        let other_blob = base64::engine::general_purpose::STANDARD.decode(
            "AAAAC3NzaC1lZDI1NTE5AAAAIBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
        ).unwrap();
        let other_fp = format!(
            "SHA256:{}",
            base64::engine::general_purpose::STANDARD_NO_PAD.encode(Sha256::digest(&other_blob))
        );
        let changed = HostKey {
            algorithm: "ssh-ed25519".into(),
            fingerprint: other_fp,
            public_key: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB changed".into(),
        };
        assert!(matches!(
            store.pin(&endpoint, &changed, false),
            Err(PinError::Changed { .. })
        ));
        store.pin(&endpoint, &changed, true).unwrap();
        assert_eq!(store.lookup(&endpoint).unwrap().fingerprint, changed.fingerprint);
    }
}
