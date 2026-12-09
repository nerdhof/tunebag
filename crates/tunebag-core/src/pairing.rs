//! Ephemeral pairing primitives, byte-for-byte with Python `tunebag.pairing` /
//! `tunebag.device_tls`: Crockford fingerprints, PINs, SAS, the join / confirm transcripts
//! (both Ed25519-signed, so any drift breaks interop), and the Device TLS pin.

use base64::engine::general_purpose::{STANDARD as B64, URL_SAFE_NO_PAD as B64_URL};
use base64::Engine;
use ed25519_dalek::pkcs8::DecodePublicKey;
use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use rand_core::{OsRng, RngCore};
use rustls::pki_types::pem::PemObject;
use rustls::pki_types::CertificateDer;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

use crate::catalog::{CoreError, Result};

pub const PIN_LENGTH: usize = 8;
pub const SAS_LENGTH: usize = 6;
pub const PIN_TTL_SECONDS: f64 = 120.0;
pub const PIN_MAX_ATTEMPTS: u32 = 5;
const FINGERPRINT_LENGTH: usize = 8;
const CROCKFORD: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";

fn crockford_from_bytes(data: &[u8], length: usize) -> String {
    let (mut bits, mut value) = (0u32, 0u32);
    let mut out = String::new();
    for byte in data {
        value = (value << 8) | u32::from(*byte);
        bits += 8;
        while bits >= 5 && out.len() < length {
            bits -= 5;
            out.push(CROCKFORD[((value >> bits) & 31) as usize] as char);
        }
    }
    while out.len() < length {
        out.push(CROCKFORD[0] as char);
    }
    out
}

fn verifying_key(public_key_pem: &str) -> Option<VerifyingKey> {
    VerifyingKey::from_public_key_pem(public_key_pem).ok()
}

/// 32-byte raw Ed25519 public key (not PEM ASCII).
fn public_key_raw(public_key_pem: &str) -> Result<[u8; 32]> {
    verifying_key(public_key_pem)
        .map(|k| k.to_bytes())
        .ok_or_else(|| CoreError::Pairing("expected Ed25519 public key".into()))
}

/// Python `fingerprint_from_key`: Crockford base32 of SHA-256(raw key), 8 chars. `None`
/// when the PEM is not an Ed25519 public key.
pub(crate) fn fingerprint_from_key(public_key_pem: &str) -> Option<String> {
    let key = verifying_key(public_key_pem)?;
    Some(crockford_from_bytes(&Sha256::digest(key.as_bytes()), FINGERPRINT_LENGTH))
}

/// Python `device_tls.tls_cert_fingerprint`: lowercase hex SHA-256 of the cert DER.
pub(crate) fn tls_cert_fingerprint(cert_pem: &str) -> Result<String> {
    let der = CertificateDer::from_pem_slice(cert_pem.as_bytes())
        .map_err(|e| CoreError::Pairing(format!("invalid Device TLS cert: {e}")))?;
    Ok(der_fingerprint(der.as_ref()))
}

