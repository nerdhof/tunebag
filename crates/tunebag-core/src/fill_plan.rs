//! Fill plan: the pure half of Cache fill. It chooses what to fetch next (urgency order,
//! actionable gating) and owns the one origin decision (preferred-origin / Metered /
//! Fill now / Fill all). No I/O, locks or threads: Cache fill probes, copies and fetches.

use std::collections::BTreeSet;

use uuid::Uuid;

use crate::projection::{CatalogState, Mix};

/// What the planner knows about one live Peer: no handle, no I/O.
#[derive(Clone, Copy)]
pub(crate) struct PeerView {
    pub(crate) device_id: Uuid,
    pub(crate) priority: i64,
}

/// Session inputs of the origin decision.
#[derive(Clone, Copy)]
pub(crate) struct OriginPolicy {
    /// SKU / session flag: when false, never fetch from origin.
    pub(crate) origin_fetch: bool,
    pub(crate) metered: bool,
    pub(crate) current_mix_id: Option<Uuid>,
    /// Fill now: this Intent ignores Metered and preferred-origin wait.
    pub(crate) override_intent_id: Option<Uuid>,
    /// Fill all.
    pub(crate) override_all_intents: bool,
}

impl OriginPolicy {
    fn overrides(&self, intent_id: Uuid) -> bool {
        self.override_all_intents || self.override_intent_id == Some(intent_id)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum OriginDecision {
    Fetch,
    Off,
    /// Metered, and outside the current + next allowlist.
    MeteredWait,
    /// A higher-priority live Peer is assigned this Release and should origin-fetch it.
    PreferredPeerWait,
}

impl OriginDecision {
    /// May a Release already being worked use origin (fallback behind a Peer copy, recheck,
    /// metered cancel)? Preferred-peer wait only holds back an origin-only fetch (product
    /// call 2026-12-25: B); MeteredWait still blocks.
    pub(crate) fn allows_origin_in_flight(self) -> bool {
        matches!(self, Self::Fetch | Self::PreferredPeerWait)
    }
}

/// Which slot pool a fetch draws from.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Lane {
    Peer,
    Origin,
}

pub(crate) struct FillAction {
    pub(crate) candidate: Candidate,
    pub(crate) lane: Lane,
    /// Origin may be used (the only source, or the fallback after a Peer copy).
    pub(crate) origin_allowed: bool,
}

/// One snapshot of the inputs a fill decision reads.
pub(crate) struct FillPlan<'a> {
    pub(crate) state: &'a CatalogState,
    pub(crate) local_device_id: Uuid,
    pub(crate) peers: &'a [PeerView],
    pub(crate) policy: OriginPolicy,
}

/// Releases of `missing` to HEAD probe: the ones no live Peer has already announced.
pub(crate) fn needs_probe<'m>(
    state: &CatalogState,
    peers: &[PeerView],
    missing: &'m [Candidate],
) -> Vec<&'m Mix> {
    missing
        .iter()
        .map(|c| &c.mix)
        .filter(|mix| !mix.rejected && !announced_by_any(state, mix.id, peers))
        .collect()
}

fn announced_by_any(state: &CatalogState, mix_id: Uuid, peers: &[PeerView]) -> bool {
    peers
        .iter()
        .any(|p| announced_holder(state, mix_id, p.device_id))
}

