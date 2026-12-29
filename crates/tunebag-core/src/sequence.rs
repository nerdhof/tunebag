//! Sequence fillup: port of Python `sequence.fill_sequence` / `assign_by_budget` and
//! `SequenceProvisioner.provision_fillup` (draft-only: callers append the Events).
//!
//! Fillup keeps the remaining queued order, drops Played / Skipped / Rejected Releases, and
//! appends fresh draws only while the largest Device budget is not yet covered. Draws use a
//! CPython-compatible Mersenne Twister seeded from `Intent.seed`, so a bag redrawn here and on
//! a Python Device from the same Catalog order agrees on which Releases fill the gap.

use std::collections::BTreeSet;

use serde_json::{json, Value};
use uuid::Uuid;

use crate::event::EventType;
use crate::projection::{CatalogState, Intent, Mix, SequenceEntry, UNTAGGED_TAG};

/// `StarBucket` values in `StarDistribution.as_map()` order (five .. unrated).
const BUCKETS: [&str; 6] = ["5", "4", "3", "2", "1", "unrated"];

/// An Event the caller appends, in order (Python `EventDraft`).
pub(crate) type Draft = (EventType, Value);

// --- CPython `random.Random(int)` -----------------------------------------------------------

const MT_N: usize = 624;
const MT_M: usize = 397;

/// MT19937 with CPython's `init_by_array` int seeding, `random()`, `getrandbits(k <= 32)` and
/// `shuffle` (which draws `_randbelow(i + 1)` for `i` from the end).
pub(crate) struct PyRandom {
    mt: [u32; MT_N],
    index: usize,
}

impl PyRandom {
    pub(crate) fn new(seed: i64) -> Self {
        let mut n = seed.unsigned_abs();
        let mut key: Vec<u32> = Vec::new();
        while n > 0 {
            key.push((n & 0xffff_ffff) as u32);
            n >>= 32;
        }
        if key.is_empty() {
            key.push(0);
        }
        let mut rng = Self { mt: [0; MT_N], index: MT_N };
        rng.init_by_array(&key);
        rng
    }

    fn init_genrand(&mut self, seed: u32) {
        self.mt[0] = seed;
        for i in 1..MT_N {
            let prev = self.mt[i - 1];
            self.mt[i] = 1_812_433_253u32.wrapping_mul(prev ^ (prev >> 30)).wrapping_add(i as u32);
        }
        self.index = MT_N;
    }

    fn init_by_array(&mut self, key: &[u32]) {
        self.init_genrand(19_650_218);
        let (mut i, mut j) = (1usize, 0usize);
        for _ in 0..MT_N.max(key.len()) {
            let prev = self.mt[i - 1];
            self.mt[i] = (self.mt[i] ^ (prev ^ (prev >> 30)).wrapping_mul(1_664_525))
                .wrapping_add(key[j])
                .wrapping_add(j as u32);
            i += 1;
            j += 1;
            if i >= MT_N {
                self.mt[0] = self.mt[MT_N - 1];
                i = 1;
            }
            if j >= key.len() {
                j = 0;
            }
        }
        for _ in 0..MT_N - 1 {
            let prev = self.mt[i - 1];
            self.mt[i] = (self.mt[i] ^ (prev ^ (prev >> 30)).wrapping_mul(1_566_083_941))
                .wrapping_sub(i as u32);
            i += 1;
            if i >= MT_N {
                self.mt[0] = self.mt[MT_N - 1];
                i = 1;
            }
        }
        self.mt[0] = 0x8000_0000;
        self.index = MT_N;
    }

    fn next_u32(&mut self) -> u32 {
        if self.index >= MT_N {
            for k in 0..MT_N {
                let y = (self.mt[k] & 0x8000_0000) | (self.mt[(k + 1) % MT_N] & 0x7fff_ffff);
                let mut next = self.mt[(k + MT_M) % MT_N] ^ (y >> 1);
                if y & 1 != 0 {
                    next ^= 0x9908_b0df;
                }
                self.mt[k] = next;
            }
            self.index = 0;
        }
        let mut y = self.mt[self.index];
        self.index += 1;
        y ^= y >> 11;
        y ^= (y << 7) & 0x9d2c_5680;
        y ^= (y << 15) & 0xefc6_0000;
        y ^= y >> 18;
        y
    }

