//! The **verb table**: the verbs that release the session across Peer / Origin I/O (plus the
//! discovery verbs, which hand it to core threads), and the one runner for them. The FFI host
//! (`SESSION` mutex) and [`CoreSession::invoke`] (an owned session) share both; a verb without a
//! row runs `Locked` through `invoke::dispatch`.
//!
//! A new releasing verb is one row. Its `prepare` parses the args, refuses, and hands back an
//! [`Io`] that owns everything it needs.

use serde_json::Value;
use uuid::Uuid;

use crate::artists::{self, ListingRequest};
use crate::catalog::Result;
use crate::catalog_maintenance;
use crate::invoke::{opt_f64_arg, opt_uuid_arg, uuid_arg};
use crate::peer_http::FAST_PLAYER_TIMEOUT;
use crate::playback::{with_listen, Listen, StartFrom};
use crate::session::CoreSession;
use crate::takeover::{self, Takeover, TakeoverSource};

/// Writes back what [`Io`] learned, under the session again.
pub(crate) type Commit = Box<dyn FnOnce(&mut CoreSession) -> Result<Value>>;

/// What a `ReleasedIo` verb does once its I/O is over.
pub(crate) enum Step {
    Reply(Value),
    Commit(Commit),
}

/// Peer / Origin I/O, run with the session released.
pub(crate) type Io = Box<dyn FnOnce() -> Result<Step>>;

type Handler = fn(&mut CoreSession, &Value) -> Result<Value>;
type Prepare = fn(&mut CoreSession, &Value) -> Result<Io>;

enum Mode {
    /// The whole verb holds the session.
    Locked(Handler),
    /// `prepare` (held) → [`Io`] (released) → optional [`Commit`] (held).
    ReleasedIo(Prepare),
}

/// A row's [`Mode`] without its functions, for tests and tooling.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VerbMode {
    Locked,
    ReleasedIo,
}

pub(crate) struct Verb {
    name: &'static str,
    mode: Mode,
}

const fn locked(name: &'static str, handler: Handler) -> Verb {
    Verb { name, mode: Mode::Locked(handler) }
}

const fn released(name: &'static str, prepare: Prepare) -> Verb {
    Verb { name, mode: Mode::ReleasedIo(prepare) }
}

static VERBS: &[Verb] = &[
    released("syncCatalog", sync_catalog),
    released("peerPlayhead", |s, a| peer_rpc(s, a, "GET", "/api/player/playhead")),
    released("peerPause", |s, a| peer_rpc(s, a, "POST", "/api/player/pause")),
    released("peerPlay", |s, a| peer_rpc(s, a, "POST", "/api/player/play")),
    released("peerMarkPlayed", |s, a| peer_rpc(s, a, "POST", "/api/player/mark_played")),
    released("peerSkip", |s, a| peer_rpc(s, a, "POST", "/api/player/skip")),
    // Takeover rows (ADR-0019). `plan` holds the verb's refusals, so a refused verb silences
    // nobody; the Peer fetch / yield runs with neither session nor Journal locked; `commit` arms.
    released("beginTransport", |s, a| takeover_io(s, TakeoverVerb::begin_transport(a)?)),
    released("playIntent", |s, a| takeover_io(s, TakeoverVerb::play_intent(a)?)),
    released("resumeListening", |s, _| takeover_io(s, TakeoverVerb::ResumeListening)),
    released("artistsSearch", |s, a| listing(s, a, artists::search_request)),
    released("artistsListUploads", |s, a| listing(s, a, artists::uploads_request)),
    // Peer discovery / headline: `Locked`, because no Peer HTTP is left to release. Both accept
    // at once and do it on core-owned threads (shell-startup-latency 02), which also keeps the
    // host invoke thread free; `ReleasedIo` would put the meet back on it.
    locked("refreshDiscovery", |s, a| s.pairing.refresh_discovery(a)),
    locked("cacheSupplyHeadline", |s, _| Ok(s.pairing.cache().headline(s.origin_fetch))),
];

pub(crate) fn find(name: &str) -> Option<&'static Verb> {
    let name = name.trim();
    VERBS.iter().find(|verb| verb.name == name)
}

/// Every row in table order.
#[doc(hidden)]
pub fn verb_table() -> impl Iterator<Item = (&'static str, VerbMode)> {
    VERBS.iter().map(|verb| {
        let mode = match verb.mode {
            Mode::Locked(_) => VerbMode::Locked,
            Mode::ReleasedIo(_) => VerbMode::ReleasedIo,
        };
        (verb.name, mode)
    })
}