impl FillPlan<'_> {
    /// The actionable Releases of `missing`, in the same order. `probed` holds the ids some
    /// live Peer answered a HEAD probe for with a complete File.
    pub(crate) fn actions(
        &self,
        missing: Vec<Candidate>,
        probed: &BTreeSet<Uuid>,
    ) -> Vec<FillAction> {
        missing
            .into_iter()
            .filter_map(|candidate| {
                let mix_id = candidate.mix.id;
                if candidate.mix.rejected {
                    return None;
                }
                let supplied =
                    probed.contains(&mix_id) || announced_by_any(self.state, mix_id, self.peers);
                let decision = self.origin_decision(candidate.intent_id, mix_id);
                if !supplied && decision != OriginDecision::Fetch {
                    return None;
                }
                Some(FillAction {
                    candidate,
                    lane: if supplied { Lane::Peer } else { Lane::Origin },
                    origin_allowed: decision.allows_origin_in_flight(),
                })
            })
            .collect()
    }

    /// The one origin decision.
    pub(crate) fn origin_decision(&self, intent_id: Uuid, mix_id: Uuid) -> OriginDecision {
        if !self.policy.origin_fetch {
            return OriginDecision::Off;
        }
        if self.policy.metered
            && !self.policy.overrides(intent_id)
            && !self.metered_allowlist_includes(intent_id, mix_id)
        {
            return OriginDecision::MeteredWait;
        }
        let preferred = preferred_origin_device_id(
            self.state,
            self.local_device_id,
            self.peers,
            intent_id,
            mix_id,
        );
        if !self.policy.overrides(intent_id)
            && preferred.is_some_and(|id| id != self.local_device_id)
        {
            return OriginDecision::PreferredPeerWait;
        }
        OriginDecision::Fetch
    }

    /// The gate for a worker already running: it serves every Intent that assigns the
    /// Release, so any one of them may allow origin.
    pub(crate) fn any_intent_allows_origin_in_flight(&self, mix_id: Uuid) -> bool {
        self.state.intents.keys().any(|&intent_id| {
            assignment_includes(self.state, intent_id, mix_id, self.local_device_id)
                && self.origin_decision(intent_id, mix_id).allows_origin_in_flight()
        })
    }

    /// Metered allows the current Release and the next one in this Intent's Assignment.
    fn metered_allowlist_includes(&self, intent_id: Uuid, mix_id: Uuid) -> bool {
        let Some(assignment) = self
            .state
            .assignments
            .get(&(intent_id, self.local_device_id))
        else {
            return false;
        };
        let index = self
            .policy
            .current_mix_id
            .and_then(|current| assignment.mix_ids.iter().position(|id| *id == current))
            .unwrap_or(0);
        assignment
            .mix_ids
            .iter()
            .skip(index)
            .take(2)
            .any(|id| *id == mix_id)
    }
}

/// One missing Release of this Device's Assignment.
#[derive(Clone)]
pub(crate) struct Candidate {
    urgency: f64,
    intent_key: String,
    index: usize,
    pub(crate) intent_id: Uuid,
    pub(crate) mix: Mix,
}

/// This Device's assigned Releases still wanted by the pass, soonest-needed first.
/// Urgency is the playing time assigned ahead of a Release within its Intent, so
/// skipped (cached / attempted / in-flight) Releases still count.
pub(crate) fn missing_releases(
    state: &CatalogState,
    local_device_id: Uuid,
    mut skip: impl FnMut(Uuid, &Mix) -> bool,
) -> Vec<Candidate> {
    let mut missing = Vec::new();
    for intent in state.intents.values() {
        let Some(assignment) = state.assignments.get(&(intent.id, local_device_id)) else {
            continue;
        };
        let mut offset = 0.0;
        for (index, mix_id) in assignment.mix_ids.iter().enumerate() {
            let Some(mix) = state.mixes.get(mix_id) else {
                continue;
            };
            let urgency = offset;
            offset += mix.duration_seconds as f64;
            if skip(intent.id, mix) {
                continue;
            }
            missing.push(Candidate {
                urgency,
                intent_key: intent.id.to_string(),
                index,
                intent_id: intent.id,
                mix: mix.clone(),
            });
        }
    }
    missing.sort_by(|a, b| {
        a.urgency
            .total_cmp(&b.urgency)
            .then_with(|| a.intent_key.cmp(&b.intent_key))
            .then_with(|| a.index.cmp(&b.index))
    });
    missing
}

/// Peer indices to try a copy from: announced live holders first (by device priority), then
/// the remaining live Peers in their given order.
pub(crate) fn copy_order(state: &CatalogState, mix_id: Uuid, peers: &[PeerView]) -> Vec<usize> {
    let mut order: Vec<usize> = (0..peers.len()).collect();
    order.sort_by_cached_key(|&i| {
        let peer = &peers[i];
        if announced_holder(state, mix_id, peer.device_id) {
            (false, peer.priority, peer.device_id.to_string())
        } else {
            (true, 0, String::new())
        }
    });
    order
}

/// After this Device fetched a Release: indices of live Peers to nudge because they were
/// waiting for it to (preferred origin).
pub(crate) fn peers_waiting_on_us(
    state: &CatalogState,
    local_device_id: Uuid,
    peers: &[PeerView],
    intent_id: Uuid,
    mix_id: Uuid,
) -> Vec<usize> {
    if preferred_origin_device_id(state, local_device_id, peers, intent_id, mix_id)
        != Some(local_device_id)
    {
        return Vec::new();
    }
    (0..peers.len())
        .filter(|&i| assignment_includes(state, intent_id, mix_id, peers[i].device_id))
        .collect()
}