    /// `random.random()`: 53-bit float in `[0, 1)`.
    pub(crate) fn random(&mut self) -> f64 {
        let a = (self.next_u32() >> 5) as f64;
        let b = (self.next_u32() >> 6) as f64;
        (a * 67_108_864.0 + b) * (1.0 / 9_007_199_254_740_992.0)
    }

    /// `random._randbelow(n)` for `n >= 1`.
    fn below(&mut self, n: usize) -> usize {
        let bits = usize::BITS - n.leading_zeros();
        loop {
            let r = (self.next_u32() >> (32 - bits)) as usize;
            if r < n {
                return r;
            }
        }
    }

    pub(crate) fn shuffle<T>(&mut self, items: &mut [T]) {
        for i in (1..items.len()).rev() {
            let j = self.below(i + 1);
            items.swap(i, j);
        }
    }
}

// --- selection -------------------------------------------------------------------------------

fn bucket_for(mix: &Mix) -> &'static str {
    match mix.stars {
        None => "unrated",
        Some(1) => "1",
        Some(2) => "2",
        Some(3) => "3",
        Some(4) => "4",
        Some(_) => "5",
    }
}

/// Python `matches_filter` with the Intent's tags, Artists and enabled platforms.
pub(crate) fn matches_filter(mix: &Mix, intent: &Intent) -> bool {
    if mix.rejected {
        return false;
    }
    if intent.platforms.is_empty() || !intent.platforms.contains(&mix.platform) {
        return false;
    }
    if !intent.artist_ids.is_empty() && !intent.artist_ids.contains(&mix.artist_id) {
        return false;
    }
    if intent.tags.is_empty() {
        return true;
    }
    let real: Vec<&String> = intent.tags.iter().filter(|t| t.as_str() != UNTAGGED_TAG).collect();
    if real.is_empty() {
        return mix.tags.is_empty();
    }
    real.iter().any(|t| mix.tags.contains(*t))
}

pub(crate) fn max_budget_seconds(intent: &Intent) -> i64 {
    intent.device_hours.iter().map(|h| h.budget_seconds).max().unwrap_or(0)
}

/// Eligible Releases per star bucket in first-seen bucket order; fresh first, then
/// Played / Skipped, each group shuffled by the seed (Python `eligible_by_bucket`).
fn eligible_by_bucket<'a>(
    mixes: &[&'a Mix],
    intent: &Intent,
    rng: &mut PyRandom,
) -> Vec<(&'static str, Vec<&'a Mix>)> {
    let mut buckets: Vec<(&'static str, Vec<&'a Mix>)> = Vec::new();
    for mix in mixes {
        if !matches_filter(mix, intent) {
            continue;
        }
        let bucket = bucket_for(mix);
        match buckets.iter_mut().find(|(b, _)| *b == bucket) {
            Some((_, list)) => list.push(mix),
            None => buckets.push((bucket, vec![mix])),
        }
    }
    for (_, list) in buckets.iter_mut() {
        let (mut fresh, mut retired): (Vec<&Mix>, Vec<&Mix>) =
            list.iter().copied().partition(|m| !m.played && !m.skipped);
        rng.shuffle(&mut fresh);
        rng.shuffle(&mut retired);
        fresh.append(&mut retired);
        *list = fresh;
    }
    buckets
}

fn weight(intent: &Intent, bucket: &str) -> f64 {
    let d = &intent.distribution;
    match bucket {
        "5" => d.five,
        "4" => d.four,
        "3" => d.three,
        "2" => d.two,
        "1" => d.one,
        _ => d.unrated,
    }
}

