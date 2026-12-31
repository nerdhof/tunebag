//! **File retention**: which local Files to keep or delete. Pure: takes projected Catalog state,
//! plain ids and an explicit keep set, and only names ids. The caller removes the bytes and,
//! holding the Journal, announces Cache presence (ADR-0015).

use std::collections::BTreeSet;

use uuid::Uuid;

use crate::event::Stamp;
use crate::projection::{CatalogState, Mix};

/// Soft Reject window and the Playlog previous-File cushion share one duration.
pub(crate) const SOFT_REJECT_SECONDS: i64 = 300;

/// Rejected and the Reject author time is still inside the Soft window.
pub(crate) fn is_soft_rejected(mix: &Mix, now: Stamp) -> bool {
    mix.rejected && mix.rejected_at.is_some_and(|at| at.plus_seconds(SOFT_REJECT_SECONDS) > now)
}

/// Releases whose Soft Reject window ended (Soft -> Hard): their File and cover bytes are due
/// for deletion. Derived from the projected Reject author times (no separate timer state).
pub(crate) fn hard_due(state: &CatalogState, now: Stamp) -> Vec<Uuid> {
    state
        .mixes
        .values()
        .filter(|m| m.rejected && m.rejected_at.is_some_and(|at| at.plus_seconds(SOFT_REJECT_SECONDS) <= now))
        .map(|m| m.id)
        .collect()
}

/// Played / Skipped Releases in the Playlog past: Previous-restore needs their File until
/// `past_cleared`.
fn sticky_past(mix: &Mix) -> bool {
    mix.played || mix.skipped
}

/// Releases some Intent assigns to `device_id`.
fn assigned_here(state: &CatalogState, device_id: Uuid) -> BTreeSet<Uuid> {
    state
        .intents
        .keys()
        .filter_map(|id| state.assignments.get(&(*id, device_id)))
        .flat_map(|a| a.mix_ids.iter().copied())
        .collect()
}

/// Which of the `local` Files an unassigned-File prune drops on `device_id`: everything but the
/// assigned ones, the caller's `keep` set (Current Release, previous-File cushion) and the
/// Releases that keep their bytes (Soft Rejected, sticky Played / Skipped). Files without a
/// Catalog Release and Hard Rejected ones go.
pub(crate) fn prune_candidates(
    state: &CatalogState,
    device_id: Uuid,
    now: Stamp,
    local: Vec<Uuid>,
    keep: &BTreeSet<Uuid>,
) -> Vec<Uuid> {
    let assigned = assigned_here(state, device_id);
    local
        .into_iter()
        .filter(|id| !assigned.contains(id) && !keep.contains(id))
        .filter(|id| !state.mixes.get(id).is_some_and(|m| is_soft_rejected(m, now) || sticky_past(m)))
        .collect()
}

