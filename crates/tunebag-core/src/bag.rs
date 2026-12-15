//! On-disk Device bag bootstrap (`tunebag.sqlite`), layout-compatible with Python
//! `durable_store.py` / `pairing.generate_identity` / `device_tls.py`.
//!
//! Fresh bag = schema + Device identity (Ed25519 Event-signing key + P-256 Device
//! TLS cert) + empty Event log + an empty Catalog snapshot. Explore Intent seed
//! runs later from `CoreSession::start` when the Event log is still empty.

use std::path::Path;

use ed25519_dalek::pkcs8::spki::der::pem::LineEnding;
use ed25519_dalek::pkcs8::spki::der::pem;
use ed25519_dalek::pkcs8::EncodePublicKey;
use ed25519_dalek::SigningKey;
use rand_core::OsRng;
use rcgen::{
    BasicConstraints, CertificateParams, DistinguishedName, DnType, ExtendedKeyUsagePurpose, IsCa,
    KeyPair, KeyUsagePurpose, PKCS_ECDSA_P256_SHA256,
};
use rusqlite::{Connection, OptionalExtension};
use serde_json::json;
use time::macros::format_description;
use time::{Duration, OffsetDateTime};
use uuid::Uuid;

use crate::catalog::{CoreError, Result};

pub const DB_FILENAME: &str = "tunebag.sqlite";
pub const PROJECTION_VERSION: i64 = 4;
const DEFAULT_PRIORITY: i64 = 100;

const META_DEVICE_ID: &str = "device_id";
const META_PRIVATE_KEY_PEM: &str = "private_key_pem";
const META_PUBLIC_KEY_PEM: &str = "public_key_pem";
const META_TLS_CERT_PEM: &str = "tls_cert_pem";
const META_TLS_KEY_PEM: &str = "tls_key_pem";
const META_PROJECTION_VERSION: &str = "projection_version";
const META_SNAPSHOT_TIP_ROWID: &str = "snapshot_tip_rowid";
/// Last Peer-listener TCP port this bag bound (so Locators survive Shell restart).
const META_PEER_LISTEN_PORT: &str = "peer_listen_port";

