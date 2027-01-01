//! Literal endpoint validation for the local NAC connection.
//!
//! Only literal on-link private or link-local unicast addresses are accepted.
//! Public addresses, loopback, multicast, broadcast, ambiguous routes and
//! command fragments are rejected. Manual entry remains usable without
//! multicast/DNS-SD discovery.

use serde::{Deserialize, Serialize};
use std::fmt;
use std::net::{Ipv4Addr, Ipv6Addr};

#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct Endpoint {
    /// Normalized host string: IPv4, or IPv6 with optional `%scope`.
    pub host: String,
    pub port: u16,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum AddressError {
    Empty,
    TooLong,
    CommandFragment,
    NotLiteral,
    Loopback,
    Multicast,
    Broadcast,
    Unspecified,
    Public,
    MissingScope,
    BadScope,
    BadPort,
}

impl AddressError {
    pub fn code(&self) -> &'static str {
        match self {
            AddressError::Empty => "address_empty",
            AddressError::TooLong => "address_too_long",
            AddressError::CommandFragment => "address_invalid_characters",
            AddressError::NotLiteral => "address_not_literal",
            AddressError::Loopback => "address_loopback",
            AddressError::Multicast => "address_multicast",
            AddressError::Broadcast => "address_broadcast",
            AddressError::Unspecified => "address_unspecified",
            AddressError::Public => "address_not_private",
            AddressError::MissingScope => "address_scope_required",
            AddressError::BadScope => "address_bad_scope",
            AddressError::BadPort => "port_invalid",
        }
    }

    pub fn message(&self) -> &'static str {
        match self {
            AddressError::Empty => "Enter the NAC address.",
            AddressError::TooLong => "The address is too long.",
            AddressError::CommandFragment => {
                "Use only a literal IP address. Spaces, quotes, shell characters and commands are not accepted."
            }
            AddressError::NotLiteral => {
                "Enter a literal private IPv4 or link-local/private IPv6 address, not a hostname."
            }
            AddressError::Loopback => "Loopback addresses point at this computer, not the NAC.",
            AddressError::Multicast => "Multicast addresses cannot be used as a target.",
            AddressError::Broadcast => "Broadcast addresses cannot be used as a target.",
            AddressError::Unspecified => "The unspecified address cannot be used as a target.",
            AddressError::Public => {
                "Only on-link private or link-local addresses are accepted; public addresses are rejected."
            }
            AddressError::MissingScope => {
                "A link-local IPv6 address needs an interface scope, for example %en0."
            }
            AddressError::BadScope => "The IPv6 scope name is not valid.",
            AddressError::BadPort => "The port must be between 1 and 65535 (default 22).",
        }
    }
}

impl fmt::Display for AddressError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.message())
    }
}

impl Endpoint {
    pub fn display(&self) -> String {
        if self.host.contains(':') {
            format!("[{}]:{}", self.host, self.port)
        } else {
            format!("{}:{}", self.host, self.port)
        }
    }

    pub fn key(&self) -> String {
        format!("{}", self.display().to_ascii_lowercase())
    }
}

pub fn parse_port(port: &str) -> Result<u16, AddressError> {
    let trimmed = port.trim();
    if trimmed.is_empty() {
        return Ok(22);
    }
    if trimmed.len() > 5 || !trimmed.chars().all(|c| c.is_ascii_digit()) {
        return Err(AddressError::BadPort);
    }
    let value: u32 = trimmed.parse().map_err(|_| AddressError::BadPort)?;
    if value == 0 || value > 65535 {
        return Err(AddressError::BadPort);
    }
    Ok(value as u16)
}

fn valid_scope(scope: &str) -> bool {
    !scope.is_empty()
        && scope.len() <= 32
        && scope
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '.'))
        && !scope.starts_with('-')
}

fn check_ipv4(ip: Ipv4Addr) -> Result<(), AddressError> {
    let octets = ip.octets();
    if ip.is_unspecified() {
        return Err(AddressError::Unspecified);
    }
    if ip.is_loopback() {
        return Err(AddressError::Loopback);
    }
    if ip.is_multicast() {
        return Err(AddressError::Multicast);
    }
    if ip.is_broadcast() {
        return Err(AddressError::Broadcast);
    }
    // Link-local 169.254.0.0/16 and RFC1918 private ranges.
    let link_local = octets[0] == 169 && octets[1] == 254;
    let private = octets[0] == 10
        || (octets[0] == 172 && (16..=31).contains(&octets[1]))
        || (octets[0] == 192 && octets[1] == 168);
    if link_local || private {
        Ok(())
    } else {
        Err(AddressError::Public)
    }
}