/// Same pin from raw DER (the cert a TLS peer presented).
pub(crate) fn der_fingerprint(der: &[u8]) -> String {
    hex(&Sha256::digest(der))
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn generate_pin() -> String {
    let mut raw = [0u8; PIN_LENGTH];
    // Rejection-free: 256 is a multiple of 32, so `% 32` is unbiased.
    OsRng.fill_bytes(&mut raw);
    raw.iter().map(|b| CROCKFORD[(b % 32) as usize] as char).collect()
}

/// Python `secrets.token_urlsafe(16)`.
pub fn token_urlsafe() -> String {
    let mut raw = [0u8; 16];
    OsRng.fill_bytes(&mut raw);
    B64_URL.encode(raw)
}

pub fn normalize_pin(pin: &str) -> String {
    pin.trim().to_uppercase().replace(['-', ' '], "")
}

pub fn pins_equal(a: &str, b: &str) -> bool {
    let (a, b) = (normalize_pin(a), normalize_pin(b));
    if a.len() != b.len() {
        return false;
    }
    a.bytes().zip(b.bytes()).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

fn pin_ascii(pin: &str) -> Result<Vec<u8>> {
    let pin = normalize_pin(pin);
    if !pin.is_ascii() {
        return Err(CoreError::Pairing("pin must be ASCII".into()));
    }
    Ok(pin.into_bytes())
}

/// QR / paste payload for an active session (not durable identity trust).
pub fn ephemeral_pair_offer(url: &str, session_id: &str, pin: &str) -> Value {
    json!({ "v": 2, "url": url, "session_id": session_id, "pin": normalize_pin(pin) })
}

fn join_pins(parts: &mut Vec<Vec<u8>>, host_fp: Option<&str>, guest_fp: Option<&str>) {
    // TOFU Device TLS pins join the transcript only when both sides present them.
    if let (Some(host), Some(guest)) = (host_fp.filter(|s| !s.is_empty()), guest_fp.filter(|s| !s.is_empty())) {
        parts.push(host.as_bytes().to_vec());
        parts.push(guest.as_bytes().to_vec());
    }
}

pub struct TlsPins<'a> {
    pub host: Option<&'a str>,
    pub guest: Option<&'a str>,
}

pub fn join_transcript(
    session_id: &str,
    pin: &str,
    host_public_key_pem: &str,
    guest_public_key_pem: &str,
    guest_nonce: &str,
    tls: TlsPins<'_>,
) -> Result<Vec<u8>> {
    let mut parts: Vec<Vec<u8>> = vec![
        b"tunebag-pair-join-v1".to_vec(),
        session_id.as_bytes().to_vec(),
        pin_ascii(pin)?,
        public_key_raw(host_public_key_pem)?.to_vec(),
        public_key_raw(guest_public_key_pem)?.to_vec(),
        guest_nonce.as_bytes().to_vec(),
    ];
    join_pins(&mut parts, tls.host, tls.guest);
    Ok(parts.join(&b'|'))
}

pub fn confirm_transcript(
    session_id: &str,
    host_public_key_pem: &str,
    guest_public_key_pem: &str,
    role: &str,
    tls: TlsPins<'_>,
) -> Result<Vec<u8>> {
    let mut parts: Vec<Vec<u8>> = vec![
        b"tunebag-pair-confirm-v1".to_vec(),
        session_id.as_bytes().to_vec(),
        public_key_raw(host_public_key_pem)?.to_vec(),
        public_key_raw(guest_public_key_pem)?.to_vec(),
        role.as_bytes().to_vec(),
    ];
    join_pins(&mut parts, tls.host, tls.guest);
    Ok(parts.join(&b'|'))
}

/// Short authentication string both humans compare during Confirm.
pub fn sas_for_session(
    session_id: &str,
    host_public_key_pem: &str,
    guest_public_key_pem: &str,
) -> Result<String> {
    let mut keys = [public_key_raw(host_public_key_pem)?, public_key_raw(guest_public_key_pem)?];
    keys.sort();
    let mut hasher = Sha256::new();
    hasher.update(b"tunebag-sas-v1|");
    hasher.update(session_id.as_bytes());
    hasher.update(b"|");
    hasher.update(keys[0]);
    hasher.update(b"|");
    hasher.update(keys[1]);
    Ok(crockford_from_bytes(&hasher.finalize(), SAS_LENGTH))
}

pub fn b64_signature(signature: &[u8]) -> String {
    B64.encode(signature)
}

/// Verify a base64 Ed25519 signature by the key in `public_key_pem`.
pub fn verify_signature(public_key_pem: &str, signature_b64: &str, message: &[u8]) -> bool {
    let Some(key) = verifying_key(public_key_pem) else {
        return false;
    };
    let Ok(raw) = B64.decode(signature_b64) else {
        return false;
    };
    let Ok(signature) = Signature::from_slice(&raw) else {
        return false;
    };
    key.verify(message, &signature).is_ok()
}

#[cfg(test)]
mod tests {
    //! Expected values are literals produced by Python `tunebag.pairing` (the wire oracle),
    //! for two fixed Ed25519 keys (seed bytes `[1; 32]` and `[2; 32]`) - not recomputed here.
    use super::*;

    const HOST: &str = "-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VwAyEAiojj3XQJ8ZX9UtstPLpdcspnCb8dlBIb83SIAbQPb1w=\n-----END PUBLIC KEY-----\n";
    const GUEST: &str = "-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VwAyEAgTl3Dqh9F19Wo1Rmw0x+zMuNipG07jeiXfYPW4/Js5Q=\n-----END PUBLIC KEY-----\n";
    const HOST_RAW_HEX: &str = "8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c";
    const GUEST_RAW_HEX: &str = "8139770ea87d175f56a35466c34c7ecccb8d8a91b4ee37a25df60f5b8fc9b394";

    const HOST_TLS: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const GUEST_TLS: &str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

    fn pins() -> TlsPins<'static> {
        TlsPins {
            host: Some(HOST_TLS),
            guest: Some(GUEST_TLS),
        }
    }

    fn hex_of(bytes: &[u8]) -> String {
        hex(bytes)
    }

    #[test]
    fn fingerprint_and_sas_match_python() {
        assert_eq!(fingerprint_from_key(HOST).as_deref(), Some("6HTGZ65X"));
        assert_eq!(fingerprint_from_key(GUEST).as_deref(), Some("D8W07NFG"));
        // Symmetric: both humans see the same string whichever side asks.
        assert_eq!(sas_for_session("sid-1_x", HOST, GUEST).unwrap(), "5TQKD0");
        assert_eq!(sas_for_session("sid-1_x", GUEST, HOST).unwrap(), "5TQKD0");
    }

    #[test]
    fn join_transcript_matches_python_with_and_without_tls_pins() {
        let with_pins = join_transcript("sid-1_x", "ab-cd 12ef", HOST, GUEST, "nonce_9", pins()).unwrap();
        let expected = format!(
            "{}7c{HOST_RAW_HEX}7c{GUEST_RAW_HEX}7c{}7c{}7c{}",
            hex_of(b"tunebag-pair-join-v1|sid-1_x|ABCD12EF"),
            hex_of(b"nonce_9"),
            hex_of(HOST_TLS.as_bytes()),
            hex_of(GUEST_TLS.as_bytes()),
        );
        assert_eq!(hex_of(&with_pins), expected);

        // One side without a pin: Python leaves both out.
        let one_sided = join_transcript(
            "sid-1_x",
            "ab-cd 12ef",
            HOST,
            GUEST,
            "nonce_9",
            TlsPins { host: Some("aa"), guest: None },
        )
        .unwrap();
        assert!(one_sided.ends_with(b"|nonce_9"));
    }

    #[test]
    fn confirm_transcript_matches_python() {
        let t = confirm_transcript("sid-1_x", HOST, GUEST, "guest", pins()).unwrap();
        let expected = format!(
            "{}7c{HOST_RAW_HEX}7c{GUEST_RAW_HEX}7c{}7c{}7c{}",
            hex_of(b"tunebag-pair-confirm-v1|sid-1_x"),
            hex_of(b"guest"),
            hex_of(HOST_TLS.as_bytes()),
            hex_of(GUEST_TLS.as_bytes()),
        );
        assert_eq!(hex_of(&t), expected);
    }

    #[test]
    fn pins_normalize_and_compare_like_python() {
        assert_eq!(normalize_pin(" ab-cd 12ef "), "ABCD12EF");
        assert!(pins_equal("abcd-12ef", "ABCD 12EF"));
        assert!(!pins_equal("ABCD12EF", "ABCD12EE"));
        let pin = generate_pin();
        assert_eq!(pin.len(), PIN_LENGTH);
        assert!(pin.bytes().all(|b| CROCKFORD.contains(&b)));
    }
}
