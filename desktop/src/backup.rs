//! Encrypted, verified off-device backup for manager data (`etc/sources.json`,
//! `etc/keys`, `etc/nactopus.conf`, `packages`, `config`, `state`).
//!
//! Container format: `NACBACK1` magic + big-endian header length + UTF-8 JSON
//! header + XChaCha20-Poly1305 ciphertext. Argon2id derives the 256-bit key
//! from the user passphrase; the header is authenticated as AAD and lists
//! every entry, its size and SHA-256 so a reopened backup is verified end to
//! end before a reinstall can proceed.

use crate::model::{BackupInfo, MANAGED_PATHS};
use argon2::{Algorithm, Argon2, Params, Version};
use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{Key, XChaCha20Poly1305, XNonce};
use flate2::read::GzDecoder;
use flate2::write::GzEncoder;
use flate2::Compression;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};
use zeroize::Zeroize;

pub const BACKUP_MAGIC: &[u8; 8] = b"NACBACK1";
pub const BACKUP_FORMAT: &str = "nactopus-backup-v1";
const MAX_HEADER_BYTES: usize = 2 * 1024 * 1024;
const MAX_BACKUP_PLAIN_BYTES: u64 = 64 * 1024 * 1024;
const MAX_CIPHERTEXT_BYTES: u64 = 96 * 1024 * 1024;
const MAX_ENTRIES: usize = 20_000;
const MIN_PASSPHRASE_CHARS: usize = 8;

const ARGON_M_COST: u32 = 19_456;
const ARGON_T_COST: u32 = 2;
const ARGON_P_COST: u32 = 1;

#[derive(Clone, Debug, Serialize, Deserialize)]
struct KdfParams {
    algorithm: String,
    m_cost_kib: u32,
    t_cost: u32,
    p_cost: u32,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct BackupEntry {
    path: String,
    kind: String,
    size: u64,
    sha256: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
struct BackupHeader {
    format: String,
    kdf: KdfParams,
    salt_b64: String,
    nonce_b64: String,
    entries: Vec<BackupEntry>,
    original_bytes: u64,
    compressed_bytes: u64,
    source_digest: String,
    created_unix: u64,
}

#[derive(Debug)]
pub enum BackupError {
    PassphraseTooShort,
    UnsafeEntry(String),
    TooLarge,
    InvalidContainer,
    Crypto,
    WrongPassphraseOrCorrupt,
    Mismatch(String),
    Io(String),
}

impl BackupError {
    pub fn code(&self) -> &'static str {
        match self {
            BackupError::PassphraseTooShort => "backup_passphrase_too_short",
            BackupError::UnsafeEntry(_) => "backup_unsafe_entry",
            BackupError::TooLarge => "backup_too_large",
            BackupError::InvalidContainer => "backup_invalid_container",
            BackupError::Crypto => "backup_crypto_failed",
            BackupError::WrongPassphraseOrCorrupt => "backup_decrypt_failed",
            BackupError::Mismatch(_) => "backup_verify_mismatch",
            BackupError::Io(_) => "backup_io_error",
        }
    }
}

impl std::fmt::Display for BackupError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            BackupError::PassphraseTooShort => {
                write!(f, "Use a backup passphrase of at least 8 characters.")
            }
            BackupError::UnsafeEntry(p) => write!(f, "Unsafe backup entry: {p}"),
            BackupError::TooLarge => write!(f, "Backup data exceeds the allowed size."),
            BackupError::InvalidContainer => write!(f, "Not a valid Nactopus backup file."),
            BackupError::Crypto => write!(f, "Backup encryption failed."),
            BackupError::WrongPassphraseOrCorrupt => {
                write!(f, "The backup passphrase is wrong or the backup is corrupted.")
            }
            BackupError::Mismatch(m) => write!(f, "Backup verification failed: {m}"),
            BackupError::Io(e) => write!(f, "Backup file I/O failed: {e}"),
        }
    }
}

