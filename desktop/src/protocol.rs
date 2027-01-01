//! Private, versioned framed pipe used between the Rust worker and the bundled
//! Python helper. Frames are bounded; unknown protocol versions are rejected.

use serde::{Deserialize, Serialize};
use std::io::{self, Read, Write};

pub const MAGIC: &[u8; 6] = b"NACTHP";
pub const PROTOCOL_VERSION: u16 = 1;
/// Hard upper bound for a single helper frame (JSON only; bundles are passed
/// by private file path, never through this pipe).
pub const MAX_FRAME_BYTES: usize = 1024 * 1024;
/// Bound for helper-to-worker error text.
pub const MAX_ERROR_CHARS: usize = 400;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Frame {
    pub v: u16,
    pub id: u64,
    pub payload: serde_json::Value,
}

#[derive(Debug)]
pub enum ProtocolError {
    Io(io::Error),
    BadMagic,
    UnsupportedVersion(u16),
    TooLarge(usize),
    InvalidJson(String),
    VersionMismatch { expected: u16, got: u16 },
    IdMismatch { expected: u64, got: u64 },
}

impl std::fmt::Display for ProtocolError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ProtocolError::Io(e) => write!(f, "helper pipe I/O error: {e}"),
            ProtocolError::BadMagic => write!(f, "helper pipe framing error"),
            ProtocolError::UnsupportedVersion(v) => {
                write!(f, "unsupported helper protocol version {v}")
            }
            ProtocolError::TooLarge(n) => write!(f, "helper frame too large ({n} bytes)"),
            ProtocolError::InvalidJson(e) => write!(f, "invalid helper frame JSON: {e}"),
            ProtocolError::VersionMismatch { expected, got } => {
                write!(f, "helper frame version mismatch ({got}, expected {expected})")
            }
            ProtocolError::IdMismatch { expected, got } => {
                write!(f, "helper frame id mismatch ({got}, expected {expected})")
            }
        }
    }
}

impl From<io::Error> for ProtocolError {
    fn from(value: io::Error) -> Self {
        ProtocolError::Io(value)
    }
}

impl Frame {
    pub fn new(id: u64, payload: serde_json::Value) -> Self {
        Self {
            v: PROTOCOL_VERSION,
            id,
            payload,
        }
    }
}

pub fn write_frame<W: Write>(writer: &mut W, frame: &Frame) -> Result<(), ProtocolError> {
    if frame.v != PROTOCOL_VERSION {
        return Err(ProtocolError::VersionMismatch {
            expected: PROTOCOL_VERSION,
            got: frame.v,
        });
    }
    let body = serde_json::to_vec(frame).map_err(|e| ProtocolError::InvalidJson(e.to_string()))?;
    if body.len() > MAX_FRAME_BYTES {
        return Err(ProtocolError::TooLarge(body.len()));
    }
    writer.write_all(MAGIC)?;
    writer.write_all(&PROTOCOL_VERSION.to_be_bytes())?;
    writer.write_all(&(body.len() as u32).to_be_bytes())?;
    writer.write_all(&body)?;
    writer.flush()?;
    Ok(())
}

pub fn read_frame<R: Read>(reader: &mut R) -> Result<Frame, ProtocolError> {
    let mut header = [0u8; 12];
    reader.read_exact(&mut header)?;
    if &header[..6] != MAGIC {
        return Err(ProtocolError::BadMagic);
    }
    let version = u16::from_be_bytes([header[6], header[7]]);
    if version != PROTOCOL_VERSION {
        return Err(ProtocolError::UnsupportedVersion(version));
    }
    let len = u32::from_be_bytes([header[8], header[9], header[10], header[11]]) as usize;
    if len > MAX_FRAME_BYTES {
        return Err(ProtocolError::TooLarge(len));
    }
    let mut body = vec![0u8; len];
    reader.read_exact(&mut body)?;
    let frame: Frame =
        serde_json::from_slice(&body).map_err(|e| ProtocolError::InvalidJson(e.to_string()))?;
    if frame.v != PROTOCOL_VERSION {
        return Err(ProtocolError::VersionMismatch {
            expected: PROTOCOL_VERSION,
            got: frame.v,
        });
    }
    Ok(frame)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn round_trip_frame() {
        let mut buf = Vec::new();
        let frame = Frame::new(7, serde_json::json!({"op": "ping"}));
        write_frame(&mut buf, &frame).unwrap();
        let decoded = read_frame(&mut Cursor::new(buf)).unwrap();
        assert_eq!(decoded, frame);
    }

    #[test]
    fn rejects_unknown_protocol_version() {
        let mut buf = Vec::new();
        let frame = Frame::new(1, serde_json::json!({}));
        write_frame(&mut buf, &frame).unwrap();
        buf[7] = 2;
        assert!(matches!(
            read_frame(&mut Cursor::new(buf)),
            Err(ProtocolError::UnsupportedVersion(2))
        ));
    }

    #[test]
    fn rejects_inner_version_mismatch() {
        let body = br#"{"v":9,"id":1,"payload":{}}"#;
        let mut buf = Vec::new();
        buf.extend_from_slice(MAGIC);
        buf.extend_from_slice(&PROTOCOL_VERSION.to_be_bytes());
        buf.extend_from_slice(&(body.len() as u32).to_be_bytes());
        buf.extend_from_slice(body);
        assert!(matches!(
            read_frame(&mut Cursor::new(buf)),
            Err(ProtocolError::VersionMismatch { got: 9, .. })
        ));
    }

    #[test]
    fn rejects_oversized_frame_and_bad_magic() {
        let mut header = Vec::new();
        header.extend_from_slice(MAGIC);
        header.extend_from_slice(&PROTOCOL_VERSION.to_be_bytes());
        header.extend_from_slice(&((MAX_FRAME_BYTES + 1) as u32).to_be_bytes());
        assert!(matches!(
            read_frame(&mut Cursor::new(header)),
            Err(ProtocolError::TooLarge(_))
        ));
        let mut bad = vec![0u8; 12];
        bad[6] = 0;
        bad[7] = 1;
        assert!(matches!(
            read_frame(&mut Cursor::new(bad)),
            Err(ProtocolError::BadMagic)
        ));
    }
}