fn check_ipv6(ip: Ipv6Addr) -> Result<(), AddressError> {
    if ip.is_unspecified() {
        return Err(AddressError::Unspecified);
    }
    if ip.is_loopback() {
        return Err(AddressError::Loopback);
    }
    if ip.is_multicast() {
        return Err(AddressError::Multicast);
    }
    // Reject IPv4-mapped/compatible forms: they hide an IPv4 target in a
    // different syntactic family and complicate route validation.
    let segments = ip.segments();
    if segments[..6] == [0, 0, 0, 0, 0, 0] || segments[..6] == [0, 0, 0, 0, 0, 0xffff] {
        return Err(AddressError::NotLiteral);
    }
    let first = segments[0];
    let ula = (first & 0xfe00) == 0xfc00;
    let link_local = (first & 0xffc0) == 0xfe80;
    if ula || link_local {
        Ok(())
    } else {
        Err(AddressError::Public)
    }
}

/// Parse and validate a literal NAC endpoint. `host` may be a bare IPv4 or
/// IPv6 literal (optionally bracketed) with an optional `%scope` for IPv6.
pub fn parse_endpoint(host: &str, port: &str) -> Result<Endpoint, AddressError> {
    let input = host.trim();
    if input.is_empty() {
        return Err(AddressError::Empty);
    }
    if input.len() > 80 {
        return Err(AddressError::TooLong);
    }
    // Reject anything that could be interpreted as a command, option, user
    // specification, path or whitespace fragment.
    if input.chars().any(|c| {
        c.is_control()
            || c.is_whitespace()
            || matches!(
                c,
                ';' | '&' | '|' | '$' | '`' | '(' | ')' | '<' | '>' | '\\' | '"' | '\'' | '@'
                    | '/' | '?' | '#' | '*' | '[' | ']' | '{' | '}'
            )
    }) {
        // Allow a single matching pair of brackets around IPv6 literals.
        if !(input.starts_with('[') && input.ends_with(']') && is_bracketed_ipv6(&input[1..input.len() - 1])) {
            return Err(AddressError::CommandFragment);
        }
    }
    if input.starts_with('-') {
        return Err(AddressError::CommandFragment);
    }
    let port = parse_port(port)?;
    let host = if input.starts_with('[') && input.ends_with(']') {
        &input[1..input.len() - 1]
    } else {
        input
    };
    if host.contains('[') || host.contains(']') {
        return Err(AddressError::CommandFragment);
    }
    let (addr_part, scope) = match host.split_once('%') {
        Some((addr, scope)) => {
            if !valid_scope(scope) {
                return Err(AddressError::BadScope);
            }
            if addr.contains('%') {
                return Err(AddressError::BadScope);
            }
            (addr, Some(scope))
        }
        None => (host, None),
    };
    if let Ok(ip4) = addr_part.parse::<Ipv4Addr>() {
        if scope.is_some() {
            return Err(AddressError::BadScope);
        }
        check_ipv4(ip4)?;
        return Ok(Endpoint {
            host: ip4.to_string(),
            port,
        });
    }
    if let Ok(ip6) = addr_part.parse::<Ipv6Addr>() {
        check_ipv6(ip6)?;
        let link_local = (ip6.segments()[0] & 0xffc0) == 0xfe80;
        if link_local && scope.is_none() {
            return Err(AddressError::MissingScope);
        }
        let normalized = ip6.to_string();
        let host = match scope {
            Some(scope) => format!("{normalized}%{scope}"),
            None => normalized,
        };
        return Ok(Endpoint { host, port });
    }
    Err(AddressError::NotLiteral)
}

fn is_bracketed_ipv6(inner: &str) -> bool {
    let inner = inner.split('%').next().unwrap_or("");
    !inner.is_empty() && inner.parse::<Ipv6Addr>().is_ok()
}

/// Validate an endpoint that arrived from an untrusted advertisement or a
/// stored pin. Rejects non-private hosts and invalid ports.
pub fn validate_endpoint(endpoint: &Endpoint) -> Result<Endpoint, AddressError> {
    let port = endpoint.port.to_string();
    parse_endpoint(&endpoint.host, &port)
}

/// Return the route scope id for an IPv6 scope name where the platform can
/// resolve it. Callers treat `None` as an unresolvable scope (blocking).
#[cfg(unix)]
pub fn scope_id_for(name: &str) -> Option<u32> {
    use std::ffi::CString;
    let c = CString::new(name).ok()?;
    // SAFETY: if_nametoindex reads a NUL-terminated string and returns 0 when
    // the interface does not exist.
    let idx = unsafe { libc_if_nametoindex(c.as_ptr()) };
    if idx == 0 { None } else { Some(idx) }
}

#[cfg(unix)]
unsafe extern "C" {
    #[link_name = "if_nametoindex"]
    fn libc_if_nametoindex(name: *const std::os::raw::c_char) -> u32;
}

#[cfg(not(unix))]
pub fn scope_id_for(_name: &str) -> Option<u32> {
    None
}