impl From<std::io::Error> for BackupError {
    fn from(value: std::io::Error) -> Self {
        BackupError::Io(value.to_string())
    }
}

pub fn managed_path_allowed(path: &str) -> bool {
    let path = path.trim_start_matches("./").trim_end_matches('/');
    MANAGED_PATHS.iter().any(|allowed| {
        if path == *allowed {
            return true;
        }
        let prefix = format!("{allowed}/");
        path.starts_with(&prefix)
    })
}

fn normalize_entry_path(path: &Path) -> Result<String, BackupError> {
    let raw = path.to_string_lossy().replace('\\', "/");
    let mut parts = Vec::new();
    for part in raw.split('/') {
        match part {
            "" | "." => {}
            ".." => return Err(BackupError::UnsafeEntry(raw)),
            other => parts.push(other),
        }
    }
    if parts.is_empty() {
        return Err(BackupError::UnsafeEntry(raw));
    }
    let joined = parts.join("/");
    if joined.starts_with('/') || !managed_path_allowed(&joined) {
        return Err(BackupError::UnsafeEntry(joined));
    }
    Ok(joined)
}

/// Validate and inventory a remote tar stream. Only regular files and
/// directories below the six managed paths are accepted; links and special
/// files abort the backup.
pub fn inspect_tar(tar_bytes: &[u8]) -> Result<(Vec<BackupEntry>, Vec<u8>), BackupError> {
    if tar_bytes.len() as u64 > MAX_BACKUP_PLAIN_BYTES {
        return Err(BackupError::TooLarge);
    }
    let mut archive = tar::Archive::new(std::io::Cursor::new(tar_bytes));
    let mut entries = Vec::new();
    let mut paths = BTreeMap::new();
    let mut total = 0u64;
    for entry in archive.entries().map_err(|_| BackupError::InvalidContainer)? {
        let mut entry = entry.map_err(|_| BackupError::InvalidContainer)?;
        let entry_type = entry.header().entry_type();
        let raw_path = entry
            .path()
            .map_err(|_| BackupError::InvalidContainer)?
            .to_path_buf();
        let path = normalize_entry_path(&raw_path)?;
        if entry_type.is_symlink()
            || entry_type.is_hard_link()
            || entry_type.is_block_special()
            || entry_type.is_character_special()
            || entry_type.is_fifo()
        {
            return Err(BackupError::UnsafeEntry(path));
        }
        let kind = if entry_type.is_dir() {
            "dir"
        } else if entry_type.is_file() {
            "file"
        } else {
            return Err(BackupError::UnsafeEntry(path));
        };
        if paths.contains_key(&path) {
            return Err(BackupError::UnsafeEntry(path));
        }
        let mut data = Vec::new();
        if kind == "file" {
            let declared = entry.header().size().unwrap_or(0);
            if declared > MAX_BACKUP_PLAIN_BYTES || total + declared > MAX_BACKUP_PLAIN_BYTES {
                return Err(BackupError::TooLarge);
            }
            entry
                .read_to_end(&mut data)
                .map_err(|_| BackupError::InvalidContainer)?;
            if data.len() as u64 != declared {
                return Err(BackupError::InvalidContainer);
            }
            total += declared;
        }
        let size = data.len() as u64;
        let sha256 = hex::encode(Sha256::digest(&data));
        paths.insert(path.clone(), data);
        if entries.len() >= MAX_ENTRIES {
            return Err(BackupError::TooLarge);
        }
        entries.push(BackupEntry {
            path,
            kind: kind.to_string(),
            size,
            sha256,
        });
    }
    // Canonical tar containing only validated entries (paths and bytes).
    let mut clean = Vec::new();
    {
        let mut builder = tar::Builder::new(&mut clean);
        builder.mode(tar::HeaderMode::Deterministic);
        for entry in &entries {
            let data = &paths[&entry.path];
            let mut header = tar::Header::new_gnu();
            header.set_size(data.len() as u64);
            header.set_mode(if entry.kind == "dir" { 0o755 } else { 0o600 });
            header.set_mtime(0);
            header.set_uid(0);
            header.set_gid(0);
            if entry.kind == "dir" {
                header.set_entry_type(tar::EntryType::Directory);
                builder
                    .append_data(&mut header, format!("{}/", entry.path), std::io::empty())
                    .map_err(|_| BackupError::InvalidContainer)?;
            } else {
                header.set_entry_type(tar::EntryType::Regular);
                builder
                    .append_data(&mut header, &entry.path, data.as_slice())
                    .map_err(|_| BackupError::InvalidContainer)?;
            }
        }
        builder.finish().map_err(|_| BackupError::InvalidContainer)?;
    }
    Ok((entries, clean))
}


