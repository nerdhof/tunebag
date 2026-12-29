//! Shared ureq agent for origin CDN / platform HTTP.
//!
//! Python `httpx.Client(timeout=120)` uses an idle **per-read** budget that resets when
//! bytes arrive. ureq's `Request::timeout` is an overall deadline for headers **and** the
//! whole body — DJ mixes from hearthis routinely exceed 120s wall time and fail with
//! `timed out reading response`. Match Python: connect + idle read limits only.

use std::sync::OnceLock;
use std::time::Duration;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(30);
/// Idle between successive reads (SO_RCVTIMEO); resets when data arrives.
const READ_IDLE_TIMEOUT: Duration = Duration::from_secs(120);

pub fn shared_agent() -> ureq::Agent {
    static AGENT: OnceLock<ureq::Agent> = OnceLock::new();
    AGENT
        .get_or_init(|| {
            ureq::AgentBuilder::new()
                .timeout_connect(CONNECT_TIMEOUT)
                .timeout_read(READ_IDLE_TIMEOUT)
                .build()
        })
        .clone()
}

const SEARCH_CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const SEARCH_READ_TIMEOUT: Duration = Duration::from_secs(15);

/// Short-timeout agent for artist Discover search (UI-bound, not long downloads).
pub fn search_agent() -> ureq::Agent {
    static AGENT: OnceLock<ureq::Agent> = OnceLock::new();
    AGENT
        .get_or_init(|| {
            ureq::AgentBuilder::new()
                .timeout_connect(SEARCH_CONNECT_TIMEOUT)
                .timeout_read(SEARCH_READ_TIMEOUT)
                .build()
        })
        .clone()
}
