import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/cache/cache_controller.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/device_core/section_notice.dart';
import 'package:tunebag_shell/catalog/catalog_page.dart';
import 'package:tunebag_shell/intents/intents_controller.dart';
import 'package:tunebag_shell/intents/intents_page.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/playlog/playlog_controller.dart';
import 'package:tunebag_shell/playlog/playlog_screen.dart';
import 'package:tunebag_shell/shared/annotate_kit.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub_scope.dart';


Future<void> settle() => Future<void>.delayed(Duration.zero);

final _now = DateTime.utc(2026, 1, 1, 12);

({FakeDeviceCoreClient core, ShellViewHub hub}) rig() {
  final core = FakeDeviceCoreClient()
    ..intentSummaries = [const IntentSummary(id: 'i1', name: 'One')];
  // Plain constructor: exactly what main.dart builds.
  final hub = ShellViewHub(core: core);
  addTearDown(hub.dispose);
  return (core: core, hub: hub);
}

Map<String, dynamic> playlogRow(
  String id,
  int offset, {
  bool rejected = false,
  DateTime? rejectedAt,
  String cacheStatus = 'pending',
}) =>
    {
      'id': id,
      'offset': offset,
      'title': 'T$id',
      'rejected': rejected,
      'rejected_at': rejectedAt?.toIso8601String(),
      'soft_rejected': false,
      'cache_status': cacheStatus,
      'playable': true,
    };