/// Compute the same digest the target inspect script computes over the six
/// managed paths: SHA-256 of `path<TAB>sha256<newline>` lines sorted by path,
/// regular files only.
pub fn managed_digest_from_entries(entries: &[BackupEntry]) -> String {
    let mut files: Vec<&BackupEntry> = entries.iter().filter(|e| e.kind == "file").collect();
    files.sort_by(|a, b| a.path.as_bytes().cmp(b.path.as_bytes()));
    let mut hasher = Sha256::new();
    for entry in files {
        hasher.update(entry.path.as_bytes());
        hasher.update(b"\t");
        hasher.update(entry.sha256.as_bytes());
        hasher.update(b"\n");
    }
    hex::encode(hasher.finalize())
}

pub fn managed_digest_from_tar(tar_bytes: &[u8]) -> Result<String, BackupError> {
    let (entries, _) = inspect_tar(tar_bytes)?;
    Ok(managed_digest_from_entries(&entries))
}

fn now_unix() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn random_bytes(len: usize) -> Result<Vec<u8>, BackupError> {
    let mut out = vec![0u8; len];
    getrandom::fill(&mut out).map_err(|_| BackupError::Crypto)?;
    Ok(out)
}

fn derive_key(passphrase: &str, salt: &[u8], params: &KdfParams) -> Result<[u8; 32], BackupError> {
    let p = Params::new(params.m_cost_kib, params.t_cost, params.p_cost, Some(32))
        .map_err(|_| BackupError::InvalidContainer)?;
    let argon = Argon2::new(Algorithm::Argon2id, Version::V0x13, p);
    let mut key = [0u8; 32];
    argon
        .hash_password_into(passphrase.as_bytes(), salt, &mut key)
        .map_err(|_| BackupError::Crypto)?;
    Ok(key)
}