/// Whether `retired`'s File may go now that it left the queue: another Release assigned to
/// `device_id` is local, and `retired` is not in the caller's `keep` set, still assigned,
/// Rejected (the Soft -> Hard sweep owns those bytes) or in the sticky Playlog past.
///
/// No caller: the only Releases that retire are sticky Played / Skipped, which keep their bytes.
/// It states that rule; bytes go later through [`prune_candidates`] or [`hard_due`].
#[cfg_attr(not(test), allow(dead_code))]
pub(crate) fn retire_eligible(
    state: &CatalogState,
    device_id: Uuid,
    retired: Uuid,
    keep: &BTreeSet<Uuid>,
    has_local: impl Fn(Uuid) -> bool,
) -> bool {
    if keep.contains(&retired) || !has_local(retired) {
        return false;
    }
    if state.mixes.get(&retired).is_some_and(|m| m.rejected || sticky_past(m)) {
        return false;
    }
    let assigned = assigned_here(state, device_id);
    !assigned.contains(&retired) && assigned.into_iter().any(has_local)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::projection::{Assignment, Intent, StarDistribution};

    fn now() -> Stamp {
        Stamp::parse("2026-01-01T12:00:00+00:00").unwrap()
    }

    fn id(n: u128) -> Uuid {
        Uuid::from_u128(n)
    }

    fn mix(n: u128) -> Mix {
        Mix {
            id: id(n),
            artist_id: id(1000),
            platform: "soundcloud".into(),
            platform_id: n.to_string(),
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
            rejected: false,
            rejected_at: None,
            played: false,
            skipped: false,
            last_heard_at: None,
            added_at: now(),
        }
    }

    /// Rejected `age` seconds ago.
    fn rejected(n: u128, age: i64) -> Mix {
        Mix { rejected: true, rejected_at: Some(now().plus_seconds(-age)), ..mix(n) }
    }

    fn state(mixes: impl IntoIterator<Item = Mix>) -> CatalogState {
        CatalogState { mixes: mixes.into_iter().map(|m| (m.id, m)).collect(), ..Default::default() }
    }

    #[test]
    fn hard_due_names_rejects_once_the_soft_window_ended() {
        let state = state([mix(1), rejected(2, 299), rejected(3, 300), rejected(4, 9000)]);

        assert_eq!(hard_due(&state, now()), vec![id(3), id(4)]);
    }

    const ME: u128 = 7;

    /// `mixes`, with each `(device, mix numbers)` pair assigned under one Intent.
    fn assigned(mixes: impl IntoIterator<Item = Mix>, hours: &[(u128, &[u128])]) -> CatalogState {
        let mut state = state(mixes);
        let intent = Intent {
            id: id(500),
            name: "i".into(),
            tags: Vec::new(),
            artist_ids: Vec::new(),
            platforms: vec!["soundcloud".into()],
            distribution: StarDistribution { five: 1.0, four: 0.0, three: 0.0, two: 0.0, one: 0.0, unrated: 0.0 },
            device_hours: Vec::new(),
            seed: 1,
            created_at: now(),
            adhoc: false,
        };
        state.intents.insert(intent.id, intent);
        for &(device, mixes) in hours {
            let assignment = Assignment {
                intent_id: id(500),
                device_id: id(device),
                mix_ids: mixes.iter().map(|&n| id(n)).collect(),
                budget_seconds: 100,
            };
            state.assignments.insert((id(500), id(device)), assignment);
        }
        state
    }

    fn pruned(state: &CatalogState, local: &[u128], keep: &[u128]) -> Vec<Uuid> {
        let keep = keep.iter().map(|&n| id(n)).collect();
        prune_candidates(state, id(ME), now(), local.iter().map(|&n| id(n)).collect(), &keep)
    }

    #[test]
    fn prune_keeps_what_this_device_is_assigned() {
        // Another Device's Assignment does not keep bytes here.
        let state = assigned([mix(1), mix(2), mix(3)], &[(ME, &[1]), (8, &[2])]);

        assert_eq!(pruned(&state, &[1, 2, 3], &[]), vec![id(2), id(3)]);
    }

    #[test]
    fn prune_keeps_the_keep_set() {
        let state = assigned([mix(1), mix(2), rejected(3, 9000)], &[]);

        assert_eq!(pruned(&state, &[1, 2, 3], &[1, 3]), vec![id(2)]);
    }

    #[test]
    fn prune_keeps_soft_rejected_played_and_skipped_bytes() {
        let state = assigned(
            [
                rejected(1, 299),
                Mix { played: true, ..mix(2) },
                Mix { skipped: true, ..mix(3) },
                rejected(4, 300),
                mix(5),
            ],
            &[],
        );

        // 6 is a File with no Catalog Release.
        assert_eq!(pruned(&state, &[1, 2, 3, 4, 5, 6], &[]), vec![id(4), id(5), id(6)]);
    }

    /// Is `retired` (mix 1) eligible, with `local` Files and `keep` set?
    fn retires(state: &CatalogState, local: &[u128], keep: &[u128]) -> bool {
        let keep = keep.iter().map(|&n| id(n)).collect();
        retire_eligible(state, id(ME), id(1), &keep, |mix| local.iter().any(|&n| id(n) == mix))
    }

    #[test]
    fn retire_delete_waits_for_a_local_assigned_replacement() {
        let state = assigned([mix(1), mix(2)], &[(ME, &[2])]);

        assert!(retires(&state, &[1, 2], &[]));
        assert!(!retires(&state, &[1], &[]), "no replacement is local yet");
        assert!(!retires(&state, &[2], &[]), "nothing to delete");
        assert!(!retires(&state, &[1, 2], &[1]), "Current or cushion");
    }

    #[test]
    fn retire_delete_leaves_an_assigned_release() {
        let state = assigned([mix(1), mix(2)], &[(ME, &[1, 2])]);

        assert!(!retires(&state, &[1, 2], &[]));
    }

    #[test]
    fn retire_delete_leaves_rejected_played_and_skipped_bytes() {
        for retired in [
            rejected(1, 299),
            rejected(1, 9000),
            Mix { played: true, ..mix(1) },
            Mix { skipped: true, ..mix(1) },
        ] {
            let state = assigned([retired, mix(2)], &[(ME, &[2])]);

            assert!(!retires(&state, &[1, 2], &[]));
        }
    }
}