/// Catalog cache presence says `device_id` holds the Release.
pub(crate) fn announced_holder(state: &CatalogState, mix_id: Uuid, device_id: Uuid) -> bool {
    state.cache_holders.get(&(mix_id, device_id)) == Some(&true)
}

fn assignment_includes(
    state: &CatalogState,
    intent_id: Uuid,
    mix_id: Uuid,
    device_id: Uuid,
) -> bool {
    state
        .assignments
        .get(&(intent_id, device_id))
        .is_some_and(|a| a.mix_ids.contains(&mix_id))
}

/// Lowest priority number among this Device and the live Peers assigned the Release.
fn preferred_origin_device_id(
    state: &CatalogState,
    local_device_id: Uuid,
    peers: &[PeerView],
    intent_id: Uuid,
    mix_id: Uuid,
) -> Option<Uuid> {
    let local = PeerView {
        device_id: local_device_id,
        priority: state
            .devices
            .get(&local_device_id)
            .map_or(100, |d| d.priority),
    };
    std::iter::once(local)
        .chain(peers.iter().copied())
        .filter(|p| assignment_includes(state, intent_id, mix_id, p.device_id))
        .min_by_key(|p| (p.priority, p.device_id.to_string()))
        .map(|p| p.device_id)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::event::Stamp;
    use crate::projection::{Assignment, Device, Intent, StarDistribution};

    /// A local Device (priority 100) and nothing else; tests add what they need.
    struct World {
        state: CatalogState,
        local: Uuid,
    }

    impl World {
        fn new() -> Self {
            let local = Uuid::new_v4();
            let state = CatalogState {
                local_device_id: Some(local),
                ..CatalogState::default()
            };
            let mut world = Self { state, local };
            world.device(local, 100);
            world
        }

        fn device(&mut self, id: Uuid, priority: i64) {
            self.state.devices.insert(
                id,
                Device {
                    id,
                    name: format!("dev-{id}"),
                    public_key_pem: String::new(),
                    priority,
                    paired_at: Stamp::utcnow(),
                    tls_cert_fingerprint: None,
                    tls_cert_pem: None,
                },
            );
        }

        fn mix(&mut self, duration_seconds: i64) -> Uuid {
            let id = Uuid::new_v4();
            self.state.mixes.insert(
                id,
                Mix {
                    id,
                    artist_id: Uuid::new_v4(),
                    platform: "soundcloud".into(),
                    platform_id: "p".into(),
                    title: "mix".into(),
                    url: "https://example.com/mix".into(),
                    duration_seconds,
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
                    added_at: Stamp::utcnow(),
                },
            );
            id
        }

        /// An Intent with a fixed id, so equal-urgency ties are deterministic.
        fn intent(&mut self, id: u128) -> Uuid {
            let id = Uuid::from_u128(id);
            self.state.intents.insert(
                id,
                Intent {
                    id,
                    name: "listen".into(),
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
                    device_hours: Vec::new(),
                    seed: 1,
                    created_at: Stamp::utcnow(),
                    adhoc: false,
                },
            );
            id
        }

        fn assign(&mut self, intent_id: Uuid, device_id: Uuid, mix_ids: &[Uuid]) {
            self.state.assignments.insert(
                (intent_id, device_id),
                Assignment {
                    intent_id,
                    device_id,
                    mix_ids: mix_ids.to_vec(),
                    budget_seconds: 3600,
                },
            );
        }
    }

    fn ids(candidates: &[Candidate]) -> Vec<Uuid> {
        candidates.iter().map(|c| c.mix.id).collect()
    }

    fn unmetered() -> OriginPolicy {
        OriginPolicy {
            origin_fetch: true,
            metered: false,
            current_mix_id: None,
            override_intent_id: None,
            override_all_intents: false,
        }
    }

    fn metered(current_mix_id: Option<Uuid>) -> OriginPolicy {
        OriginPolicy {
            metered: true,
            current_mix_id,
            ..unmetered()
        }
    }

    /// `(Release, lane, origin allowed)` per action, with nothing held by probe.
    fn actions(world: &World, peers: &[PeerView], policy: OriginPolicy) -> Vec<(Uuid, Lane, bool)> {
        probed_actions(world, peers, policy, &[])
    }

    fn probed_actions(
        world: &World,
        peers: &[PeerView],
        policy: OriginPolicy,
        held: &[Uuid],
    ) -> Vec<(Uuid, Lane, bool)> {
        let plan = FillPlan {
            state: &world.state,
            local_device_id: world.local,
            peers,
            policy,
        };
        let missing = missing_releases(&world.state, world.local, |_, _| false);
        plan.actions(missing, &held.iter().copied().collect())
            .into_iter()
            .map(|a| (a.candidate.mix.id, a.lane, a.origin_allowed))
            .collect()
    }

    /// A second Device with `priority` and the same Assignment as this one.
    fn peer_assigned(world: &mut World, priority: i64, intent: Uuid, mix_ids: &[Uuid]) -> PeerView {
        let device_id = Uuid::new_v4();
        world.device(device_id, priority);
        world.assign(intent, device_id, mix_ids);
        PeerView {
            device_id,
            priority,
        }
    }

    #[test]
    fn a_preferred_live_peer_is_waited_for_until_overridden() {
        let mut world = World::new();
        let mix = world.mix(60);
        let intent = world.intent(1);
        world.assign(intent, world.local, &[mix]);
        let better = peer_assigned(&mut world, 50, intent, &[mix]);
        let worse = peer_assigned(&mut world, 200, intent, &[mix]);
        let origin = vec![(mix, Lane::Origin, true)];

        assert_eq!(actions(&world, &[better], unmetered()), vec![]);
        assert_eq!(actions(&world, &[worse], unmetered()), origin);
        assert_eq!(actions(&world, &[], unmetered()), origin);
        let fill_now = OriginPolicy {
            override_intent_id: Some(intent),
            ..unmetered()
        };
        assert_eq!(actions(&world, &[better], fill_now), origin);
        let fill_all = OriginPolicy {
            override_all_intents: true,
            ..unmetered()
        };
        assert_eq!(actions(&world, &[better], fill_all), origin);
    }

    #[test]
    fn origin_fetch_off_beats_every_override() {
        let mut world = World::new();
        let mix = world.mix(60);
        let intent = world.intent(1);
        world.assign(intent, world.local, &[mix]);
        let off = OriginPolicy {
            origin_fetch: false,
            override_all_intents: true,
            ..unmetered()
        };
        assert_eq!(actions(&world, &[], off), vec![]);
    }

    #[test]
    fn peer_supply_is_actionable_whatever_the_origin_decision() {
        let mut world = World::new();
        let (announced, probed, neither) = (world.mix(60), world.mix(60), world.mix(60));
        let intent = world.intent(1);
        world.assign(intent, world.local, &[announced, probed, neither]);
        let peer = peer_assigned(&mut world, 200, intent, &[]);
        world
            .state
            .cache_holders
            .insert((announced, peer.device_id), true);
        let no_origin = OriginPolicy {
            origin_fetch: false,
            ..unmetered()
        };

        assert_eq!(
            probed_actions(&world, &[peer], no_origin, &[probed]),
            vec![(announced, Lane::Peer, false), (probed, Lane::Peer, false)]
        );
        // An announcement from a Device that is not live is not supply.
        assert_eq!(actions(&world, &[], no_origin), vec![]);
    }

    /// Preferred-origin wait stops an origin-only fetch, not the origin fallback behind a
    /// Peer copy (product call 2026-12-25: B). Metered still stops both.
    #[test]
    fn origin_fallback_behind_a_peer_copy_ignores_preferred_wait_but_not_metered() {
        let mut world = World::new();
        let (current, next, far) = (world.mix(60), world.mix(60), world.mix(60));
        let intent = world.intent(1);
        world.assign(intent, world.local, &[current, next, far]);
        let better = peer_assigned(&mut world, 50, intent, &[current, far]);

        assert_eq!(
            probed_actions(&world, &[better], unmetered(), &[current]),
            vec![(current, Lane::Peer, true), (next, Lane::Origin, true)]
        );
        assert_eq!(
            probed_actions(&world, &[better], metered(None), &[far]),
            vec![(next, Lane::Origin, true), (far, Lane::Peer, false)]
        );
    }

    #[test]
    fn rejected_releases_are_never_actionable() {
        let mut world = World::new();
        let mix = world.mix(60);
        let intent = world.intent(1);
        world.assign(intent, world.local, &[mix]);
        world.state.mixes.get_mut(&mix).unwrap().rejected = true;
        assert_eq!(probed_actions(&world, &[], unmetered(), &[mix]), vec![]);
    }

    #[test]
    fn only_unannounced_unrejected_releases_need_a_probe() {
        let mut world = World::new();
        let (announced, unknown, rejected) = (world.mix(60), world.mix(60), world.mix(60));
        let intent = world.intent(1);
        world.assign(intent, world.local, &[announced, unknown, rejected]);
        world.state.mixes.get_mut(&rejected).unwrap().rejected = true;
        let peer = peer_assigned(&mut world, 200, intent, &[]);
        world
            .state
            .cache_holders
            .insert((announced, peer.device_id), true);

        let missing = missing_releases(&world.state, world.local, |_, _| false);
        let probe: Vec<Uuid> = needs_probe(&world.state, &[peer], &missing)
            .iter()
            .map(|m| m.id)
            .collect();
        assert_eq!(probe, vec![unknown]);
    }

    #[test]
    fn copy_order_puts_announced_holders_first_by_priority() {
        let mut world = World::new();
        let mix = world.mix(60);
        let peers = [10, 80, 20, 5].map(|priority| PeerView {
            device_id: Uuid::new_v4(),
            priority,
        });
        world
            .state
            .cache_holders
            .insert((mix, peers[1].device_id), true);
        world
            .state
            .cache_holders
            .insert((mix, peers[2].device_id), true);
        // Holder with priority 20, holder with priority 80, then non-holders as given.
        assert_eq!(copy_order(&world.state, mix, &peers), vec![2, 1, 0, 3]);
    }

    #[test]
    fn only_the_preferred_origin_device_nudges_the_peers_waiting_on_it() {
        let mut world = World::new();
        let mix = world.mix(60);
        let intent = world.intent(1);
        world.assign(intent, world.local, &[mix]);
        let waiting = peer_assigned(&mut world, 200, intent, &[mix]);
        let unrelated = peer_assigned(&mut world, 200, intent, &[]);
        let better = peer_assigned(&mut world, 50, intent, &[mix]);

        let nudge =
            |peers: &[PeerView]| peers_waiting_on_us(&world.state, world.local, peers, intent, mix);
        assert_eq!(nudge(&[unrelated, waiting]), vec![1]);
        assert_eq!(nudge(&[waiting, better]), Vec::<usize>::new());
    }

    #[test]
    fn metered_origin_is_current_and_next_until_overridden() {
        let mut world = World::new();
        let (m0, m1, m2) = (world.mix(60), world.mix(60), world.mix(60));
        let intent = world.intent(1);
        world.assign(intent, world.local, &[m0, m1, m2]);
        let origin = |mix| (mix, Lane::Origin, true);

        let held_back = metered(Some(m1));
        assert_eq!(
            actions(&world, &[], held_back),
            vec![origin(m1), origin(m2)]
        );
        // No current Release in this Assignment: count from its head.
        assert_eq!(
            actions(&world, &[], metered(None)),
            vec![origin(m0), origin(m1)]
        );

        let everything = vec![origin(m0), origin(m1), origin(m2)];
        assert_eq!(actions(&world, &[], unmetered()), everything);
        let fill_now = OriginPolicy {
            override_intent_id: Some(intent),
            ..held_back
        };
        assert_eq!(actions(&world, &[], fill_now), everything);
        let fill_all = OriginPolicy {
            override_all_intents: true,
            ..held_back
        };
        assert_eq!(actions(&world, &[], fill_all), everything);
        let other_intent = OriginPolicy {
            override_intent_id: Some(Uuid::new_v4()),
            ..held_back
        };
        assert_eq!(
            actions(&world, &[], other_intent),
            vec![origin(m1), origin(m2)]
        );
    }

    #[test]
    fn missing_releases_are_ordered_soonest_needed_across_intents() {
        let mut world = World::new();
        let (long, after_long) = (world.mix(600), world.mix(60));
        let (short, after_short) = (world.mix(60), world.mix(60));
        let first = world.intent(1);
        let second = world.intent(2);
        world.assign(first, world.local, &[long, after_long]);
        world.assign(second, world.local, &[short, after_short]);

        let all = missing_releases(&world.state, world.local, |_, _| false);
        assert_eq!(ids(&all), vec![long, short, after_short, after_long]);

        // A skipped (cached / attempted) Release still counts toward later urgency.
        let rest = missing_releases(&world.state, world.local, |_, mix| mix.id == long);
        assert_eq!(ids(&rest), vec![short, after_short, after_long]);
    }
}
