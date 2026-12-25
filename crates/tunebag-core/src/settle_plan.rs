//! Pure settle plan for Advance: given the Focused Intent's Sequence after a retire, choose the
//! next mesh Current / local decode outcome. No Events, locks, or Cache I/O — Listen applies the
//! plan (`clear_current` / `stop_on_head` / pull + arm).

use uuid::Uuid;

use crate::projection::SequenceEntry;

/// What settle does after Advance retires a Release (ADR-0017).
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum SettlePlan {
    /// Focused Sequence empty or no Focus: clear Current, mode `stopped`.
    Clear,
    /// No complete local File: Current = Sequence head, mode `stopped`.
    StopOnHead { focus: Uuid, head: Uuid },
    /// First local File in Sequence: play it (pull to front when it was not already head).
    Play {
        focus: Uuid,
        target: Uuid,
        pull_needed: bool,
    },
}

/// Plan settle from Sequence entries (retired Release already filtered) and a local-File predicate.
pub(crate) fn settle_plan(
    focus: Option<Uuid>,
    entries: &[SequenceEntry],
    mut has_local: impl FnMut(Uuid) -> bool,
) -> SettlePlan {
    let Some(focus) = focus.filter(|_| !entries.is_empty()) else {
        return SettlePlan::Clear;
    };
    let head = entries[0].mix_id;
    let Some(target) = entries.iter().map(|e| e.mix_id).find(|id| has_local(*id)) else {
        return SettlePlan::StopOnHead { focus, head };
    };
    SettlePlan::Play {
        focus,
        target,
        pull_needed: target != head,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::projection::SequenceEntry;
    use uuid::Uuid;

    fn entry(id: Uuid) -> SequenceEntry {
        SequenceEntry {
            mix_id: id,
            position: 0,
            bucket: "test".into(),
        }
    }

    #[test]
    fn empty_or_no_focus_clears() {
        let a = Uuid::from_u128(1);
        assert_eq!(settle_plan(None, &[entry(a)], |_| true), SettlePlan::Clear);
        assert_eq!(settle_plan(Some(a), &[], |_| true), SettlePlan::Clear);
    }

    #[test]
    fn no_local_stops_on_head() {
        let (focus, head, other) = (Uuid::from_u128(1), Uuid::from_u128(2), Uuid::from_u128(3));
        let entries = [entry(head), entry(other)];
        assert_eq!(
            settle_plan(Some(focus), &entries, |_| false),
            SettlePlan::StopOnHead { focus, head }
        );
    }

    #[test]
    fn local_head_plays_without_pull() {
        let (focus, head, other) = (Uuid::from_u128(1), Uuid::from_u128(2), Uuid::from_u128(3));
        let entries = [entry(head), entry(other)];
        assert_eq!(
            settle_plan(Some(focus), &entries, |id| id == head),
            SettlePlan::Play {
                focus,
                target: head,
                pull_needed: false,
            }
        );
    }

    #[test]
    fn first_local_non_head_plays_with_pull() {
        let (focus, head, local) = (Uuid::from_u128(1), Uuid::from_u128(2), Uuid::from_u128(3));
        let entries = [entry(head), entry(local)];
        assert_eq!(
            settle_plan(Some(focus), &entries, |id| id == local),
            SettlePlan::Play {
                focus,
                target: local,
                pull_needed: true,
            }
        );
    }
}
