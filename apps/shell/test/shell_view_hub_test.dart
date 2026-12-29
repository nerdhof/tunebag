import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

({FakeDeviceCoreClient core, ShellViewHub hub}) rig({
  bool Function(ShellSection)? focused,
}) {
  final core = FakeDeviceCoreClient();
  final hub = ShellViewHub(core: core, isEditorFocused: focused);
  addTearDown(hub.dispose);
  return (core: core, hub: hub);
}

void main() {
  group('soft bus intake', () {
    test('deferHeavySoftRefresh skips soft mixes/cache until allowed', () async {
      final r = rig();
      await r.hub.attach();
      r.hub.deferHeavySoftRefresh();

      r.core.emitSectionNotice('mixes');
      r.core.emitSectionNotice('cache');
      r.core.emitSectionNotice('peers');
      await settle();

      expect(r.core.snapshotPulls, ['peers']);
      r.hub.allowHeavySoftRefresh();
      r.core.emitSectionNotice('mixes');
      await settle();
      expect(r.core.snapshotPulls, ['peers', 'mixes']);
    });

    test('soft cache pulls are rate-limited', () async {
      final r = rig();
      await r.hub.attach();

      r.core.emitSectionNotice('cache');
      await settle();
      r.core.emitSectionNotice('cache');
      await settle();

      expect(r.core.snapshotPulls, ['cache']);
    });

    test('section id push pulls the snapshot and soft-applies it', () async {
      final r = rig();
      r.core.snapshotHooks['mixes'] = () async => {
            'mixes': [
              {'id': 'a', 'title': 'Peer synced'},
            ],
          };
      final events = <HubViewEvent>[];
      r.hub.subscribe(ShellSection.mixes).listen(events.add);
      await r.hub.attach();

      r.core.emitSectionNotice('mixes');
      await settle();

      expect(r.hub.view(ShellSection.mixes).snapshot?['mixes'], hasLength(1));
      expect(events.single.cause, HubViewCause.replaceSoft);
      expect(events.single.paint, HubPaintMode.full);
      expect(r.core.snapshotPulls, ['mixes']);
    });

    test('pushes only refetch the affected section', () async {
      final r = rig();
      await r.hub.attach();

      r.core.emitSectionNotice('peers');
      await settle();

      expect(r.core.snapshotPulls, ['peers']);
      expect(r.hub.view(ShellSection.mixes).snapshot, isNull);
      expect(r.hub.view(ShellSection.peers).snapshot, isNotNull);
    });

    test('every pushed section id maps to its Device snapshot pull', () async {
      final r = rig();
      r.core.intentSummaries = [const IntentSummary(id: 'i1', name: 'One')];
      await r.hub.attach();

      for (final id in const [
        'mixes',
        'playlog',
        'intents',
        'peers',
        'cache',
        'activity',
        'pairing_session',
        'player',
      ]) {
        r.core.emitSectionNotice(id);
      }
      await settle();

      expect(
        r.core.snapshotPulls.toSet(),
        {
          'mixes',
          'playlog',
          'intents',
          'peers',
          'cache',
          'activity',
          'pairing_session',
          'player',
        },
      );
    });

    test('unknown section ids are ignored', () async {
      final r = rig();
      await r.hub.attach();

      r.core.emitSectionNotice('not_a_section');
      await settle();

      expect(r.core.snapshotPulls, isEmpty);
    });

    test('playlog and player pull scoped to the playback intent', () async {
      final r = rig();
      r.core.intentSummaries = [
        const IntentSummary(id: 'i1', name: 'One'),
        const IntentSummary(id: 'i2', name: 'Two'),
      ];
      await r.hub.attach();

      await r.hub.requestRefresh(ShellSection.playlog, ApplyStrength.soft);
      expect(r.core.playlogIntentIds.last, 'i1');

      r.hub.playbackIntentId = 'i2';
      await r.hub.requestRefresh(ShellSection.playlog, ApplyStrength.soft);
      await r.hub.requestRefresh(ShellSection.player, ApplyStrength.soft);
      expect(r.core.playlogIntentIds.last, 'i2');
      expect(r.core.playerIntentIds.last, 'i2');
    });

    test('pull failure is reported on errors and keeps confirmed state',
        () async {
      final r = rig();
      await r.hub.attach();
      r.hub.applySection(
        ShellSection.mixes,
        {
          'mixes': ['old']
        },
        strength: ApplyStrength.hard,
      );
      r.core.snapshotHooks['mixes'] = () async => throw StateError('boom');
      final errors = <Object>[];
      r.hub.errors.listen(errors.add);

      r.core.emitSectionNotice('mixes');
      await settle();

      expect(errors.single, isA<StateError>());
      expect(r.hub.view(ShellSection.mixes).snapshot?['mixes'], ['old']);
    });

    test('malformed host push surfaces on errors, hub keeps listening',
        () async {
      final r = rig();
      await r.hub.attach();
      final errors = <Object>[];
      r.hub.errors.listen(errors.add);

      r.core.emitNoticeError(const FormatException('bad'));
      r.core.emitSectionNotice('mixes');
      await settle();

      expect(errors.single, isA<FormatException>());
      expect(r.core.snapshotPulls, ['mixes']);
    });

    test('dispose cancels the notice subscription', () async {
      final r = rig();
      await r.hub.attach();
      expect(r.core.noticeListenerCount, 1);

      await r.hub.dispose();

      expect(r.core.noticeListenerCount, 0);
    });

    test('attach is re-callable (host restart) without double listening',
        () async {
      final r = rig();
      await r.hub.attach();
      await r.hub.attach();

      expect(r.core.noticeListenerCount, 1);
      r.core.emitSectionNotice('mixes');
      await settle();
      expect(r.core.snapshotPulls, ['mixes']);
    });
  });

  group('fetch coalescing', () {
    test('overlapping notices for one section share one rerun', () async {
      final r = rig();
      var calls = 0;
      final gates = <Completer<void>>[];
      r.core.snapshotHooks['cache'] = () async {
        calls++;
        final gate = Completer<void>();
        gates.add(gate);
        await gate.future;
        return {'n': calls};
      };
      await r.hub.attach();

      for (var i = 0; i < 5; i++) {
        r.core.emitSectionNotice('cache');
      }
      await settle();
      expect(calls, 1);

      gates[0].complete();
      await settle();
      expect(calls, 2);
      gates[1].complete();
      await settle();

      expect(calls, 2, reason: 'burst coalesces to one follow-up pull');
      expect(r.hub.view(ShellSection.cache).snapshot?['n'], 2);
    });

    test('hard request during an in-flight soft pull refetches as hard',
        () async {
      final r = rig();
      final gates = <Completer<void>>[];
      r.core.snapshotHooks['mixes'] = () async {
        final gate = Completer<void>();
        gates.add(gate);
        await gate.future;
        return {'mixes': []};
      };
      final causes = <HubViewCause>[];
      r.hub.subscribe(ShellSection.mixes).listen((e) => causes.add(e.cause));

      unawaited(r.hub.requestRefresh(ShellSection.mixes, ApplyStrength.soft));
      final hard = r.hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      await settle();
      gates[0].complete();
      await settle();
      gates[1].complete();
      await hard;

      expect(causes, [HubViewCause.replaceSoft, HubViewCause.replaceHard]);
    });
  });

  group('hard apply and mutation path', () {
    test('successful mutation hard-applies the section and clears its pending',
        () async {
      final r = rig();
      r.core.snapshotHooks['mixes'] = () async => {
            'mixes': [
              {'id': 'a', 'stars': 5},
            ],
          };
      final causes = <HubViewCause>[];
      r.hub.subscribe(ShellSection.mixes).listen((e) => causes.add(e.cause));

      await r.hub.runPending<void>(
        section: ShellSection.mixes,
        entityId: 'a',
        verb: HubVerb.rate,
        value: 5,
        invoke: () => r.core.mixRate('a', 5),
        awaitRefresh: true,
      );

      expect(causes, [HubViewCause.pending, HubViewCause.replaceHard]);
      final view = r.hub.view(ShellSection.mixes);
      expect(view.pending, isEmpty);
      expect(view.snapshot?['mixes'], hasLength(1));
    });

    test('mutation can request hard refresh of several sections', () async {
      final r = rig();
      r.core.intentSummaries = [const IntentSummary(id: 'i1', name: 'One')];

      await r.hub.runMutation<void>(
        invoke: () async {},
        hardSections: [ShellSection.mixes, ShellSection.playlog],
      );

      expect(r.core.snapshotPulls.toSet(), {'mixes', 'playlog'});
      expect(r.hub.view(ShellSection.playlog).snapshot, isNotNull);
    });

    test('awaitRefresh false returns before hard pulls finish', () async {
      final r = rig();
      r.core.intentSummaries = [const IntentSummary(id: 'i1', name: 'One')];
      final gate = Completer<void>();
      r.core.snapshotHooks['playlog'] = () async {
        await gate.future;
        return <String, dynamic>{'rows': []};
      };

      var invokeDone = false;
      final mutation = r.hub.runMutation<void>(
        invoke: () async {
          invokeDone = true;
        },
        hardSections: const [ShellSection.playlog],
        awaitRefresh: false,
      );
      await mutation;
      expect(invokeDone, isTrue);
      expect(r.hub.view(ShellSection.playlog).snapshot, isNull);

      gate.complete();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(r.hub.view(ShellSection.playlog).snapshot, isNotNull);
    });

    test('hard apply paints full even with a focused editor', () async {
      final r = rig(focused: (_) => true);
      final events = <HubViewEvent>[];
      r.hub.subscribe(ShellSection.mixes).listen(events.add);

      await r.hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);

      expect(events.single.cause, HubViewCause.replaceHard);
      expect(events.single.paint, HubPaintMode.full);
    });
  });

  group('soft apply with focused editor', () {
    test('paints pendingOnly (no full remount) but still updates confirmed',
        () async {
      final r = rig(focused: (s) => s == ShellSection.mixes);
      r.core.snapshotHooks['mixes'] = () async => {
            'mixes': [
              {'id': 'peer-row'},
            ],
          };
      final events = <HubViewEvent>[];
      r.hub.subscribe(ShellSection.mixes).listen(events.add);
      await r.hub.attach();

      r.core.emitSectionNotice('mixes');
      await settle();

      expect(events.single.cause, HubViewCause.replaceSoft);
      expect(events.single.paint, HubPaintMode.pendingOnly);
      expect(r.hub.view(ShellSection.mixes).snapshot?['mixes'], hasLength(1));
    });

    test('focus in another section does not downgrade paint', () async {
      final r = rig(focused: (s) => s == ShellSection.intents);
      final events = <HubViewEvent>[];
      r.hub.subscribe(ShellSection.mixes).listen(events.add);

      await r.hub.requestRefresh(ShellSection.mixes, ApplyStrength.soft);

      expect(events.single.paint, HubPaintMode.full);
    });
  });

  group('pending overlay', () {
    test('Rate / Reject / Un-reject / Drop pending are keyed by verb', () {
      final r = rig();

      r.hub.setPending(ShellSection.mixes, 'a', HubVerb.rate, 4);
      r.hub.setPending(ShellSection.mixes, 'a', HubVerb.reject, true);
      r.hub.setPending(ShellSection.mixes, 'a', HubVerb.unreject, true);
      r.hub.setPending(ShellSection.playlog, 'a', HubVerb.drop, true);

      final mixes = r.hub.view(ShellSection.mixes).pending;
      expect(mixes.map((p) => p.verb).toSet(), {
        HubVerb.rate,
        HubVerb.reject,
        HubVerb.unreject,
      });
      expect(
          r.hub.view(ShellSection.playlog).pending.single.verb, HubVerb.drop);
    });

    test('pending on the same entity does not clobber across verbs', () {
      final r = rig();
      r.hub.setPending(ShellSection.mixes, 'a', HubVerb.rate, 4);
      r.hub.setPending(ShellSection.mixes, 'a', HubVerb.reject, true);

      r.hub.dropPending(ShellSection.mixes, 'a', HubVerb.reject);

      final left = r.hub.view(ShellSection.mixes).pending;
      expect(left.single.verb, HubVerb.rate);
      expect(left.single.value, 4);
    });

    test('pending publishes pendingOnly and never full-remounts', () {
      final r = rig();
      final events = <HubViewEvent>[];
      r.hub.subscribe(ShellSection.mixes).listen(events.add);

      r.hub.setPending(ShellSection.mixes, 'a', HubVerb.rate, 3);
      r.hub.dropPending(ShellSection.mixes, 'a', HubVerb.rate);

      expect(events.map((e) => e.cause), [
        HubViewCause.pending,
        HubViewCause.pending,
      ]);
      expect(events.every((e) => e.paint == HubPaintMode.pendingOnly), isTrue);
      expect(events.first.entityId, 'a');
    });

    test('invoke failure drops that pending entry and rethrows', () async {
      final r = rig();
      r.hub.setPending(ShellSection.mixes, 'b', HubVerb.rate, 2);

      await expectLater(
        r.hub.runPending<void>(
          section: ShellSection.mixes,
          entityId: 'a',
          verb: HubVerb.reject,
          invoke: () async => throw StateError('write failed'),
        ),
        throwsA(isA<StateError>()),
      );

      final left = r.hub.view(ShellSection.mixes).pending;
      expect(left.map((p) => '${p.entityId}/${p.verb.name}'), ['b/rate']);
      expect(r.core.snapshotPulls, isEmpty, reason: 'no hard refresh on fail');
    });

    test('drop pending clears when the section hard-applies', () async {
      final r = rig();
      r.hub.setPending(ShellSection.playlog, 'x', HubVerb.drop, true);
      r.core.intentSummaries = [const IntentSummary(id: 'i1', name: 'One')];

      await r.hub.runPending<void>(
        section: ShellSection.playlog,
        entityId: 'x',
        verb: HubVerb.drop,
        invoke: () async {},
        awaitRefresh: true,
      );

      expect(r.hub.view(ShellSection.playlog).pending, isEmpty);
    });

    test('runPending returns before hard refresh when awaitRefresh is false',
        () async {
      final r = rig();
      final gate = Completer<void>();
      r.core.snapshotHooks['mixes'] = () async {
        await gate.future;
        return {
          'mixes': [
            {'id': 'a'},
          ],
        };
      };

      final done = r.hub.runPending<void>(
        section: ShellSection.mixes,
        entityId: 'a',
        verb: HubVerb.rate,
        value: 5,
        invoke: () async {},
        hardSections: const [ShellSection.mixes],
      );
      await settle();
      expect(r.hub.view(ShellSection.mixes).pending, isNotEmpty);
      await done;
      expect(r.hub.view(ShellSection.mixes).pending, isNotEmpty);
      gate.complete();
      await settle();
      expect(r.hub.view(ShellSection.mixes).pending, isEmpty);
    });

    test('hard apply clears every pending entry of that section only',
        () async {
      final r = rig();
      r.hub.setPending(ShellSection.mixes, 'a', HubVerb.rate, 1);
      r.hub.setPending(ShellSection.mixes, 'b', HubVerb.reject, true);
      r.hub.setPending(ShellSection.playlog, 'a', HubVerb.drop, true);
      r.core.intentSummaries = [const IntentSummary(id: 'i1', name: 'One')];

      await r.hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);

      expect(r.hub.view(ShellSection.mixes).pending, isEmpty);
      expect(r.hub.view(ShellSection.playlog).pending, hasLength(1));
    });

    test('soft apply keeps rate pending so a peer notice cannot wipe annotate',
        () async {
      final r = rig();
      r.core.snapshotHooks['mixes'] = () async => {
            'mixes': [
              {'id': 'a', 'stars': 1},
              {'id': 'b', 'stars': 2},
            ],
          };
      r.hub.setPending(ShellSection.mixes, 'a', HubVerb.rate, 5);
      r.hub.setPending(ShellSection.mixes, 'b', HubVerb.reject, true);

      await r.hub.requestRefresh(ShellSection.mixes, ApplyStrength.soft);

      expect(
        r.hub.view(ShellSection.mixes).pending.map((p) => p.entityId).toSet(),
        {'a', 'b'},
      );
    });

    test('soft apply clears drop pending when the entity left the snapshot',
        () async {
      final r = rig();
      r.core.intentSummaries = [const IntentSummary(id: 'i1', name: 'One')];
      r.core.snapshotHooks['playlog'] = () async => {
            'past': <Map<String, dynamic>>[],
            'upcoming': [
              {'id': 'kept'},
            ],
          };
      r.hub.setPending(ShellSection.playlog, 'gone', HubVerb.drop, true);
      r.hub.setPending(ShellSection.playlog, 'kept', HubVerb.drop, true);

      await r.hub.requestRefresh(ShellSection.playlog, ApplyStrength.soft);

      final left = r.hub.view(ShellSection.playlog).pending;
      expect(left.map((p) => p.entityId), ['kept']);
    });

    test('subscribe with entity key gets its entity and section-wide events',
        () async {
      final r = rig();
      final got = <String?>[];
      r.hub
          .subscribe(ShellSection.mixes, entityId: 'a')
          .listen((e) => got.add(e.entityId));

      r.hub.setPending(ShellSection.mixes, 'a', HubVerb.rate, 1);
      r.hub.setPending(ShellSection.mixes, 'b', HubVerb.rate, 1);
      expect(
        r.hub.view(ShellSection.mixes, entityId: 'a').pending.single.entityId,
        'a',
      );
      await r.hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);

      expect(got, ['a', null]);
    });
  });

  group('Cache patch', () {
    Map<String, dynamic> cache({
      required List<String> downloading,
      required int bytes,
      bool fill = true,
    }) =>
        {
          'groups': const [],
          'fill_in_progress': fill,
          'downloads': [
            for (final id in downloading)
              {'mix_id': id, 'downloaded_bytes': bytes, 'total_bytes': 100},
          ],
        };

    test('patchSection merges into confirmed Cache and keeps pending', () {
      final r = rig();
      r.hub.applySection(
        ShellSection.cache,
        cache(downloading: ['m'], bytes: 10),
        strength: ApplyStrength.hard,
      );
      r.hub.setPending(ShellSection.cache, 'm', HubVerb.drop, true);
      final events = <HubViewEvent>[];
      r.hub.subscribe(ShellSection.cache).listen(events.add);

      r.hub.patchSection(ShellSection.cache, {
        'downloads': cache(downloading: ['m'], bytes: 55)['downloads'],
      });

      final view = r.hub.view(ShellSection.cache);
      expect(view.snapshot?['fill_in_progress'], true, reason: 'untouched');
      expect(
        (view.snapshot?['downloads'] as List).single['downloaded_bytes'],
        55,
      );
      expect(view.pending, hasLength(1));
      expect(events.single.cause, HubViewCause.patch);
      expect(events.single.paint, HubPaintMode.full);
    });

    test('soft cache progress notice patches via pull without clearing pending',
        () async {
      final r = rig();
      r.hub.applySection(
        ShellSection.cache,
        cache(downloading: ['m'], bytes: 10),
        strength: ApplyStrength.hard,
      );
      r.hub.setPending(ShellSection.cache, 'row', HubVerb.drop, true);
      r.core.snapshotHooks['cache'] =
          () async => cache(downloading: ['m'], bytes: 80);
      final causes = <HubViewCause>[];
      r.hub.subscribe(ShellSection.cache).listen((e) => causes.add(e.cause));
      await r.hub.attach();

      r.core.emitSectionNotice('cache');
      await settle();

      expect(causes, [HubViewCause.patch]);
      final view = r.hub.view(ShellSection.cache);
      expect(
        (view.snapshot?['downloads'] as List).single['downloaded_bytes'],
        80,
      );
      expect(view.pending, hasLength(1));
    });

    test('download start / end replaces (clears pending), not patch', () async {
      final r = rig();
      r.hub.applySection(
        ShellSection.cache,
        cache(downloading: ['m'], bytes: 10),
        strength: ApplyStrength.hard,
      );
      r.hub.setPending(ShellSection.cache, 'row', HubVerb.drop, true);
      final causes = <HubViewCause>[];
      r.hub.subscribe(ShellSection.cache).listen((e) => causes.add(e.cause));

      // end: downloads drained
      r.core.snapshotHooks['cache'] =
          () async => cache(downloading: [], bytes: 0, fill: false);
      await r.hub.requestRefresh(ShellSection.cache, ApplyStrength.soft);
      expect(causes, [HubViewCause.replaceSoft]);
      expect(r.hub.view(ShellSection.cache).pending, isEmpty);

      // start: a new download appears
      r.hub.setPending(ShellSection.cache, 'row', HubVerb.drop, true);
      r.core.snapshotHooks['cache'] =
          () async => cache(downloading: ['n'], bytes: 1);
      await r.hub.requestRefresh(ShellSection.cache, ApplyStrength.soft);
      expect(causes.last, HubViewCause.replaceSoft);
      expect(r.hub.view(ShellSection.cache).pending, isEmpty);
    });

    test('hard cache refresh always replaces', () async {
      final r = rig();
      r.hub.applySection(
        ShellSection.cache,
        cache(downloading: ['m'], bytes: 10),
        strength: ApplyStrength.hard,
      );
      r.core.snapshotHooks['cache'] =
          () async => cache(downloading: ['m'], bytes: 80);
      final causes = <HubViewCause>[];
      r.hub.subscribe(ShellSection.cache).listen((e) => causes.add(e.cause));

      await r.hub.requestRefresh(ShellSection.cache, ApplyStrength.hard);

      expect(causes, [HubViewCause.replaceHard]);
    });

    test('first cache pull with no confirmed state replaces', () async {
      final r = rig();
      r.core.snapshotHooks['cache'] =
          () async => cache(downloading: ['m'], bytes: 5);
      final causes = <HubViewCause>[];
      r.hub.subscribe(ShellSection.cache).listen((e) => causes.add(e.cause));

      await r.hub.requestRefresh(ShellSection.cache, ApplyStrength.soft);

      expect(causes, [HubViewCause.replaceSoft]);
    });
  });

  group('available tags cache', () {
    test('ensureAvailableTags fetches once then hits cache', () async {
      final r = rig();
      // house on two mixes → higher count; ambient once → name tie-break unused.
      r.core.mixTags['a'] = ['house', 'ambient'];
      r.core.mixTags['b'] = ['house'];

      final first = await r.hub.ensureAvailableTags();
      final second = await r.hub.ensureAvailableTags();

      expect(first, ['house', 'ambient']);
      expect(second, ['house', 'ambient']);
      expect(r.core.tagsSuggestCalls, 1);
      expect(r.hub.availableTags, ['house', 'ambient']);
    });

    test('mixes apply harvests available_tags without tagsSuggest', () async {
      final r = rig();
      r.hub.applySection(
        ShellSection.mixes,
        {
          'mixes': <CoreJson>[],
          'available_tags': ['deep', 'House'],
        },
        strength: ApplyStrength.hard,
      );

      expect(r.hub.availableTags, ['deep', 'house']);
      expect(await r.hub.ensureAvailableTags(), ['deep', 'house']);
      expect(r.core.tagsSuggestCalls, 0);
    });

    test('noteTagAdded inserts missing tag', () {
      final r = rig();
      r.hub.seedAvailableTags(['house']);
      r.hub.noteTagAdded('Ambient');
      r.hub.noteTagAdded('house');

      expect(r.hub.availableTags, ['house', 'ambient']);
    });

    test('prefetchAvailableTags warms cache', () async {
      final r = rig();
      r.core.mixTags['a'] = ['techno'];

      await r.hub.prefetchAvailableTags();

      expect(r.hub.availableTags, ['techno']);
      expect(r.core.tagsSuggestCalls, 1);
    });
  });
}
