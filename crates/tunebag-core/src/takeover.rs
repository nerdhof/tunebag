//! Takeover Playhead (ADR-0019): when this Device becomes audible on the mesh Current another
//! Device was listening to, arm from that Peer's Playhead instead of the Event log's (mid-play
//! `PLAYHEAD` commits are coarse).
//!
//! Three steps, so Peer I/O never runs under the Journal lock:
//! 1. locked: the verb's refusals, then [`Listen::takeover_source`] (whom to ask);
//! 2. unlocked: [`fetch`] the Peer's Playhead and, if it is audible, yield it synchronously;
//! 3. locked: the verb runs and arms from the fetched [`Takeover`].

use std::time::Duration;

use serde_json::Value;
use uuid::Uuid;

use crate::peer_sync::PeerSync;
use crate::playback::Listen;
use crate::projection::ListeningMode;

/// The Peer to ask, and the Release this Device is about to arm.
#[derive(Clone, Copy, Debug)]
pub(crate) struct TakeoverSource {
    peer: Uuid,
    mix_id: Uuid,
}

/// A Peer's Playhead for `mix_id`.
#[derive(Clone, Debug)]
pub(crate) struct Takeover {
    mix_id: Uuid,
    position_seconds: f64,
}

impl Takeover {
    /// The Peer's position, only if it was fetched for the Release being armed.
    pub(crate) fn position_for(&self, mix_id: Uuid) -> Option<f64> {
        (self.mix_id == mix_id).then_some(self.position_seconds)
    }
}

impl Listen<'_> {
    /// Set when arming `target` takes the speaker from another Device: `target` is the mesh
    /// Current, mode is not `stopped`, another Device set it and we are not decoding.
    pub(crate) fn takeover_source(&self, target: Uuid) -> Option<TakeoverSource> {
        let state = self.j.state();
        if self.pb.playing
            || state.listening_mode == ListeningMode::Stopped
            || state.current_release_id != Some(target)
        {
            return None;
        }
        let peer = state.listening_device_id.filter(|&id| id != self.me())?;
        Some(TakeoverSource { peer, mix_id: target })
    }
}

/// Must be called with no Journal / Playback lock held. `None` (unknown, unreachable or
/// another Release) means the caller keeps its Event-log Playhead. `timeout` is per RPC.
pub(crate) fn fetch(sync: &PeerSync, source: Option<TakeoverSource>, timeout: Duration) -> Option<Takeover> {
    let TakeoverSource { peer, mix_id } = source?;
    let head = sync
        .peer_player_rpc_within(timeout, peer, "GET", "/api/player/playhead", None)
        .ok()?;
    if head["mix_id"].as_str() != Some(mix_id.to_string().as_str()) {
        return None;
    }
    let position_seconds = head["position_seconds"].as_f64()?;
    // Pause the audible Peer before we author our own PLAYHEAD, so ours is the later one.
    // Best effort: the async yield fan-out after arming retries.
    if head["playing"] == Value::Bool(true) {
        let _ = sync.peer_player_rpc_within(timeout, peer, "POST", "/api/player/yield", None);
    }
    Some(Takeover { mix_id, position_seconds })
}
