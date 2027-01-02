//! Section-id notices: the Rust analogue of Python's `ViewNoticeBus` + `bridge_subscribe_notices`.
//!
//! Payload is ids only (`{"section":"<id>"}`); never Catalog or Event data. Emitters call
//! [`mark`] (thread-local pending set, like Python's per-thread coalescing) and the owner of
//! that thread calls [`flush`] once no lock of ours is held, so a host callback that re-enters
//! `invoke` cannot deadlock.
//!
//! **Every thread that can [`mark`] must end its unit of work with a [`flush`]**, or the Shell
//! never hears about the change (marks wait on that thread's pending set):
//!
//! | Thread | Flushes |
//! |---|---|
//! | Host thread inside `tunebag_core_bridge_start` / `_invoke_json` | the ABI, after the SESSION lock is released |
//! | Peer listener connection (`tunebag-peer-conn`) | after `serve_connection` |
//! | Peer nudge pull (`tunebag-peer-nudge`) | after each Event-pull batch (Peers seq chrome) and after its Sync pass |
//! | Cache fill (`tunebag-fill`) | after every pass (and at download begin / end / progress) |
//! | LAN discovery (`tunebag-discovery`) | before each ad, after each follow-up pull batch, and when the pass ends |
//! | Headline probe (`tunebag-live-probe`) | after the meets |
//! | Warm boot (`tunebag-warm`) | after the presence reconcile |
//! | Pairing expiry (`tunebag-pair-expiry`) | after cancelling the session |
//!
//! `CoreSession::append_local` / `ingest_events` are library entry points (tests, embedders):
//! the embedder owns the flush, as the ABI does.

use std::cell::{Cell, RefCell};
use std::ffi::CString;
use std::os::raw::{c_char, c_void};
use std::sync::{Condvar, Mutex};

/// Mirrors `tunebag.ui_notices.UIViewSection` (pinned by the Dart `ShellSection` enum).
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Section {
    Mixes,
    Playlog,
    Intents,
    Peers,
    Cache,
    Activity,
    PairingSession,
    Player,
}

impl Section {
    /// Flush order == declaration order == Python `_SECTION_ORDER`.
    const ALL: [Section; 8] = [
        Section::Mixes,
        Section::Playlog,
        Section::Intents,
        Section::Peers,
        Section::Cache,
        Section::Activity,
        Section::PairingSession,
        Section::Player,
    ];

    pub fn id(self) -> &'static str {
        match self {
            Section::Mixes => "mixes",
            Section::Playlog => "playlog",
            Section::Intents => "intents",
            Section::Peers => "peers",
            Section::Cache => "cache",
            Section::Activity => "activity",
            Section::PairingSession => "pairing_session",
            Section::Player => "player",
        }
    }
}

pub type NoticeCb = extern "C" fn(json: *const c_char, ctx: *mut c_void);

#[derive(Clone, Copy)]
struct Subscriber {
    cb: NoticeCb,
    ctx: usize,
}

struct Slot {
    sub: Option<Subscriber>,
    /// Callbacks currently running (outside the lock). `unsubscribe` waits for zero.
    in_flight: usize,
}

static SLOT: Mutex<Slot> = Mutex::new(Slot {
    sub: None,
    in_flight: 0,
});
static IDLE: Condvar = Condvar::new();

thread_local! {
    static PENDING: RefCell<Vec<Section>> = const { RefCell::new(Vec::new()) };
    static IN_CALLBACK: Cell<bool> = const { Cell::new(false) };
}

/// Install the single subscriber, replacing any other. Never waits, so it is safe under the
/// SESSION lock. Callers that must also quiesce the old subscriber call [`unsubscribe`] first.
pub(crate) fn attach(cb: NoticeCb, ctx: *mut c_void) {
    if let Ok(mut slot) = SLOT.lock() {
        slot.sub = Some(Subscriber {
            cb,
            ctx: ctx as usize,
        });
    }
}

/// Drop the subscriber without waiting for a running callback (safe under the SESSION lock).
/// Pair with [`unsubscribe`] after releasing that lock.
pub(crate) fn detach() {
    if let Ok(mut slot) = SLOT.lock() {
        slot.sub = None;
    }
}

/// Idempotent. After it returns no callback is running and none will start, so the host may
/// free its `ctx`. Must not be called from inside the callback itself (it would wait on
/// itself), so that case returns without waiting.
pub(crate) fn unsubscribe() {
    let Ok(mut slot) = SLOT.lock() else { return };
    slot.sub = None;
    if IN_CALLBACK.with(Cell::get) {
        return;
    }
    while slot.in_flight > 0 {
        slot = match IDLE.wait(slot) {
            Ok(s) => s,
            Err(_) => return,
        };
    }
}

/// Record sections to notify; delivered at the next [`flush`] on this thread (deduplicated).
pub fn mark(sections: &[Section]) {
    PENDING.with(|p| {
        let mut p = p.borrow_mut();
        for s in sections {
            if !p.contains(s) {
                p.push(*s);
            }
        }
    });
}

/// Deliver pending sections (one callback each, in fixed order) to the subscriber, if any.
/// With no subscriber the pending set is dropped, as Python's bus does.
pub fn flush() {
    let pending = PENDING.with(|p| std::mem::take(&mut *p.borrow_mut()));
    if pending.is_empty() {
        return;
    }
    for section in Section::ALL {
        if !pending.contains(&section) {
            continue;
        }
        // Re-read the slot per section so an unsubscribe mid-flush stops the rest.
        let sub = {
            let Ok(mut slot) = SLOT.lock() else { return };
            let Some(sub) = slot.sub else { return };
            slot.in_flight += 1;
            sub
        };
        let json = format!(r#"{{"section":"{}"}}"#, section.id());
        if let Ok(c) = CString::new(json) {
            IN_CALLBACK.with(|f| f.set(true));
            (sub.cb)(c.as_ptr(), sub.ctx as *mut c_void);
            IN_CALLBACK.with(|f| f.set(false));
        }
        if let Ok(mut slot) = SLOT.lock() {
            slot.in_flight -= 1;
            IDLE.notify_all();
        }
    }
}

/// `mark` + `flush` in one call (tests and one-shot emitters; product paths mark and let the
/// thread owner flush).
pub fn emit(sections: &[Section]) {
    mark(sections);
    flush();
}