/// Encrypt a validated backup tar stream and write it atomically with 0600
/// permissions on Unix. Returns verified metadata.
pub fn seal_backup(
    tar_bytes: &[u8],
    passphrase: &str,
    source_digest: &str,
    destination: &Path,
) -> Result<BackupInfo, BackupError> {
    if passphrase.chars().count() < MIN_PASSPHRASE_CHARS {
        return Err(BackupError::PassphraseTooShort);
    }
    if source_digest.is_empty()
        || !source_digest
            .chars()
            .all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase())
        || source_digest.len() != 64
    {
        return Err(BackupError::InvalidContainer);
    }
    let (entries, clean_tar) = inspect_tar(tar_bytes)?;
    let original_bytes: u64 = entries.iter().map(|e| e.size).sum();
    let mut gz = GzEncoder::new(Vec::new(), Compression::default());
    gz.write_all(&clean_tar)?;
    let compressed = gz.finish()?;
    let salt = random_bytes(16)?;
    let nonce = random_bytes(24)?;
    let params = KdfParams {
        algorithm: "argon2id".into(),
        m_cost_kib: ARGON_M_COST,
        t_cost: ARGON_T_COST,
        p_cost: ARGON_P_COST,
    };
    let mut key = derive_key(passphrase, &salt, &params)?;
    let header = BackupHeader {
        format: BACKUP_FORMAT.into(),
        kdf: params,
        salt_b64: base64::Engine::encode(&base64::engine::general_purpose::STANDARD, &salt),
        nonce_b64: base64::Engine::encode(&base64::engine::general_purpose::STANDARD, &nonce),
        entries: entries.clone(),
        original_bytes,
        compressed_bytes: compressed.len() as u64,
        source_digest: source_digest.to_string(),
        created_unix: now_unix(),
    };
    let header_bytes = serde_json::to_vec(&header).map_err(|_| BackupError::Crypto)?;
    if header_bytes.len() > MAX_HEADER_BYTES {
        return Err(BackupError::TooLarge);
    }
    let cipher_key = <&Key>::try_from(key.as_slice()).map_err(|_| BackupError::Crypto)?;
    let cipher = XChaCha20Poly1305::new(cipher_key);
    let xnonce = <&XNonce>::try_from(nonce.as_slice()).map_err(|_| BackupError::Crypto)?;
    let ciphertext = cipher
        .encrypt(
            xnonce,
            Payload {
                msg: &compressed,
                aad: &header_bytes,
            },
        )
        .map_err(|_| BackupError::Crypto)?;
    key.zeroize();
    let mut out = Vec::new();
    out.extend_from_slice(BACKUP_MAGIC);
    out.extend_from_slice(&(header_bytes.len() as u32).to_be_bytes());
    out.extend_from_slice(&header_bytes);
    out.extend_from_slice(&ciphertext);
    let archive_sha256 = hex::encode(Sha256::digest(&out));
    if let Some(parent) = destination.parent() {
        fs::create_dir_all(parent)?;
    }
    let tmp = destination.with_file_name(format!(
        ".{}.tmp{}",
        destination
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("nactopus-backup"),
        std::process::id()
    ));
    {
        let mut options = OpenOptions::new();
        options.create_new(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&tmp)?;
        file.write_all(&out)?;
        file.sync_all()?;
    }
    if destination.exists() {
        let _ = fs::remove_file(&tmp);
        return Err(BackupError::Io("destination already exists".into()));
    }
    fs::rename(&tmp, destination)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(destination, fs::Permissions::from_mode(0o600));
    }
    let info = BackupInfo {
        format: BACKUP_FORMAT.into(),
        entries: entries.len(),
        original_bytes,
        ciphertext_bytes: out.len() as u64,
        archive_sha256,
        source_digest: source_digest.to_string(),
        created_unix: header.created_unix,
    };
    // Reopen and verify every entry before reporting success.
    verify_backup(destination, passphrase, Some(&info))?;
    Ok(info)
}