/// How the runner takes the session for one phase.
pub(crate) trait SessionLock {
    fn locked<R>(&mut self, f: impl FnOnce(&mut CoreSession) -> Result<R>) -> Result<R>;
}

/// An in-process caller owns the session, so there is nothing to release.
impl SessionLock for &mut CoreSession {
    fn locked<R>(&mut self, f: impl FnOnce(&mut CoreSession) -> Result<R>) -> Result<R> {
        f(self)
    }
}

pub(crate) fn run(verb: &Verb, mut session: impl SessionLock, args: &Value) -> Result<Value> {
    match verb.mode {
        Mode::Locked(handler) => session.locked(|s| handler(s, args)),
        Mode::ReleasedIo(prepare) => {
            let io = session.locked(|s| prepare(s, args))?;
            match io()? {
                Step::Reply(reply) => Ok(reply),
                Step::Commit(commit) => session.locked(commit),
            }
        }
    }
}

// --- rows ---------------------------------------------------------------------------------------

/// Drop expired device hours, pull from Peers, then Soft→Hard deletes, expired hours again and
/// Catalog maintenance for what the pull brought in.
fn sync_catalog(session: &mut CoreSession, _args: &Value) -> Result<Io> {
    with_listen(session, |l| l.apply_expired_hours().map(|_| ()))?;
    let sync = session.pairing.sync().clone();
    Ok(Box::new(move || {
        let synced = sync.sync_catalog()?;
        Ok(Step::Commit(Box::new(move |s| {
            catalog_maintenance::finish_sync(&s.journal, &s.playback, s.pairing.cache())?;
            Ok(synced)
        })))
    }))
}

/// Short-timeout Player RPC to the Peer `deviceId`; nothing to write back.
fn peer_rpc(session: &mut CoreSession, args: &Value, method: &'static str, path: &'static str) -> Result<Io> {
    let id: Uuid = uuid_arg(args, "deviceId")?;
    let sync = session.pairing.sync().clone();
    Ok(Box::new(move || sync.peer_player_rpc(id, method, path, None).map(Step::Reply)))
}

/// Discover listing read: Source HTTP, nothing to write back.
fn listing(
    session: &mut CoreSession,
    args: &Value,
    parse: fn(&Value) -> Result<ListingRequest>,
) -> Result<Io> {
    let listing = artists::prepare_listing(session, args, parse)?;
    Ok(Box::new(move || listing.run().map(Step::Reply)))
}

/// A verb that may take the speaker from a Peer (ADR-0019), with its args parsed. The Peer
/// listener's Play runs the `resumeListening` row's `plan` / `commit` under its own locks.
#[derive(Clone, Copy)]
pub(crate) enum TakeoverVerb {
    BeginTransport { intent: Uuid, mix: Option<Uuid>, from: StartFrom },
    PlayIntent { intent: Option<Uuid>, mix: Option<Uuid> },
    ResumeListening,
}

impl TakeoverVerb {
    fn begin_transport(args: &Value) -> Result<Self> {
        Ok(Self::BeginTransport {
            intent: uuid_arg(args, "intentId")?,
            mix: opt_uuid_arg(args, "mixId")?,
            from: StartFrom {
                explicit: opt_f64_arg(args, "positionSeconds")?,
                hold_playhead: args.get("holdPlayhead").and_then(Value::as_bool).unwrap_or(false),
            },
        })
    }

    fn play_intent(args: &Value) -> Result<Self> {
        Ok(Self::PlayIntent {
            intent: opt_uuid_arg(args, "intentId")?,
            mix: opt_uuid_arg(args, "mixId")?,
        })
    }

    /// Locked: the verb's refusals, then whom to ask.
    pub(crate) fn plan(self, l: &mut Listen) -> Result<Option<TakeoverSource>> {
        match self {
            Self::BeginTransport { intent, mix, from } => l.begin_takeover_source(intent, mix, from),
            Self::PlayIntent { intent, mix } => l.play_intent_takeover_source(intent, mix),
            Self::ResumeListening => l.resume_takeover_source(),
        }
    }

    /// Locked again: the verb itself, arming from the fetched Peer Playhead if there is one.
    pub(crate) fn commit(self, l: &mut Listen, takeover: Option<&Takeover>) -> Result<Value> {
        match self {
            Self::BeginTransport { intent, mix, from } => l.begin_transport(intent, mix, from, takeover),
            Self::PlayIntent { intent, mix } => l.play_intent(intent, mix, takeover),
            Self::ResumeListening => l.resume_listening(takeover),
        }
    }
}