/// Same DDL as Python `durable_store._SCHEMA`.
const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS locator_hints (
    device_id TEXT PRIMARY KEY,
    url TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS events (
    id TEXT NOT NULL UNIQUE,
    device_id TEXT NOT NULL,
    seq INTEGER NOT NULL,
    payload_json TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_events_device_seq ON events (device_id, seq);
CREATE TABLE IF NOT EXISTS catalog_snapshot (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    blob BLOB NOT NULL
);
";

struct Identity {
    device_id: String,
    public_key_pem: String,
}

/// Open (creating if absent) the bag under `data_dir`, ensuring identity and a
/// Catalog snapshot. Returns the local `device_id`.
pub fn open_or_bootstrap(name: &str, data_dir: &Path) -> Result<String> {
    let conn = Connection::open(data_dir.join(DB_FILENAME))?;
    conn.query_row("PRAGMA journal_mode=WAL", [], |_| Ok(()))?;
    conn.execute_batch("PRAGMA synchronous=NORMAL;")?;
    conn.execute_batch(SCHEMA)?;

    let identity = ensure_identity(&conn, name)?;
    ensure_snapshot(&conn, name, &identity)?;
    Ok(identity.device_id)
}

/// The Device TLS cert + key PEM minted at bootstrap (pairing pin + Peer listener identity).
pub fn load_device_tls(data_dir: &Path) -> Result<(String, String)> {
    let conn = Connection::open(data_dir.join(DB_FILENAME))?;
    conn.busy_timeout(std::time::Duration::from_secs(5))?;
    let need = |key: &str| {
        get_meta(&conn, key)?
            .ok_or_else(|| CoreError::BagNotReady(format!("bag identity missing meta {key:?}")))
    };
    Ok((need(META_TLS_CERT_PEM)?, need(META_TLS_KEY_PEM)?))
}

/// Last Peer-listener port this bag bound (`None` = never saved; use OS-assigned).
pub fn load_peer_listen_port(data_dir: &Path) -> Result<Option<u16>> {
    let conn = Connection::open(data_dir.join(DB_FILENAME))?;
    conn.busy_timeout(std::time::Duration::from_secs(5))?;
    let Some(raw) = get_meta(&conn, META_PEER_LISTEN_PORT)? else {
        return Ok(None);
    };
    Ok(raw.parse().ok().filter(|p: &u16| *p > 0))
}

/// Remember the Peer-listener port so the next Shell start can re-bind the same Locator.
pub fn save_peer_listen_port(data_dir: &Path, port: u16) -> Result<()> {
    if port == 0 {
        return Ok(());
    }
    let conn = Connection::open(data_dir.join(DB_FILENAME))?;
    conn.busy_timeout(std::time::Duration::from_secs(5))?;
    put_meta(&conn, META_PEER_LISTEN_PORT, &port.to_string())
}

fn get_meta(conn: &Connection, key: &str) -> Result<Option<String>> {
    Ok(conn
        .query_row("SELECT value FROM meta WHERE key = ?1", [key], |r| r.get(0))
        .optional()?)
}

fn put_meta(conn: &Connection, key: &str, value: &str) -> Result<()> {
    conn.execute(
        "INSERT INTO meta(key, value) VALUES(?1, ?2) \
         ON CONFLICT(key) DO UPDATE SET value = excluded.value",
        [key, value],
    )?;
    Ok(())
}

fn ensure_identity(conn: &Connection, name: &str) -> Result<Identity> {
    let device_id = get_meta(conn, META_DEVICE_ID)?;
    let private_pem = get_meta(conn, META_PRIVATE_KEY_PEM)?;
    let public_pem = get_meta(conn, META_PUBLIC_KEY_PEM)?;

    if let (Some(device_id), Some(_), Some(public_key_pem)) = (device_id, private_pem, public_pem)
    {
        if get_meta(conn, META_TLS_CERT_PEM)?.is_none()
            || get_meta(conn, META_TLS_KEY_PEM)?.is_none()
        {
            // Pre-TLS bag upgrade (Python `load_identity`): mint once, keyed by device id.
            let (cert, key) = generate_device_tls(&format!("tunebag:{device_id}"))?;
            put_meta(conn, META_TLS_CERT_PEM, &cert)?;
            put_meta(conn, META_TLS_KEY_PEM, &key)?;
        }
        return Ok(Identity {
            device_id,
            public_key_pem,
        });
    }

    let signing = SigningKey::generate(&mut OsRng);
    let private_key_pem = ed25519_private_pem_v1(&signing)?;
    let public_key_pem = signing
        .verifying_key()
        .to_public_key_pem(LineEnding::LF)
        .map_err(|e| CoreError::Identity(e.to_string()))?;
    let (tls_cert, tls_key) = generate_device_tls(&format!("tunebag:{name}"))?;
    let device_id = Uuid::new_v4().to_string();

    let txn = conn.unchecked_transaction()?;
    for (key, value) in [
        (META_DEVICE_ID, device_id.as_str()),
        (META_PRIVATE_KEY_PEM, private_key_pem.as_str()),
        (META_PUBLIC_KEY_PEM, public_key_pem.as_str()),
        (META_TLS_CERT_PEM, tls_cert.as_str()),
        (META_TLS_KEY_PEM, tls_key.as_str()),
    ] {
        put_meta(conn, key, value)?;
    }
    txn.commit()?;

    Ok(Identity {
        device_id,
        public_key_pem,
    })
}

/// Unencrypted PKCS#8 **v1** (`OneAsymmetricKey` without the optional public key), the
/// shape Python `cryptography` writes and parses. `ed25519-dalek`'s own PKCS#8 export
/// appends the public key (v2), which `cryptography` rejects with "extra data".
fn ed25519_private_pem_v1(key: &SigningKey) -> Result<String> {
    // SEQUENCE { INTEGER 0, SEQUENCE { OID 1.3.101.112 }, OCTET STRING { OCTET STRING seed } }
    const PREFIX: [u8; 16] = [
        0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04,
        0x20,
    ];
    let mut der = Vec::with_capacity(48);
    der.extend_from_slice(&PREFIX);
    der.extend_from_slice(key.as_bytes());
    pem::encode_string("PRIVATE KEY", LineEnding::LF, &der)
        .map_err(|e| CoreError::Identity(e.to_string()))
}

/// Python always leaves a valid snapshot row after first boot. For an empty Event
/// log we write the same empty projection.
fn ensure_snapshot(conn: &Connection, name: &str, identity: &Identity) -> Result<()> {
    let has_snapshot: bool = conn
        .query_row("SELECT 1 FROM catalog_snapshot WHERE id = 1", [], |_| Ok(()))
        .optional()?
        .is_some();
    if has_snapshot {
        return Ok(());
    }
    let event_count: i64 = conn.query_row("SELECT COUNT(*) FROM events", [], |r| r.get(0))?;
    if event_count > 0 {
        // Events without a snapshot: the snapshot is disposable, so the Event journal
        // replays (and verifies) the log on start and writes a fresh one.
        return Ok(());
    }

    let blob = empty_snapshot_blob(name, identity)?;
    let txn = conn.unchecked_transaction()?;
    conn.execute(
        "INSERT INTO catalog_snapshot(id, blob) VALUES(1, ?1) \
         ON CONFLICT(id) DO UPDATE SET blob = excluded.blob",
        [blob],
    )?;
    put_meta(conn, META_PROJECTION_VERSION, &PROJECTION_VERSION.to_string())?;
    put_meta(conn, META_SNAPSHOT_TIP_ROWID, "0")?;
    txn.commit()?;
    Ok(())
}

/// Mirrors Python `projection.dump_catalog_snapshot` for a log with no Events: the
/// only projected row is the local Device. `serde_json` maps are sorted, matching
/// Python's `sort_keys=True` + compact separators.
fn empty_snapshot_blob(name: &str, identity: &Identity) -> Result<Vec<u8>> {
    let paired_at = OffsetDateTime::now_utc()
        .format(format_description!(
            "[year]-[month]-[day]T[hour]:[minute]:[second].[subsecond digits:6]"
        ))
        .map_err(|e| CoreError::Identity(e.to_string()))?;
    let snapshot = json!({
        "projection_version": PROJECTION_VERSION,
        "author_seq": {},
        "local_device_id": identity.device_id,
        "artists": {},
        "mixes": {},
        "intents": {},
        "sequences": {},
        "assignments": {},
        "devices": {
            identity.device_id.as_str(): {
                "id": identity.device_id,
                "name": name,
                "paired_at": paired_at,
                "priority": DEFAULT_PRIORITY,
                "public_key_pem": identity.public_key_pem,
                "tls_cert_fingerprint": null,
                "tls_cert_pem": null,
            }
        },
        "playheads": {},
        "merge_wins": {},
        "deleted_artists": [],
        "rejected_mix_ids": [],
        "rejected_at_by_mix": {},
        "played_mix_ids": [],
        "skipped_mix_ids": [],
        "pending_tag_presence": {},
        "pending_stars": {},
        "pending_last_heard": {},
        "pending_sequences": {},
        "pending_assignments": {},
        "unpaired_device_ids": [],
    });
    Ok(serde_json::to_vec(&snapshot)?)
}

/// Self-signed ECDSA P-256 Device TLS cert + PKCS8 key (PEM), matching Python
/// `device_tls.generate_device_tls_material` (10-year CA:TRUE pathlen 0, serverAuth + clientAuth).
fn generate_device_tls(common_name: &str) -> Result<(String, String)> {
    let cn: String = common_name.chars().take(64).collect();
    let cn = if cn.is_empty() { "tunebag".to_string() } else { cn };

    let key = KeyPair::generate_for(&PKCS_ECDSA_P256_SHA256)
        .map_err(|e| CoreError::Identity(e.to_string()))?;
    let mut params =
        CertificateParams::new(Vec::<String>::new()).map_err(|e| CoreError::Identity(e.to_string()))?;
    let mut dn = DistinguishedName::new();
    dn.push(DnType::CommonName, cn);
    dn.push(DnType::OrganizationName, "tunebag");
    params.distinguished_name = dn;
    let now = OffsetDateTime::now_utc();
    params.not_before = now - Duration::minutes(1);
    params.not_after = now + Duration::days(3650);
    params.is_ca = IsCa::Ca(BasicConstraints::Constrained(0));
    params.key_usages = vec![
        KeyUsagePurpose::DigitalSignature,
        KeyUsagePurpose::KeyEncipherment,
        KeyUsagePurpose::KeyCertSign,
    ];
    params.extended_key_usages = vec![
        ExtendedKeyUsagePurpose::ServerAuth,
        ExtendedKeyUsagePurpose::ClientAuth,
    ];
    let cert = params
        .self_signed(&key)
        .map_err(|e| CoreError::Identity(e.to_string()))?;
    Ok((cert.pem(), key.serialize_pem()))
}