/// Reopen, decrypt and verify a backup, checking every entry hash.
pub fn verify_backup(
    path: &Path,
    passphrase: &str,
    expected: Option<&BackupInfo>,
) -> Result<BackupInfo, BackupError> {
    let mut file = fs::File::open(path)?;
    let file_len = file.metadata()?.len();
    if file_len > MAX_CIPHERTEXT_BYTES {
        return Err(BackupError::TooLarge);
    }
    let mut raw = Vec::with_capacity(file_len as usize);
    file.read_to_end(&mut raw)?;
    if raw.len() < 12 || &raw[..8] != BACKUP_MAGIC {
        return Err(BackupError::InvalidContainer);
    }
    let header_len = u32::from_be_bytes([raw[8], raw[9], raw[10], raw[11]]) as usize;
    if header_len == 0 || header_len > MAX_HEADER_BYTES || 12 + header_len > raw.len() {
        return Err(BackupError::InvalidContainer);
    }
    let header_bytes = &raw[12..12 + header_len];
    let ciphertext = &raw[12 + header_len..];
    let header: BackupHeader =
        serde_json::from_slice(header_bytes).map_err(|_| BackupError::InvalidContainer)?;
    if header.format != BACKUP_FORMAT || header.kdf.algorithm != "argon2id" {
        return Err(BackupError::InvalidContainer);
    }
    if header.kdf.m_cost_kib == 0
        || header.kdf.m_cost_kib > 1_048_576
        || header.kdf.t_cost == 0
        || header.kdf.t_cost > 16
        || header.kdf.p_cost == 0
        || header.kdf.p_cost > 4
    {
        return Err(BackupError::InvalidContainer);
    }
    let salt = base64::Engine::decode(
        &base64::engine::general_purpose::STANDARD,
        &header.salt_b64,
    )
    .map_err(|_| BackupError::InvalidContainer)?;
    let nonce = base64::Engine::decode(
        &base64::engine::general_purpose::STANDARD,
        &header.nonce_b64,
    )
    .map_err(|_| BackupError::InvalidContainer)?;
    if salt.len() != 16 || nonce.len() != 24 {
        return Err(BackupError::InvalidContainer);
    }
    let mut key = derive_key(passphrase, &salt, &header.kdf)?;
    let cipher_key = <&Key>::try_from(key.as_slice()).map_err(|_| BackupError::Crypto)?;
    let cipher = XChaCha20Poly1305::new(cipher_key);
    let xnonce = <&XNonce>::try_from(nonce.as_slice()).map_err(|_| BackupError::InvalidContainer)?;
    let plain = cipher
        .decrypt(
            xnonce,
            Payload {
                msg: ciphertext,
                aad: header_bytes,
            },
        )
        .map_err(|_| BackupError::WrongPassphraseOrCorrupt)?;
    key.zeroize();
    let mut decoder = GzDecoder::new(plain.as_slice());
    let mut tar_bytes = Vec::new();
    decoder
        .by_ref()
        .take(MAX_BACKUP_PLAIN_BYTES + 1)
        .read_to_end(&mut tar_bytes)
        .map_err(|_| BackupError::WrongPassphraseOrCorrupt)?;
    if tar_bytes.len() as u64 > MAX_BACKUP_PLAIN_BYTES {
        return Err(BackupError::TooLarge);
    }
    let (entries, _) = inspect_tar(&tar_bytes)?;
    if entries.len() != header.entries.len() {
        return Err(BackupError::Mismatch("entry count changed".into()));
    }
    for (got, want) in entries.iter().zip(header.entries.iter()) {
        if got.path != want.path
            || got.kind != want.kind
            || got.size != want.size
            || got.sha256 != want.sha256
        {
            return Err(BackupError::Mismatch(format!(
                "entry {} does not match the verified manifest",
                want.path
            )));
        }
    }
    let original_bytes: u64 = entries.iter().map(|e| e.size).sum();
    let archive_sha256 = hex::encode(Sha256::digest(&raw));
    let info = BackupInfo {
        format: BACKUP_FORMAT.into(),
        entries: entries.len(),
        original_bytes,
        ciphertext_bytes: raw.len() as u64,
        archive_sha256,
        source_digest: header.source_digest,
        created_unix: header.created_unix,
    };
    if let Some(expected) = expected {
        if expected.archive_sha256 != info.archive_sha256
            || expected.entries != info.entries
            || expected.original_bytes != info.original_bytes
            || expected.source_digest != info.source_digest
        {
            return Err(BackupError::Mismatch("backup metadata changed".into()));
        }
    }
    Ok(info)
}

pub const PREINSTALL_SNAPSHOT_FORMAT: &str = "nactopus-preinstall-snapshot-v1";
pub const STOCK_QML_FILENAME: &str = "INTERNET_0006SkinLogic.qml";
pub const STOCK_QML_SHA256_FILENAME: &str = "INTERNET_0006SkinLogic.qml.sha256";
pub const SNAPSHOT_METADATA_FILENAME: &str = "metadata.json";
pub const UNINSTALL_SCRIPT_FILENAME: &str = "uninstall.sh";