fn takeover_io(session: &mut CoreSession, verb: TakeoverVerb) -> Result<Io> {
    let source = with_listen(session, |l| verb.plan(l))?;
    let sync = session.pairing.sync().clone();
    Ok(Box::new(move || {
        let takeover = takeover::fetch(&sync, source, FAST_PLAYER_TIMEOUT);
        Ok(Step::Commit(Box::new(move |s| with_listen(s, |l| verb.commit(l, takeover.as_ref())))))
    }))
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;

    use serde_json::{json, Value};

    use super::*;
    use crate::catalog::CoreError;

    thread_local! {
        static HELD: RefCell<bool> = const { RefCell::new(false) };
        static TRACE: RefCell<Vec<(&'static str, bool)>> = const { RefCell::new(Vec::new()) };
    }

    fn trace(phase: &'static str) {
        let held = HELD.with(|h| *h.borrow());
        TRACE.with(|t| t.borrow_mut().push((phase, held)));
    }

    /// Stands in for the FFI SESSION lock and records whether it is held.
    struct Recording<'a>(&'a mut CoreSession);

    impl SessionLock for Recording<'_> {
        fn locked<R>(&mut self, f: impl FnOnce(&mut CoreSession) -> Result<R>) -> Result<R> {
            HELD.with(|h| *h.borrow_mut() = true);
            let out = f(self.0);
            HELD.with(|h| *h.borrow_mut() = false);
            out
        }
    }

    fn traced(verb: &Verb) -> (Result<Value>, Vec<(&'static str, bool)>) {
        let dir = tempfile::tempdir().unwrap();
        let mut session = CoreSession::start("verbs", dir.path().to_path_buf(), true).unwrap();
        TRACE.with(|t| t.borrow_mut().clear());
        let out = run(verb, Recording(&mut session), &json!({}));
        (out, TRACE.with(|t| t.borrow().clone()))
    }

    /// The spec's rows. Flipping one to `Locked` would hold the session across Peer / Origin
    /// HTTP; flipping a discovery row to `ReleasedIo` would put the meet back on the host lane.
    #[test]
    fn each_verb_family_has_its_mode() {
        use VerbMode::{Locked, ReleasedIo};
        assert_eq!(
            verb_table().collect::<Vec<_>>(),
            [
                ("syncCatalog", ReleasedIo),
                ("peerPlayhead", ReleasedIo),
                ("peerPause", ReleasedIo),
                ("peerPlay", ReleasedIo),
                ("peerMarkPlayed", ReleasedIo),
                ("peerSkip", ReleasedIo),
                ("beginTransport", ReleasedIo),
                ("playIntent", ReleasedIo),
                ("resumeListening", ReleasedIo),
                ("artistsSearch", ReleasedIo),
                ("artistsListUploads", ReleasedIo),
                ("refreshDiscovery", Locked),
                ("cacheSupplyHeadline", Locked),
            ]
        );
    }

    #[test]
    fn released_io_row_runs_io_outside_the_session_and_commits_under_it() {
        let row = released("probe", |_, _| {
            trace("prepare");
            Ok(Box::new(|| {
                trace("io");
                Ok(Step::Commit(Box::new(|_| {
                    trace("commit");
                    Ok(json!("committed"))
                })))
            }))
        });
        let (out, phases) = traced(&row);
        assert_eq!(out.unwrap(), json!("committed"));
        assert_eq!(phases, [("prepare", true), ("io", false), ("commit", true)]);
    }

    #[test]
    fn released_io_row_without_a_commit_replies_from_io() {
        let row = released("probe", |_, _| {
            Ok(Box::new(|| {
                trace("io");
                Ok(Step::Reply(json!("replied")))
            }))
        });
        let (out, phases) = traced(&row);
        assert_eq!(out.unwrap(), json!("replied"));
        assert_eq!(phases, [("io", false)]);
    }

    #[test]
    fn a_refused_prepare_runs_no_io() {
        let row = released("probe", |_, _| Err(CoreError::Refused("no".into())));
        let (out, phases) = traced(&row);
        assert!(matches!(out, Err(CoreError::Refused(_))));
        assert_eq!(phases, []);
    }

    #[test]
    fn locked_row_runs_under_the_session() {
        let row = locked("probe", |_, _| {
            trace("handler");
            Ok(json!("done"))
        });
        let (out, phases) = traced(&row);
        assert_eq!(out.unwrap(), json!("done"));
        assert_eq!(phases, [("handler", true)]);
    }
}