fn draw_bucket(
    rng: &mut PyRandom,
    intent: &Intent,
    available: &[(&'static str, Vec<&Mix>)],
) -> Option<&'static str> {
    let live: Vec<(&'static str, f64)> = BUCKETS
        .iter()
        .map(|b| (*b, weight(intent, b)))
        .filter(|(b, w)| *w > 0.0 && available.iter().any(|(ab, list)| ab == b && !list.is_empty()))
        .collect();
    if live.is_empty() {
        return None;
    }
    let total: f64 = live.iter().map(|(_, w)| w).sum();
    let pick = rng.random() * total;
    let mut cumulative = 0.0;
    for (bucket, w) in &live {
        cumulative += w;
        if pick <= cumulative {
            return Some(bucket);
        }
    }
    Some(live[0].0)
}

/// Python `fill_sequence`: surviving entries in order, then draws until the largest Device
/// budget is covered (may overshoot by one Release) or the Catalog runs out.
///
/// `exclude` skips those mix ids from **this** fillup's draw pool first (Drop / Skip / Mark
/// played / Reject same-fillup skip). If the Intent is still under budget after that pool is
/// exhausted, excluded ids that remain filter-eligible (Played / Skipped at the back of their
/// star bucket; Rejected stay out via [`matches_filter`]) are re-admitted into the same fillup's
/// draws so long-budget Assignments do not shrink when the Catalog cannot top up otherwise.
/// No durable exclusion.
pub(crate) fn fill_sequence(
    intent: &Intent,
    state: &CatalogState,
    current: Option<&[SequenceEntry]>,
    exclude: Option<&BTreeSet<Uuid>>,
) -> Vec<SequenceEntry> {
    let mut entries: Vec<SequenceEntry> = Vec::new();
    for entry in current.unwrap_or_default() {
        let Some(mix) = state.mixes.get(&entry.mix_id) else {
            continue;
        };
        if mix.played || mix.skipped || mix.rejected || !matches_filter(mix, intent) {
            continue;
        }
        entries.push(SequenceEntry {
            mix_id: entry.mix_id,
            position: entries.len() as i64,
            bucket: entry.bucket.clone(),
        });
    }
    let mut used: i64 = entries.iter().map(|e| state.mixes[&e.mix_id].duration_seconds).sum();
    let budget = max_budget_seconds(intent);
    if used >= budget {
        return entries;
    }

    let mut rng = PyRandom::new(intent.seed);
    let all: Vec<&Mix> = state.mixes.values().collect();
    let mut available = eligible_by_bucket(&all, intent, &mut rng);
    let kept: BTreeSet<Uuid> = entries.iter().map(|e| e.mix_id).collect();
    for (_, list) in available.iter_mut() {
        list.retain(|m| !kept.contains(&m.id) && exclude.is_none_or(|ex| !ex.contains(&m.id)));
    }
    available.retain(|(_, list)| !list.is_empty());

    draw_until_budget(intent, &mut entries, &mut used, budget, &mut available, &mut rng);

    // Under-budget re-admit: when exclude starved the pool, allow those ids back for this
    // fillup only (Played/Skipped via eligible_by_bucket; Rejected never match the filter).
    if used < budget && exclude.is_some_and(|ex| !ex.is_empty()) {
        let kept: BTreeSet<Uuid> = entries.iter().map(|e| e.mix_id).collect();
        let mut readmit = eligible_by_bucket(&all, intent, &mut rng);
        for (_, list) in readmit.iter_mut() {
            list.retain(|m| !kept.contains(&m.id) && exclude.is_some_and(|ex| ex.contains(&m.id)));
        }
        readmit.retain(|(_, list)| !list.is_empty());
        if !readmit.is_empty() {
            draw_until_budget(intent, &mut entries, &mut used, budget, &mut readmit, &mut rng);
        }
    }
    entries
}

fn draw_until_budget(
    intent: &Intent,
    entries: &mut Vec<SequenceEntry>,
    used: &mut i64,
    budget: i64,
    available: &mut Vec<(&'static str, Vec<&Mix>)>,
    rng: &mut PyRandom,
) {
    while *used < budget {
        let Some(bucket) = draw_bucket(rng, intent, available) else {
            break;
        };
        let slot = available.iter().position(|(b, _)| *b == bucket).expect("drawn bucket is available");
        let mix = available[slot].1.remove(0);
        if available[slot].1.is_empty() {
            available.remove(slot);
        }
        entries.push(SequenceEntry {
            mix_id: mix.id,
            position: entries.len() as i64,
            bucket: bucket.to_string(),
        });
        *used += mix.duration_seconds;
    }
}

/// Python `assign_by_budget`: the prefix of the Sequence until the Device's hours are covered.
pub(crate) fn assign_by_budget(entries: &[SequenceEntry], budget_seconds: i64, state: &CatalogState) -> Vec<Uuid> {
    let mut chosen = Vec::new();
    let mut used = 0;
    for entry in entries {
        chosen.push(entry.mix_id);
        used += state.mixes.get(&entry.mix_id).map_or(0, |m| m.duration_seconds);
        if used >= budget_seconds {
            break;
        }
    }
    chosen
}

/// Python `SequenceProvisioner.needs_rebuild`: missing / empty Assignment while Sequence has
/// entries (Explore seed empty `mix_ids` LWW), orphan mix ids, or under-budget redraw.
pub(crate) fn needs_rebuild(
    intent: &Intent,
    state: &CatalogState,
    include_underfilled: bool,
) -> bool {
    if max_budget_seconds(intent) <= 0 {
        return false;
    }
    let sequence = state.sequences.get(&intent.id);
    let sequence_has_entries = sequence.is_some_and(|s| !s.entries.is_empty());
    if has_orphan_mix_ids(intent, state, sequence) {
        return true;
    }
    for hours in &intent.device_hours {
        match state.assignments.get(&(intent.id, hours.device_id)) {
            None => return true,
            Some(a) if sequence_has_entries && a.mix_ids.is_empty() => return true,
            _ => {}
        }
    }
    // Skip under-budget redraw only when the Sequence already has entries.
    if !include_underfilled && sequence_has_entries {
        return false;
    }
    let duration: i64 = sequence
        .map(|s| {
            s.entries
                .iter()
                .map(|e| state.mixes.get(&e.mix_id).map_or(0, |m| m.duration_seconds))
                .sum()
        })
        .unwrap_or(0);
    if duration >= max_budget_seconds(intent) {
        return false;
    }
    let current_ids: Vec<Uuid> = sequence
        .map(|s| s.entries.iter().map(|e| e.mix_id).collect())
        .unwrap_or_default();
    let rebuilt_ids: Vec<Uuid> = fill_sequence(intent, state, None, None)
        .into_iter()
        .map(|e| e.mix_id)
        .collect();
    rebuilt_ids != current_ids
}

fn has_orphan_mix_ids(
    intent: &Intent,
    state: &CatalogState,
    sequence: Option<&crate::projection::Sequence>,
) -> bool {
    if let Some(sequence) = sequence {
        if sequence.entries.iter().any(|e| !state.mixes.contains_key(&e.mix_id)) {
            return true;
        }
    }
    for hours in &intent.device_hours {
        if let Some(assignment) = state.assignments.get(&(intent.id, hours.device_id)) {
            if assignment.mix_ids.iter().any(|id| !state.mixes.contains_key(id)) {
                return true;
            }
        }
    }
    false
}

/// Full redraw drafts (Python `SequenceProvisioner.provision` / `build_sequence`).
pub(crate) fn rebuild_drafts(state: &CatalogState, intent: &Intent) -> Vec<Draft> {
    fillup_drafts(state, intent, Some(&[]), None)
}

/// Python `SequenceProvisioner.provision_fillup`: `ASSIGNMENT_CLEARED` for Devices no longer
/// in the Intent's hours, a `SEQUENCE_BUILT` (never an empty no-op), then one `ASSIGNMENT_SET`
/// per Device in the hours. `current` defaults to the Catalog Sequence (Drop passes a trimmed one).
/// `exclude` is Drop's same-fillup skip (see [`fill_sequence`]).
pub(crate) fn fillup_drafts(
    state: &CatalogState,
    intent: &Intent,
    current: Option<&[SequenceEntry]>,
    exclude: Option<&BTreeSet<Uuid>>,
) -> Vec<Draft> {
    let existing = state.sequences.get(&intent.id);
    let entries = fill_sequence(
        intent,
        state,
        current.or(existing.map(|s| s.entries.as_slice())),
        exclude,
    );
    drafts_for_entries(state, intent, &entries)
}

/// Durable Drop/Queue place: SEQUENCE_BUILT + assignments for the exact placed/trimmed queue,
/// without budget draws. A deferred fillup tops up afterwards.
pub(crate) fn place_drafts(
    state: &CatalogState,
    intent: &Intent,
    entries: &[SequenceEntry],
) -> Vec<Draft> {
    drafts_for_entries(state, intent, entries)
}

fn drafts_for_entries(state: &CatalogState, intent: &Intent, entries: &[SequenceEntry]) -> Vec<Draft> {
    let existing = state.sequences.get(&intent.id);
    let mut drafts: Vec<Draft> = Vec::new();

    let active: BTreeSet<Uuid> = intent.device_hours.iter().map(|h| h.device_id).collect();
    for (intent_id, device_id) in state.assignments.keys() {
        if *intent_id == intent.id && !active.contains(device_id) {
            drafts.push((
                EventType::AssignmentCleared,
                json!({ "intent_id": intent.id.to_string(), "device_id": device_id.to_string() }),
            ));
        }
    }
    // Do not publish a no-op empty SEQUENCE_BUILT: a later empty build would LWW-wipe a Peer's
    // filled Sequence. Clearing a non-empty Catalog Sequence still emits it.
    // Also skip when the draft matches the Catalog Sequence (avoids rewrite storms on Skip).
    if !entries.is_empty() || existing.is_some_and(|s| !s.entries.is_empty()) {
        let unchanged = existing.is_some_and(|s| sequence_entries_eq(&s.entries, entries));
        if !unchanged {
            drafts.push((
                EventType::SequenceBuilt,
                json!({
                    "intent_id": intent.id.to_string(),
                    "entries": entries.iter().map(|e| json!({
                        "mix_id": e.mix_id.to_string(),
                        "position": e.position,
                        "bucket": e.bucket,
                    })).collect::<Vec<_>>(),
                }),
            ));
        }
    }
    for hours in &intent.device_hours {
        let mix_ids = assign_by_budget(entries, hours.budget_seconds, state);
        let unchanged = state
            .assignments
            .get(&(intent.id, hours.device_id))
            .is_some_and(|a| a.mix_ids == mix_ids && a.budget_seconds == hours.budget_seconds);
        if unchanged {
            continue;
        }
        drafts.push((
            EventType::AssignmentSet,
            json!({
                "intent_id": intent.id.to_string(),
                "device_id": hours.device_id.to_string(),
                "mix_ids": mix_ids.iter().map(Uuid::to_string).collect::<Vec<_>>(),
                "budget_seconds": hours.budget_seconds,
            }),
        ));
    }
    drafts
}

fn sequence_entries_eq(a: &[SequenceEntry], b: &[SequenceEntry]) -> bool {
    a.len() == b.len()
        && a.iter().zip(b.iter()).all(|(left, right)| {
            left.mix_id == right.mix_id
                && left.position == right.position
                && left.bucket == right.bucket
        })
}

/// Python `place_in_sequence`: remove `mix` if present, insert at front or back, reindex.
/// When `at == "front"` and `after_mix_id` is in the Sequence, insert immediately after that
/// id (ADR-0012 front-while-live); unknown anchor falls back to absolute index 0.
pub(crate) fn place_in_sequence(
    entries: &[SequenceEntry],
    mix: &Mix,
    at: &str,
    after_mix_id: Option<Uuid>,
) -> Vec<SequenceEntry> {
    let others: Vec<&SequenceEntry> = entries.iter().filter(|e| e.mix_id != mix.id).collect();
    let placed = SequenceEntry {
        mix_id: mix.id,
        position: 0,
        bucket: bucket_for(mix).to_string(),
    };
    let ordered: Vec<SequenceEntry> = if at == "back" {
        others
            .into_iter()
            .cloned()
            .chain(std::iter::once(placed))
            .collect()
    } else if let Some(anchor) = after_mix_id {
        match others.iter().position(|e| e.mix_id == anchor) {
            Some(i) => {
                let mut out: Vec<SequenceEntry> = others[..i + 1].iter().map(|e| (*e).clone()).collect();
                out.push(placed);
                out.extend(others[i + 1..].iter().map(|e| (*e).clone()));
                out
            }
            None => std::iter::once(placed)
                .chain(others.into_iter().cloned())
                .collect(),
        }
    } else {
        std::iter::once(placed)
            .chain(others.into_iter().cloned())
            .collect()
    };
    ordered
        .into_iter()
        .enumerate()
        .map(|(index, entry)| SequenceEntry {
            mix_id: entry.mix_id,
            position: index as i64,
            bucket: entry.bucket,
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::event::Stamp;

    // Literals read off CPython 3.12 `random.Random(seed)`, not recomputed here.
    #[test]
    fn random_matches_cpython_for_int_seeds() {
        let mut rng = PyRandom::new(42);
        assert_eq!(rng.random(), 0.6394267984578837);
        assert_eq!(rng.random(), 0.025010755222666936);
        assert_eq!(PyRandom::new(0).random_after_shuffle(), (vec![7, 8, 1, 5, 3, 4, 2, 0, 9, 6], 0.3580493746949883));
        assert_eq!(PyRandom::new(7).random_after_shuffle(), (vec![8, 3, 1, 4, 7, 0, 9, 6, 2, 5], 0.9097040631431023));
        // Seeds wider than 32 bits and negative seeds (CPython uses abs()).
        assert_eq!(
            PyRandom::new(123_456_789_012).random_after_shuffle(),
            (vec![2, 8, 5, 7, 9, 3, 1, 4, 0, 6], 0.9453287711260339)
        );
        assert_eq!(PyRandom::new(-5).random_after_shuffle(), (vec![2, 3, 1, 0, 8, 7, 6, 5, 4, 9], 0.6489745531369242));
    }

    impl PyRandom {
        fn random_after_shuffle(mut self) -> (Vec<u32>, f64) {
            let mut items: Vec<u32> = (0..10).collect();
            self.shuffle(&mut items);
            (items, self.random())
        }
    }

    fn mix(id: Uuid, stars: Option<u8>) -> Mix {
        Mix {
            id,
            artist_id: Uuid::nil(),
            platform: "soundcloud".into(),
            platform_id: "p".into(),
            title: "m".into(),
            url: "https://example.com/m".into(),
            duration_seconds: 60,
            size_bytes: None,
            cover_url: None,
            release_year: None,
            kind: "mix".into(),
            tracks: Vec::new(),
            tags: Vec::new(),
            stars,
            rejected: false,
            rejected_at: None,
            played: false,
            skipped: false,
            last_heard_at: None,
            added_at: Stamp::utcnow(),
        }
    }

    fn entry(mix_id: Uuid, position: i64) -> SequenceEntry {
        SequenceEntry {
            mix_id,
            position,
            bucket: "5".into(),
        }
    }

    fn ids(entries: &[SequenceEntry]) -> Vec<Uuid> {
        entries.iter().map(|e| e.mix_id).collect()
    }

    #[test]
    fn place_in_sequence_front_and_back() {
        let (a, b, c) = (Uuid::new_v4(), Uuid::new_v4(), Uuid::new_v4());
        let current = vec![entry(a, 0), entry(b, 1)];
        let placed = mix(c, Some(5));

        let front = place_in_sequence(&current, &placed, "front", None);
        assert_eq!(ids(&front), vec![c, a, b]);
        assert_eq!(front.iter().map(|e| e.position).collect::<Vec<_>>(), vec![0, 1, 2]);

        let back = place_in_sequence(&current, &placed, "back", None);
        assert_eq!(ids(&back), vec![a, b, c]);
    }

    #[test]
    fn place_in_sequence_front_after_mix_id() {
        let (a, b, c) = (Uuid::new_v4(), Uuid::new_v4(), Uuid::new_v4());
        let current = vec![entry(a, 0), entry(b, 1)];
        let placed = mix(c, Some(5));

        let after_current = place_in_sequence(&current, &placed, "front", Some(a));
        assert_eq!(ids(&after_current), vec![a, c, b]);

        let unknown_anchor = place_in_sequence(&current, &placed, "front", Some(Uuid::new_v4()));
        assert_eq!(ids(&unknown_anchor), vec![c, a, b]);
    }

    #[test]
    fn place_in_sequence_moves_existing() {
        let (a, b, c) = (Uuid::new_v4(), Uuid::new_v4(), Uuid::new_v4());
        let current = vec![entry(a, 0), entry(b, 1), entry(c, 2)];

        let to_front = place_in_sequence(&current, &mix(c, Some(5)), "front", None);
        assert_eq!(ids(&to_front), vec![c, a, b]);
        let to_back = place_in_sequence(&current, &mix(a, Some(5)), "back", None);
        assert_eq!(ids(&to_back), vec![b, c, a]);
    }

    fn test_intent(budget_seconds: i64, seed: i64) -> crate::projection::Intent {
        use crate::projection::{DeviceHours, Intent, StarDistribution};
        Intent {
            id: Uuid::parse_str("11111111-1111-4111-8111-111111111111").unwrap(),
            name: "t".into(),
            tags: Vec::new(),
            artist_ids: Vec::new(),
            platforms: vec!["soundcloud".into()],
            distribution: StarDistribution {
                five: 0.0,
                four: 0.0,
                three: 0.0,
                two: 0.0,
                one: 0.0,
                unrated: 1.0,
            },
            seed,
            device_hours: vec![DeviceHours {
                device_id: Uuid::parse_str("22222222-2222-4222-8222-222222222222").unwrap(),
                budget_seconds,
                expires_at: None,
            }],
            created_at: Stamp::utcnow(),
            adhoc: false,
        }
    }

    #[test]
    fn fill_sequence_readmits_excluded_when_under_budget() {
        let a = Uuid::parse_str("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa").unwrap();
        let b = Uuid::parse_str("bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb").unwrap();
        let mut state = CatalogState::default();
        let mut ma = mix(a, None);
        ma.skipped = true;
        state.mixes.insert(a, ma);
        state.mixes.insert(b, mix(b, None));
        let intent = test_intent(120, 1);
        let current = vec![entry(a, 0), entry(b, 1)];
        let exclude = BTreeSet::from([a]);

        // Survivors drop skipped `a`; exclude blocks `a` from phase-1 draws; only `b` (60s)
        // leaves the Intent under a 120s budget → re-admit `a`.
        let filled = fill_sequence(&intent, &state, Some(&current), Some(&exclude));
        assert_eq!(ids(&filled), vec![b, a]);
    }

    #[test]
    fn fill_sequence_keeps_exclude_when_survivors_cover_budget() {
        let a = Uuid::parse_str("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa").unwrap();
        let b = Uuid::parse_str("bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb").unwrap();
        let c = Uuid::parse_str("cccccccc-cccc-4ccc-8ccc-cccccccccccc").unwrap();
        let mut state = CatalogState::default();
        let mut ma = mix(a, None);
        ma.played = true;
        state.mixes.insert(a, ma);
        state.mixes.insert(b, mix(b, None));
        state.mixes.insert(c, mix(c, None));
        let intent = test_intent(120, 1);
        let current = vec![entry(a, 0), entry(b, 1), entry(c, 2)];
        let exclude = BTreeSet::from([a]);

        let filled = fill_sequence(&intent, &state, Some(&current), Some(&exclude));
        assert_eq!(ids(&filled), vec![b, c]);
        assert!(!ids(&filled).contains(&a));
    }

    #[test]
    fn fillup_drafts_skips_unchanged_sequence_and_assignment() {
        use crate::projection::{Assignment, DeviceHours, Intent, Sequence, StarDistribution};

        let intent_id = Uuid::parse_str("11111111-1111-4111-8111-111111111111").unwrap();
        let device_id = Uuid::parse_str("22222222-2222-4222-8222-222222222222").unwrap();
        let mix_a = Uuid::parse_str("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa").unwrap();
        let mix_b = Uuid::parse_str("bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb").unwrap();

        let entries = vec![
            SequenceEntry {
                mix_id: mix_a,
                position: 0,
                bucket: "unrated".into(),
            },
            SequenceEntry {
                mix_id: mix_b,
                position: 1,
                bucket: "unrated".into(),
            },
        ];

        let mut state = CatalogState::default();
        state.mixes.insert(mix_a, mix(mix_a, None));
        state.mixes.insert(mix_b, mix(mix_b, None));
        state.sequences.insert(
            intent_id,
            Sequence {
                intent_id,
                entries: entries.clone(),
                built_at: Stamp::utcnow(),
            },
        );
        state.assignments.insert(
            (intent_id, device_id),
            Assignment {
                intent_id,
                device_id,
                mix_ids: vec![mix_a, mix_b],
                budget_seconds: 120,
            },
        );

        let intent = Intent {
            id: intent_id,
            name: "t".into(),
            tags: Vec::new(),
            artist_ids: Vec::new(),
            platforms: vec!["soundcloud".into()],
            distribution: StarDistribution {
                five: 0.0,
                four: 0.0,
                three: 0.0,
                two: 0.0,
                one: 0.0,
                unrated: 1.0,
            },
            seed: 1,
            device_hours: vec![DeviceHours {
                device_id,
                budget_seconds: 120,
                expires_at: None,
            }],
            created_at: Stamp::utcnow(),
            adhoc: false,
        };

        let drafts = fillup_drafts(&state, &intent, Some(&entries), None);
        assert!(
            drafts.is_empty(),
            "unchanged fillup must emit no Events, got {drafts:?}"
        );

        let mut intent2 = intent.clone();
        intent2.device_hours[0].budget_seconds = 60;
        let drafts2 = fillup_drafts(&state, &intent2, Some(&entries), None);
        assert!(
            drafts2
                .iter()
                .any(|(t, _)| *t == EventType::AssignmentSet),
            "budget change must emit ASSIGNMENT_SET: {drafts2:?}"
        );
        assert!(
            drafts2
                .iter()
                .all(|(t, _)| *t != EventType::SequenceBuilt),
            "sequence unchanged: {drafts2:?}"
        );
    }
}