void main() {
  group('section ids: one source of truth', () {
    test('deviceCoreSectionIds is derived from ShellSection', () {
      expect(
        deviceCoreSectionIds,
        ShellSection.values.map((s) => s.id).toSet(),
      );
      expect(deviceCoreSectionIds, hasLength(ShellSection.values.length));
    });
  });

  group('editor focus is wired on the default hub (stories 14 / 16)', () {
    test('soft apply stays pendingOnly while an editor is open', () async {
      final r = rig();
      r.core.snapshotHooks['mixes'] = () async => {'mixes': []};
      final events = <HubViewEvent>[];
      r.hub.subscribe(ShellSection.mixes).listen(events.add);
      await r.hub.attach();

      final release = r.hub.beginEditing(ShellSection.mixes);
      r.core.emitSectionNotice('mixes');
      await settle();

      expect(events.single.cause, HubViewCause.replaceSoft);
      expect(events.single.paint, HubPaintMode.pendingOnly);

      release();
      expect(events.last.paint, HubPaintMode.full, reason: 'deferred replay');
      expect(events, hasLength(2));
    });

    test('hard apply stays full; focus is per section', () async {
      final r = rig();
      final events = <HubViewEvent>[];
      r.hub.subscribe(ShellSection.mixes).listen(events.add);
      r.hub.subscribe(ShellSection.cache).listen(events.add);
      await r.hub.attach();

      final release = r.hub.beginEditing(ShellSection.mixes);
      await r.hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      r.core.emitSectionNotice('cache');
      await settle();

      expect(events[0].paint, HubPaintMode.full);
      expect(events[1].paint, HubPaintMode.full);
      release();
      expect(events, hasLength(2), reason: 'nothing deferred, no replay');
    });

    test('release is idempotent and counts nested editors', () async {
      final r = rig();
      await r.hub.attach();
      final events = <HubViewEvent>[];
      r.hub.subscribe(ShellSection.mixes).listen(events.add);

      final a = r.hub.beginEditing(ShellSection.mixes);
      final b = r.hub.beginEditing(ShellSection.mixes);
      r.core.emitSectionNotice('mixes');
      await settle();
      a();
      a();
      expect(events, hasLength(1), reason: 'b still open');
      b();
      expect(events, hasLength(2));
    });

    testWidgets('Tag draft in AnnotateKit holds the section until closed',
        (tester) async {
      final r = rig();
      await tester.runAsync(r.hub.attach);
      await tester.pumpWidget(
        ShellViewHubScope(
          hub: r.hub,
          child: MaterialApp(
            home: Scaffold(
              body: AnnotateKit(
                mix: const {'rejected': false, 'stars': null, 'tags': <String>[]},
                editorSection: ShellSection.mixes,
                onRate: (_) async {},
                onTag: (_) async {},
                onReject: () async {},
              ),
            ),
          ),
        ),
      );
      final events = <HubViewEvent>[];
      r.hub.subscribe(ShellSection.mixes).listen(events.add);

      await tester.tap(find.byTooltip('Add tag'));
      await tester.pumpAndSettle();
      r.core.emitSectionNotice('mixes');
      await tester.runAsync(settle);
      expect(events.single.paint, HubPaintMode.pendingOnly);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(events.last.paint, HubPaintMode.full);
    });
  });

  group('AnnotateKit Un-reject is optional (no dead stub)', () {
    testWidgets('null onUnreject hides it; non-null shows it', (tester) async {
      Widget kit(Future<void> Function()? onUnreject) => MaterialApp(
            home: Scaffold(
              body: AnnotateKit(
                mix: const {'rejected': true},
                onRate: (_) async {},
                onTag: (_) async {},
                onReject: () async {},
                onUnreject: onUnreject,
              ),
            ),
          );
      await tester.pumpWidget(kit(null));
      expect(find.text('Un-reject'), findsNothing);
      await tester.pumpWidget(kit(() async {}));
      expect(find.text('Un-reject'), findsOneWidget);
    });
  });

  group('Cache setMetered uses the hub mutation path', () {
    test('hard-applies cache and surfaces failures', () async {
      final r = rig();
      await r.hub.attach();
      final events = <HubViewEvent>[];
      r.hub.subscribe(ShellSection.cache).listen(events.add);
      final c = CacheController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      events.clear();

      await c.setMetered(true);

      expect(r.core.metered, isTrue);
      expect(c.metered, isTrue);
      expect(events.map((e) => e.cause), contains(HubViewCause.replaceHard));
      expect(c.error, isNull);
    });
  });

  group('Playlog: pending never fabricates rejected_at', () {
    Future<
        ({
          FakeDeviceCoreClient core,
          ShellViewHub hub,
          PlaylogController c,
          List<Map<String, dynamic>> items,
        })> boot(List<Map<String, dynamic>> initial) async {
      final r = rig();
      final items = List<Map<String, dynamic>>.of(initial);
      r.core.snapshotHooks['playlog'] =
          () async => {'intent_id': 'i1', 'playing': false, 'items': items};
      final playback = ShellPlaybackController(
        core: r.core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );
      final c = PlaylogController(
        core: r.core,
        playback: playback,
        hub: r.hub,
        clock: () => _now,
      );
      addTearDown(c.dispose);
      await r.hub.attach();
      await c.start();
      return (core: r.core, hub: r.hub, c: c, items: items);
    }

    test('pending Reject: Soft chrome, confirmed row untouched', () async {
      final r = await boot([playlogRow('a', 1)]);
      final gate = Completer<void>();
      r.core.mutationHooks['reject'] = () => gate.future;

      unawaited(r.c.reject('a'));
      await settle();

      final row = r.c.rows.single;
      expect(row.rejectKind, PlaylogRejectKind.soft);
      expect(row.rejectPending, isTrue);
      expect(row.data['rejected_at'], isNull);
      expect(row.data['soft_rejected'], false);
      gate.complete();
      await settle();
    });

    test('pending Un-reject on a Hard row keeps its timestamp', () async {
      final at = _now.subtract(const Duration(hours: 1));
      final r =
          await boot([playlogRow('a', 1, rejected: true, rejectedAt: at)]);
      expect(r.c.rows.single.rejectKind, PlaylogRejectKind.hard);
      final gate = Completer<void>();
      r.core.mutationHooks['unreject'] = () => gate.future;

      unawaited(r.c.unreject('a'));
      await settle();

      final row = r.c.rows.single;
      expect(row.rejectKind, PlaylogRejectKind.none);
      expect(row.data['rejected_at'], at.toIso8601String());
      gate.complete();
      await settle();
    });

    test('Hard row never flips Soft because the clock moved', () async {
      final at = _now.subtract(const Duration(minutes: 30));
      final r =
          await boot([playlogRow('a', 1, rejected: true, rejectedAt: at)]);
      final gate = Completer<void>();
      r.core.mutationHooks['rate'] = () => gate.future;

      unawaited(r.c.rate('a', 3)); // pending on a rejected row
      await settle();

      expect(r.c.rows.single.rejectKind, PlaylogRejectKind.hard);
      gate.complete();
      await settle();
    });
  });

  group('Playlog cells follow the hub Cache section (story 18)', () {
    test('download progress shows, patches update it, completion clears',
        () async {
      final r = rig();
      r.core.snapshotHooks['playlog'] = () async => {
            'intent_id': 'i1',
            'items': [playlogRow('a', 1, cacheStatus: 'pending')],
          };
      final playback = ShellPlaybackController(
        core: r.core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );
      final c = PlaylogController(core: r.core, playback: playback, hub: r.hub);
      addTearDown(c.dispose);
      await r.hub.attach();
      await c.start();
      var repaints = 0;
      c.addListener(() => repaints++);
      expect(c.rows.single.statusGlyph, '⋮ pending');
      expect(c.rows.single.isDownloading, isFalse);

      const total = 5 * 1024 * 1024;
      r.hub.applySection(
        ShellSection.cache,
        {
          'downloads': [
            {
              'mix_id': 'a',
              'downloaded_bytes': (0.4 * total).round(),
              'total_bytes': total,
            },
          ],
        },
        strength: ApplyStrength.soft,
      );
      expect(c.rows.single.isDownloading, isTrue);
      expect(c.rows.single.statusGlyph, '← 40%');
      expect(c.rows.single.progressLabel, '← 5 MB');
      expect(c.rows.single.downloadPercent, 40);
      expect(repaints, greaterThan(0));

      r.hub.patchSection(ShellSection.cache, {
        'downloads': [
          {
            'mix_id': 'a',
            'downloaded_bytes': (0.8 * total).round(),
            'total_bytes': total,
          },
        ],
      });
      expect(c.rows.single.statusGlyph, '← 80%');
      expect(c.rows.single.downloadPercent, 80);

      r.hub.applySection(
        ShellSection.cache,
        {'downloads': <Object>[]},
        strength: ApplyStrength.soft,
      );
      expect(c.rows.single.isDownloading, isFalse);
      expect(c.rows.single.statusGlyph, '⋮ pending');
    });

    test('unknown total shows a bare ← / ← …; Rejected rows keep ✕', () async {
      final r = rig();
      r.core.snapshotHooks['playlog'] = () async => {
            'intent_id': 'i1',
            'items': [
              playlogRow('a', 1),
              playlogRow('b', 2, rejected: true, rejectedAt: _now),
            ],
          };
      final playback = ShellPlaybackController(
        core: r.core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );
      final c = PlaylogController(
        core: r.core,
        playback: playback,
        hub: r.hub,
        clock: () => _now,
      );
      addTearDown(c.dispose);
      await r.hub.attach();
      await c.start();

      r.hub.applySection(
        ShellSection.cache,
        {
          'downloads': [
            {'mix_id': 'a', 'downloaded_bytes': 5, 'total_bytes': null},
            {'mix_id': 'b', 'downloaded_bytes': 5, 'total_bytes': 10},
          ],
        },
        strength: ApplyStrength.soft,
      );

      final rows = c.rows;
      expect(rows[0].statusGlyph, '←');
      expect(rows[0].progressLabel, '← …');
      expect(rows[0].downloadPercent, isNull);
      expect(rows[1].statusGlyph, '✕');
      expect(rows[1].isDownloading, isFalse);
    });

    test('playlog loading row bytes work without a Cache downloads entry',
        () async {
      final r = rig();
      r.core.snapshotHooks['playlog'] = () async => {
            'intent_id': 'i1',
            'items': [
              {
                ...playlogRow('a', 1, cacheStatus: 'loading'),
                'downloaded_bytes': 512 * 1024,
                'total_bytes': 1024 * 1024,
              },
            ],
          };
      final playback = ShellPlaybackController(
        core: r.core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );
      final c = PlaylogController(core: r.core, playback: playback, hub: r.hub);
      addTearDown(c.dispose);
      await r.hub.attach();
      await c.start();

      final row = c.rows.single;
      expect(row.isDownloading, isTrue);
      expect(row.downloadPercent, 50);
      expect(row.progressLabel, '← 1 MB');
      expect(row.statusGlyph, '← 50%');
    });
  });

  group('PlaylogScreen owns its controller', () {
    testWidgets('starts once from the scoped hub and disposes with the screen',
        (tester) async {
      final r = rig();
      r.core.snapshotHooks['playlog'] = () async => {
            'intent_id': 'i1',
            'items': [playlogRow('a', 1)],
          };
      final playback = ShellPlaybackController(
        core: r.core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );
      await tester.runAsync(r.hub.attach);

      await tester.pumpWidget(
        ShellViewHubScope(
          hub: r.hub,
          child: MaterialApp(
            home: Scaffold(
              body: PlaylogScreen(core: r.core, playback: playback),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      expect(find.textContaining('Ta'), findsOneWidget);
      expect(r.core.playlogIntentIds, ['i1'], reason: 'one start, one pull');

      await tester.pumpWidget(const SizedBox());
      r.core.emitSectionNotice('playlog'); // must not touch a dead controller
      await tester.runAsync(settle);
    });

    testWidgets('downloading row paints MB label + progress bar', (tester) async {
      final r = rig();
      const total = 5 * 1024 * 1024;
      r.core.snapshotHooks['playlog'] = () async => {
            'intent_id': 'i1',
            'items': [playlogRow('a', 1, cacheStatus: 'pending')],
          };
      final playback = ShellPlaybackController(
        core: r.core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );
      await tester.runAsync(r.hub.attach);

      await tester.pumpWidget(
        ShellViewHubScope(
          hub: r.hub,
          child: MaterialApp(
            home: Scaffold(
              body: PlaylogScreen(core: r.core, playback: playback),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      r.hub.applySection(
        ShellSection.cache,
        {
          'downloads': [
            {
              'mix_id': 'a',
              'downloaded_bytes': (0.4 * total).round(),
              'total_bytes': total,
            },
          ],
        },
        strength: ApplyStrength.soft,
      );
      await tester.pump();

      expect(find.text('← 5 MB'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, closeTo(0.4, 0.001));
    });
  });

  group('Catalog / Intents pages paint from the hub (stories 1, 3, 27, 28)',
      () {
    testWidgets('Catalog follows a mixes notice; no pull-to-refresh',
        (tester) async {
      final r = rig();
      var mixes = <Map<String, dynamic>>[
        {'id': 'a', 'title': 'First', 'artist': 'Artist', 'tags': <String>[], 'rejected': false},
      ];
      r.core.snapshotHooks['mixes'] = () async => {'mixes': mixes};
      await tester.runAsync(r.hub.attach);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: CatalogPage(core: r.core, hub: r.hub)),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();
      // Mix rows sit under collapsed artist ExpansionTiles.
      final artistTile = find.byType(ExpansionTile);
      expect(artistTile, findsWidgets);
      await tester.tap(artistTile.first);
      await tester.pumpAndSettle();
      expect(find.text('First'), findsOneWidget);
      expect(find.byType(RefreshIndicator), findsNothing);

      mixes = [
        {
          'id': 'b',
          'title': 'Peer added',
          'artist': 'Artist',
          'tags': <String>[],
          'rejected': false
        },
        ...mixes,
      ];
      r.core.emitSectionNotice('mixes');
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();
      if (find.text('Peer added').evaluate().isEmpty) {
        await tester.tap(find.byType(ExpansionTile).first);
        await tester.pumpAndSettle();
      }
      expect(find.text('Peer added'), findsOneWidget);
    });

    testWidgets('Intents follows an intents notice; no pull-to-refresh',
        (tester) async {
      final r = rig();
      var intents = <Map<String, dynamic>>[
        {'id': 'i1', 'name': 'Morning', 'device_hours': <Object>[]},
      ];
      r.core.snapshotHooks['intents'] = () async => {
            'intents': intents,
            'devices': [
              {'id': 'dev1', 'name': 'laptop'},
            ],
          };
      await tester.runAsync(r.core.start);
      await tester.runAsync(r.hub.attach);
      final playback = ShellPlaybackController(
        core: r.core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IntentsPage(core: r.core, playback: playback, hub: r.hub),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();
      expect(find.text('Morning'), findsOneWidget);
      expect(find.byType(RefreshIndicator), findsNothing);

      intents = [
        ...intents,
        {'id': 'i2', 'name': 'Evening', 'device_hours': <Object>[]},
      ];
      r.core.emitSectionNotice('intents');
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      expect(find.text('Evening'), findsOneWidget);
    });
  });

  group('IntentsController (hub paint, verbs keep working)', () {
    Future<(FakeDeviceCoreClient, ShellViewHub, IntentsController)>
        boot() async {
      final r = rig();
      r.core.snapshotHooks['intents'] = () async => {
            'intents': [
              {'id': 'i1', 'name': 'One', 'device_hours': <Object>[]},
            ],
            'devices': [
              {'id': 'dev1', 'name': 'laptop'},
            ],
          };
      r.core.intentSequences['i1'] = [
        {'mix_id': 'm1', 'title': 'M1'},
      ];
      await r.hub.attach();
      final c = IntentsController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      await settle();
      return (r.core, r.hub, c);
    }

    test('paints intents from the hub; sequences for listed intents',
        () async {
      final (core, _, c) = await boot();
      expect(c.intents.single['name'], 'One');
      // Soft refresh on construct loads Sequences for cover stacks.
      expect(c.sequenceEntries('i1')!.single['mix_id'], 'm1');
      expect(core.sequencePulls, greaterThan(0));

      final reads = core.sequencePulls;
      core.intentSequences['i1'] = [];
      core.emitSectionNotice('intents');
      await settle();
      await settle();
      expect(core.sequencePulls, reads + 1);
      expect(c.sequenceEntries('i1'), isEmpty);
    });

    test('Drop hard-refreshes intents + playlog (sequence follows)', () async {
      final (core, _, c) = await boot();
      c.setExpanded('i1', true);
      await settle();
      core.snapshotPulls.clear();
      core.intentSequences['i1'] = [];

      await c.dropFromSequence(intentId: 'i1', mixId: 'm1');
      await settle();

      expect(core.mutationCalls, ['drop:i1:m1']);
      expect(core.snapshotPulls.toSet(), {'intents', 'playlog'});
      expect(c.sequenceEntries('i1'), isEmpty);
    });

    test('Fill now / Fill all go through the hub (cache hard apply)', () async {
      final (core, _, c) = await boot();
      core.snapshotPulls.clear();

      await c.fillAll();
      await c.fillNow('i1');

      expect(core.fillAllRequests, [true, false]);
      expect(core.snapshotPulls.where((s) => s == 'cache'), hasLength(2));
    });

    test('verb failure lands in lastError', () async {
      final (core, _, c) = await boot();
      core.mutationHooks['drop'] = () async => throw StateError('nope');

      await c.dropFromSequence(intentId: 'i1', mixId: 'm1');

      expect(c.lastError.toString(), contains('nope'));
    });
  });
}
