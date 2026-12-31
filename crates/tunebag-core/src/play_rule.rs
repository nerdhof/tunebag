//! **Play rule**: may this verb arm / locate / queue this Release? Pure: Catalog state, local File
//! presence and the live play view in, a typed refusal out. No Journal, no I/O. A verb picks its
//! own Rejected phrase; the other refusals read the same from every verb.

use uuid::Uuid;

use crate::projection::{CatalogState, Mix};
use crate::sequence;

/// Listen state the rule needs beyond the Catalog (owned by the Player).
#[derive(Clone, Copy, Debug, Default)]
pub(crate) struct PlayView {
    /// Release this Device's transport holds.
    pub current: Option<Uuid>,
    /// Playlog ◀ cushion, while it still holds.
    pub retained_previous: Option<Uuid>,
}

/// The kind of verb asking.
#[derive(Clone, Copy, Debug)]
pub(crate) enum PlayKind {
    /// `beginTransport` / `playablePath`. `explicit`: the caller named the Release.
    BeginAssignment { intent_id: Uuid, explicit: bool },
    /// Arm from the Intent's Sequence (Play intent, row ▶, Previous-restore, settle): no device
    /// hours needed.
    BeginSequence { intent_id: Uuid },
    /// Playlog row ▶ eligibility.
    RowPlay { intent_id: Uuid },
    /// Previous on a Playlog past row.
    Restore,
    /// `resumeListening` on the paused mesh Current.
    Resume,
    /// `intentSequenceQueue`.
    Queue { intent_id: Uuid },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum PlayRefusal {
    /// Soft or Hard.
    Rejected,
    PlayedOrSkipped,
    NotInFilter,
    NotInPast,
    NoAssignment,
    NotInAssignment,
    NoLocalFile,
}

/// Rejected wording for the verbs that play or locate; others pass their own.
pub(crate) const REJECTED_PLAY: &str = "rejected Release cannot be played";

impl PlayRefusal {
    /// What the caller reads; `rejected` is the phrase that differs per verb.
    pub(crate) fn message(self, rejected: &'static str) -> &'static str {
        match self {
            Self::Rejected => rejected,
            Self::PlayedOrSkipped => "Played or Skipped Release: use Previous on its past row",
            Self::NotInFilter => "Release does not match Intent filter",
            Self::NotInPast => "Release is not in the Playlog past",
            Self::NoAssignment => "intent has no assignment on this device",
            Self::NotInAssignment => "mix is not in this device's assignment",
            Self::NoLocalFile => "mix has no local file",
        }
    }
}

pub(crate) fn is_rejected(state: &CatalogState, mix_id: Uuid) -> bool {
    state.mixes.get(&mix_id).is_some_and(|m| m.rejected)
}

/// A local File of a Release that is not Rejected: the `playable` base of Playlog rows and the
/// `playerState` cushion.
pub(crate) fn is_playable_file(mix: &Mix, local_file: bool) -> bool {
    local_file && !mix.rejected
}

/// Whether `kind` may take `mix_id`. Unknown ids are the caller's refusal (they read as not
/// Rejected, not local here).
pub(crate) fn decide(
    kind: PlayKind,
    state: &CatalogState,
    view: PlayView,
    mix_id: Uuid,
    local_file: bool,
) -> Result<(), PlayRefusal> {
    // Before every exemption: Soft only defers the File delete.
    if is_rejected(state, mix_id) {
        return Err(PlayRefusal::Rejected);
    }
    let mix = state.mixes.get(&mix_id);
    let retained = view.retained_previous == Some(mix_id);
    let retired = mix.is_some_and(|m| m.played || m.skipped);
    let in_filter = |intent_id: Uuid| {
        mix.zip(state.intents.get(&intent_id))
            .is_some_and(|(m, intent)| sequence::matches_filter(m, intent))
    };
    // This Device's non-empty Assignment for the Intent.
    let assignment = |intent_id: Uuid| {
        state
            .local_device_id
            .and_then(|me| state.assignments.get(&(intent_id, me)))
            .filter(|a| !a.mix_ids.is_empty())
    };
    match kind {
        PlayKind::BeginAssignment { intent_id, explicit } => {
            // ADR-0017: Assignment is Cache / budget only, so a local File stays beginable off it
            // as the retained previous or the mesh Current (cold Player ▶), and, when named, as
            // the live current (zero-hour begin) or a Played Release (Playlog past).
            let exempt = local_file
                && (retained
                    || state.current_release_id == Some(mix_id)
                    || (explicit && (view.current == Some(mix_id) || mix.is_some_and(|m| m.played))));
            if !exempt {
                let assignment = assignment(intent_id).ok_or(PlayRefusal::NoAssignment)?;
                if !assignment.mix_ids.contains(&mix_id) {
                    return Err(PlayRefusal::NotInAssignment);
                }
            }
        }
        PlayKind::BeginSequence { intent_id } => {
            let in_sequence = state
                .sequences
                .get(&intent_id)
                .is_some_and(|s| s.entries.iter().any(|e| e.mix_id == mix_id));
            if !in_sequence && !assignment(intent_id).is_some_and(|a| a.mix_ids.contains(&mix_id)) {
                return Err(PlayRefusal::NotInAssignment);
            }
        }
        PlayKind::RowPlay { intent_id } => {
            if retired {
                return Err(PlayRefusal::PlayedOrSkipped);
            }
            if !in_filter(intent_id) {
                return Err(PlayRefusal::NotInFilter);
            }
        }
        PlayKind::Restore => {
            if !retired && !retained {
                return Err(PlayRefusal::NotInPast);
            }
        }
        PlayKind::Resume => {}
        PlayKind::Queue { intent_id } => {
            // Placement only: a Release without its File may still be queued.
            return if in_filter(intent_id) { Ok(()) } else { Err(PlayRefusal::NotInFilter) };
        }
    }
    if local_file {
        Ok(())
    } else {
        Err(PlayRefusal::NoLocalFile)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::event::Stamp;
    use uuid::Uuid;

    const MIX: Uuid = Uuid::from_u128(1);
    const INTENT: Uuid = Uuid::from_u128(2);
    const ME: Uuid = Uuid::from_u128(3);

    const KINDS: [PlayKind; 7] = [
        PlayKind::BeginAssignment { intent_id: INTENT, explicit: true },
        PlayKind::BeginAssignment { intent_id: INTENT, explicit: false },
        PlayKind::BeginSequence { intent_id: INTENT },
        PlayKind::RowPlay { intent_id: INTENT },
        PlayKind::Restore,
        PlayKind::Resume,
        PlayKind::Queue { intent_id: INTENT },
    ];

    fn state(rejected_at: Option<Stamp>) -> CatalogState {
        let mix = Mix {
            id: MIX,
            artist_id: Uuid::from_u128(4),
            platform: "soundcloud".into(),
            platform_id: "p".into(),
            title: "mix".into(),
            url: "https://example.com/mix".into(),
            duration_seconds: 100,
            size_bytes: None,
            cover_url: None,
            release_year: None,
            kind: "mix".into(),
            tracks: Vec::new(),
            tags: Vec::new(),
            stars: None,
            rejected: rejected_at.is_some(),
            rejected_at,
            played: false,
            skipped: false,
            last_heard_at: None,
            added_at: Stamp::utcnow(),
        };
        let mut state = CatalogState { local_device_id: Some(ME), ..CatalogState::default() };
        state.mixes.insert(MIX, mix);
        state
    }

    /// Every exemption at once, so only the Rejected refusal can stop it.
    fn widest_view() -> PlayView {
        PlayView { current: Some(MIX), retained_previous: Some(MIX) }
    }

    fn ask(kind: PlayKind, state: &CatalogState, view: PlayView, local: bool) -> Result<(), PlayRefusal> {
        decide(kind, state, view, MIX, local)
    }

    #[test]
    fn rejected_soft_or_hard_is_refused_on_every_kind_over_every_exemption() {
        let now = Stamp::utcnow();
        for rejected_at in [now, now.plus_seconds(-3600)] {
            let mut state = state(Some(rejected_at));
            state.current_release_id = Some(MIX);
            state.mixes.get_mut(&MIX).unwrap().played = true;
            for kind in KINDS {
                assert_eq!(ask(kind, &state, widest_view(), true), Err(PlayRefusal::Rejected), "{kind:?}");
            }
        }
    }

    #[test]
    fn begin_assignment_exemptions_need_no_assignment_but_do_need_the_file() {
        let explicit = PlayKind::BeginAssignment { intent_id: INTENT, explicit: true };
        let unnamed = PlayKind::BeginAssignment { intent_id: INTENT, explicit: false };
        let idle = state(None);
        let mut mesh = state(None);
        mesh.current_release_id = Some(MIX);
        let mut played = state(None);
        played.mixes.get_mut(&MIX).unwrap().played = true;
        let retained = PlayView { current: None, retained_previous: Some(MIX) };
        let live = PlayView { current: Some(MIX), retained_previous: None };
        let none = PlayView::default();

        // (case, state, view, allowed without the Release being named)
        for (case, state, view, unnamed_too) in [
            ("retained previous", &idle, retained, true),
            ("mesh Current", &mesh, none, true),
            ("live current", &idle, live, false),
            ("Played", &played, none, false),
        ] {
            assert_eq!(ask(explicit, state, view, true), Ok(()), "{case}");
            assert_eq!(ask(unnamed, state, view, true).is_ok(), unnamed_too, "{case}");
            assert_eq!(ask(explicit, state, view, false), Err(PlayRefusal::NoAssignment), "{case}");
        }
        assert_eq!(ask(explicit, &idle, none, true), Err(PlayRefusal::NoAssignment));
    }

    #[test]
    fn only_the_rejected_wording_is_the_callers() {
        assert_eq!(PlayRefusal::Rejected.message("cannot be queued"), "cannot be queued");
        assert_eq!(PlayRefusal::NoLocalFile.message("cannot be queued"), "mix has no local file");
    }

    #[test]
    fn begin_sequence_takes_no_exemption() {
        let mut state = state(None);
        state.current_release_id = Some(MIX);
        let kind = PlayKind::BeginSequence { intent_id: INTENT };
        assert_eq!(ask(kind, &state, widest_view(), true), Err(PlayRefusal::NotInAssignment));
    }
}
