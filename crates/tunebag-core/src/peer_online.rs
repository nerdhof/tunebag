//! **Peer-online**, core side: this Device's live-Peer truth. The only code that meets paired
//! Peers to decide who is live, and the only writer of that set.
//!
//! A Peer is live when it has a Locator and passed the last mTLS meet (the authenticated Event
//! pull). Warm boot, LAN discovery, the Cache headline, a fill pass and Cover hydrate all ask
//! here; a changed set marks `peers` and `cache`. The FGS keep/drop gate and the OS Metered
//! push are the Shell half of Peer-online.
//!
//! Meets block on Peer HTTP, so [`PeerOnline::meet`] and [`PeerOnline::refresh`] never run on
//! the host invoke thread. The Journal is only held to snapshot targets, never across a meet.

use std::collections::BTreeSet;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use uuid::Uuid;

use crate::journal::Journal;
use crate::mutex::lock;
use crate::notice::{self, Section};
use crate::peer_bytes::PeerBytes;
use crate::peer_http::PinnedClient;
use crate::peer_sync::PeerSync;

/// One paired Peer that passed meet, with the handle to pull bytes from it.
pub(crate) struct LivePeer {
    pub(crate) device_id: Uuid,
    pub(crate) priority: i64,
    pub(crate) bytes: PeerBytes,
}

pub(crate) struct PeerOnline {
    journal: Arc<Mutex<Journal>>,
    sync: Arc<PeerSync>,
    /// Who passed the last meet.
    live_ids: Mutex<BTreeSet<Uuid>>,
    /// A background probe is running (single flight).
    probing: AtomicBool,
}

impl PeerOnline {
    pub(crate) fn new(journal: Arc<Mutex<Journal>>, sync: Arc<PeerSync>) -> Arc<Self> {
        Arc::new(Self {
            journal,
            sync,
            live_ids: Mutex::new(BTreeSet::new()),
            probing: AtomicBool::new(false),
        })
    }

    /// Who was live at the last meet. Never blocks on the network.
    pub(crate) fn live_ids(&self) -> BTreeSet<Uuid> {
        lock(&self.live_ids).clone()
    }

    /// Meet every paired Peer with a Locator now and record who answered. Marks only: the
    /// calling thread flushes.
    pub(crate) fn meet(&self) -> Vec<LivePeer> {
        let mut candidates = Vec::new();
        if let Ok(targets) = self.sync.targets() {
            let journal = lock(&self.journal);
            let state = journal.state();
            for (id, name, target) in targets {
                let Ok(target) = target else { continue };
                let priority = state.devices.get(&id).map(|d| d.priority).unwrap_or(100);
                candidates.push((id, name, target, priority));
            }
        }
        let (cert, key) = self.sync.own_tls();
        let mut live = Vec::new();
        for (id, name, target, priority) in candidates {
            if self.sync.meet(id, &target).is_err() {
                continue;
            }
            let Ok(client) = PinnedClient::new(cert, key, &target.pinned_cert_pem) else {
                continue;
            };
            live.push(LivePeer {
                device_id: id,
                priority,
                bytes: PeerBytes::new(name, &target.url, client),
            });
        }
        let ids: BTreeSet<Uuid> = live.iter().map(|p| p.device_id).collect();
        let changed = {
            let mut known = lock(&self.live_ids);
            let changed = *known != ids;
            *known = ids;
            changed
        };
        if changed {
            notice::mark(&[Section::Peers, Section::Cache]);
        }
        live
    }

    /// [`Self::meet`] for the truth alone (LAN rediscovery / Refresh LAN).
    pub(crate) fn refresh(&self) {
        let _ = self.meet();
    }

    /// [`Self::refresh`] off the calling thread, single flight.
    pub(crate) fn refresh_in_background(self: &Arc<Self>) {
        if self.probing.swap(true, Ordering::SeqCst) {
            return;
        }
        let this = self.clone();
        let spawned = std::thread::Builder::new()
            .name("tunebag-live-probe".into())
            .spawn(move || {
                // A panic must not leave `probing` stuck.
                let _ = catch_unwind(AssertUnwindSafe(|| this.refresh()));
                this.probing.store(false, Ordering::SeqCst);
                notice::flush();
            });
        if spawned.is_err() {
            self.probing.store(false, Ordering::SeqCst);
        }
    }
}