pub const NACTOPUS_SYSTEMD_UNITS: [&str; 5] = [
    "/etc/systemd/system/nactopusd.service",
    "/etc/systemd/system/nactopus-guard.service",
    "/etc/systemd/system/nactopus-overlay.service",
    "/etc/systemd/system/nactopus-rescue-watch.service",
    "/etc/systemd/system/nactopus-rescue.service",
];

const UNINSTALL_SCRIPT_BYTES: &[u8] = include_bytes!("../../system/uninstall.sh");

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct PreInstallSnapshotMeta {
    pub format: String,
    pub target: String,
    pub firmware: Option<String>,
    pub created_unix: u64,
    pub nactopus_version: String,
    pub stock_file: String,
    pub stock_sha256: String,
    pub systemd_units: Vec<String>,
}

/// Sanitize a target address into a safe folder-name component.
pub fn snapshot_target_tag(target: &str) -> String {
    let mut tag = String::new();
    let mut last_dash = true;
    for ch in target.chars() {
        if ch.is_ascii_alphanumeric() {
            tag.push(ch.to_ascii_lowercase());
            last_dash = false;
        } else if !last_dash {
            tag.push('-');
            last_dash = true;
        }
    }
    let tag = tag.trim_end_matches('-').to_string();
    if tag.is_empty() { "nac".into() } else { tag }
}

fn write_private_file(path: &Path, bytes: &[u8], executable: bool) -> Result<(), BackupError> {
    let mut options = OpenOptions::new();
    options.create_new(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(if executable { 0o700 } else { 0o600 });
    }
    #[cfg(not(unix))]
    let _ = executable;
    let mut file = options.open(path)?;
    file.write_all(bytes)?;
    file.sync_all()?;
    Ok(())
}

/// Write a lightweight pre-install snapshot atomically to `snapshot_dir` with
/// mode 0700 on Unix. Never overwrites an existing snapshot directory.
pub fn write_preinstall_snapshot(
    snapshot_dir: &Path,
    target: &str,
    firmware: Option<&str>,
    nactopus_version: &str,
    stock_qml: &[u8],
) -> Result<PreInstallSnapshotMeta, BackupError> {
    if snapshot_dir.exists() {
        return Err(BackupError::Io("snapshot directory already exists".into()));
    }
    let parent = snapshot_dir
        .parent()
        .ok_or_else(|| BackupError::Io("snapshot directory has no parent".into()))?;
    fs::create_dir_all(parent)?;
    let dir_name = snapshot_dir
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("preinstall");
    let tmp_dir = parent.join(format!(".{dir_name}.tmp.{}", std::process::id()));
    if tmp_dir.exists() {
        let _ = fs::remove_dir_all(&tmp_dir);
    }
    fs::create_dir(&tmp_dir)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&tmp_dir, fs::Permissions::from_mode(0o700));
    }

    let stock_sha256 = hex::encode(Sha256::digest(stock_qml));
    let meta = PreInstallSnapshotMeta {
        format: PREINSTALL_SNAPSHOT_FORMAT.into(),
        target: target.to_string(),
        firmware: firmware.map(str::to_string),
        created_unix: now_unix(),
        nactopus_version: nactopus_version.to_string(),
        stock_file: STOCK_QML_FILENAME.into(),
        stock_sha256: stock_sha256.clone(),
        systemd_units: NACTOPUS_SYSTEMD_UNITS
            .iter()
            .map(|u| (*u).to_string())
            .collect(),
    };

    let write_all_files = || -> Result<(), BackupError> {
        write_private_file(&tmp_dir.join(STOCK_QML_FILENAME), stock_qml, false)?;
        let sha_line = format!("{stock_sha256}  {STOCK_QML_FILENAME}\n");
        write_private_file(
            &tmp_dir.join(STOCK_QML_SHA256_FILENAME),
            sha_line.as_bytes(),
            false,
        )?;
        let meta_json = serde_json::to_vec_pretty(&meta)
            .map_err(|e| BackupError::Io(format!("metadata serialize failed: {e}")))?;
        write_private_file(&tmp_dir.join(SNAPSHOT_METADATA_FILENAME), &meta_json, false)?;
        write_private_file(
            &tmp_dir.join(UNINSTALL_SCRIPT_FILENAME),
            UNINSTALL_SCRIPT_BYTES,
            true,
        )?;
        Ok(())
    };

    if let Err(err) = write_all_files() {
        let _ = fs::remove_dir_all(&tmp_dir);
        return Err(err);
    }
    if snapshot_dir.exists() {
        let _ = fs::remove_dir_all(&tmp_dir);
        return Err(BackupError::Io("snapshot directory already exists".into()));
    }
    if let Err(err) = fs::rename(&tmp_dir, snapshot_dir) {
        let _ = fs::remove_dir_all(&tmp_dir);
        return Err(BackupError::from(err));
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(snapshot_dir, fs::Permissions::from_mode(0o700));
    }
    Ok(meta)
}

/// Save a pre-install snapshot under `base_dir/preinstall-<target_tag>-<unix_ts>`.
pub fn save_preinstall_snapshot(
    base_dir: &Path,
    target: &str,
    firmware: Option<&str>,
    nactopus_version: &str,
    stock_qml: &[u8],
) -> Result<(PathBuf, PreInstallSnapshotMeta), BackupError> {
    let tag = snapshot_target_tag(target);
    let snapshot_dir = base_dir.join(format!("preinstall-{tag}-{}", now_unix()));
    let meta = write_preinstall_snapshot(
        &snapshot_dir,
        target,
        firmware,
        nactopus_version,
        stock_qml,
    )?;
    Ok((snapshot_dir, meta))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_tar() -> Vec<u8> {
        let mut builder = tar::Builder::new(Vec::new());
        for (name, data) in [
            ("etc/sources.json", b"{\"sources\":[]}\n".as_slice()),
            ("etc/keys/demo.pub", b"ssh-ed25519 AAAA demo\n".as_slice()),
            ("config/settings.json", b"{}\n".as_slice()),
        ] {
            let mut header = tar::Header::new_gnu();
            header.set_size(data.len() as u64);
            header.set_mode(0o600);
            header.set_entry_type(tar::EntryType::Regular);
            builder.append_data(&mut header, name, data).unwrap();
        }
        builder.into_inner().unwrap()
    }

    #[test]
    fn seal_and_verify_round_trip_without_exposing_plaintext() {
        let dir = tempfile::tempdir().unwrap();
        let dest = dir.path().join("backup.nacback");
        let digest = "a".repeat(64);
        let info = seal_backup(&sample_tar(), "correct horse battery", &digest, &dest).unwrap();
        assert_eq!(info.entries, 3);
        assert!(info.ciphertext_bytes > 0);
        let raw = fs::read(&dest).unwrap();
        assert!(!raw.windows(16).any(|w| w == b"ssh-ed25519 AAAA"));
        let verified = verify_backup(&dest, "correct horse battery", Some(&info)).unwrap();
        assert_eq!(verified, info);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(fs::metadata(&dest).unwrap().permissions().mode() & 0o777, 0o600);
        }
    }

    #[test]
    fn rejects_wrong_passphrase_tampering_and_short_passphrase() {
        let dir = tempfile::tempdir().unwrap();
        let dest = dir.path().join("backup.nacback");
        let digest = "b".repeat(64);
        assert!(matches!(
            seal_backup(&sample_tar(), "short", &digest, &dest),
            Err(BackupError::PassphraseTooShort)
        ));
        seal_backup(&sample_tar(), "correct horse battery", &digest, &dest).unwrap();
        assert!(matches!(
            verify_backup(&dest, "wrong passphrase", None),
            Err(BackupError::WrongPassphraseOrCorrupt)
        ));
        let mut raw = fs::read(&dest).unwrap();
        let last = raw.len() - 1;
        raw[last] ^= 0x01;
        let tampered = dir.path().join("tampered.nacback");
        fs::write(&tampered, raw).unwrap();
        assert!(matches!(
            verify_backup(&tampered, "correct horse battery", None),
            Err(BackupError::WrongPassphraseOrCorrupt)
        ));
    }

    #[test]
    fn rejects_symlink_and_paths_outside_managed_set() {
        let mut builder = tar::Builder::new(Vec::new());
        let mut header = tar::Header::new_gnu();
        header.set_entry_type(tar::EntryType::Symlink);
        header.set_size(0);
        header.set_mode(0o777);
        builder
            .append_link(&mut header, "config/escape", "/etc/shadow")
            .unwrap();
        let tar = builder.into_inner().unwrap();
        assert!(matches!(
            inspect_tar(&tar),
            Err(BackupError::UnsafeEntry(_))
        ));
        assert!(!managed_path_allowed("etc"));
        assert!(!managed_path_allowed("../state"));
        assert!(managed_path_allowed("etc/keys/source.pub"));
        assert!(managed_path_allowed("packages"));
    }

    #[test]
    fn rejects_existing_destination() {
        let dir = tempfile::tempdir().unwrap();
        let dest = dir.path().join("backup.nacback");
        fs::write(&dest, b"already here").unwrap();
        assert!(seal_backup(&sample_tar(), "correct horse battery", &"c".repeat(64), &dest).is_err());
    }

    #[test]
    fn preinstall_snapshot_writes_expected_files_and_refuses_overwrite() {
        let dir = tempfile::tempdir().unwrap();
        let snap_dir = dir.path().join("preinstall-192-168-4-2-1700000000");
        let stock = b"import QtQuick 2.0\nItem { id: root }\n";
        let expected_sha = hex::encode(Sha256::digest(stock));

        let meta = write_preinstall_snapshot(
            &snap_dir,
            "192.168.4.2:22",
            Some("44.07.33.32"),
            "0.1.0",
            stock,
        )
        .unwrap();

        assert_eq!(meta.format, PREINSTALL_SNAPSHOT_FORMAT);
        assert_eq!(meta.target, "192.168.4.2:22");
        assert_eq!(meta.firmware.as_deref(), Some("44.07.33.32"));
        assert_eq!(meta.nactopus_version, "0.1.0");
        assert_eq!(meta.stock_sha256, expected_sha);
        assert_eq!(meta.systemd_units.len(), NACTOPUS_SYSTEMD_UNITS.len());

        assert_eq!(fs::read(snap_dir.join(STOCK_QML_FILENAME)).unwrap(), stock);
        let sha_text = fs::read_to_string(snap_dir.join(STOCK_QML_SHA256_FILENAME)).unwrap();
        assert_eq!(sha_text, format!("{expected_sha}  {STOCK_QML_FILENAME}\n"));

        let parsed_meta: PreInstallSnapshotMeta =
            serde_json::from_slice(&fs::read(snap_dir.join(SNAPSHOT_METADATA_FILENAME)).unwrap())
                .unwrap();
        assert_eq!(parsed_meta, meta);

        let uninstall = fs::read(snap_dir.join(UNINSTALL_SCRIPT_FILENAME)).unwrap();
        assert!(uninstall.starts_with(b"#!/bin/sh"));

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                fs::metadata(&snap_dir).unwrap().permissions().mode() & 0o777,
                0o700
            );
        }

        // Refuses to overwrite an existing snapshot directory.
        assert!(write_preinstall_snapshot(
            &snap_dir,
            "192.168.4.2:22",
            Some("44.07.33.32"),
            "0.1.0",
            b"different",
        )
        .is_err());
        assert_eq!(fs::read(snap_dir.join(STOCK_QML_FILENAME)).unwrap(), stock);
    }
}
