import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/activity/activity_controller.dart';
import 'package:tunebag_shell/activity/activity_page.dart';
import 'package:tunebag_shell/cache/cache_page.dart';
import 'package:tunebag_shell/peers/peers_page.dart';
import 'package:tunebag_shell/cache/cache_controller.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/peers/peers_controller.dart';
import 'package:tunebag_shell/shared/platform_source_link.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

Future<({FakeDeviceCoreClient core, ShellViewHub hub})> rig() async {
  final core = FakeDeviceCoreClient();
  await core.start();
  final hub = ShellViewHub(core: core);
  addTearDown(hub.dispose);
  await hub.attach();
  return (core: core, hub: hub);
}

void main() {
  group('pages paint from the hub (no poll / reload controls)', () {
    testWidgets('Activity updates on a notice and leaves no timers',
        (tester) async {
      final core = FakeDeviceCoreClient();
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      await tester.runAsync(hub.attach);
      var entries = <Map<String, Object?>>[
        {
          'rowid': 1,
          'summary': 'hello',
          'type': 'mix_added',
          'device_name': 'wabaz',
          'created_at': '2026-12-14T10:00:00',
          'payload': {'title': 'Track'},
        },
      ];
      core.eventsPageHook = ({limit = 64, beforeRowid, excludeTypes}) async => {
            'entries': entries,
            'has_more': false,
            'next_before_rowid': entries.isEmpty ? null : entries.last['rowid'],
          };

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ActivityPage(core: core, hub: hub)),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      expect(find.text('hello'), findsOneWidget);
      expect(find.textContaining('wabaz'), findsOneWidget);

      entries = [
        {
          'rowid': 2,
          'summary': 'newer',
          'type': 'played',
          'device_name': 'laptop',
          'created_at': '2026-12-14T10:01:00',
          'payload': <String, Object?>{},
        },
        ...entries,
      ];
      core.emitSectionNotice('activity');
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      expect(find.text('newer'), findsOneWidget);
      // A leftover Timer.periodic would fail the test's pending-timer check.
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Activity tap opens payload sheet', (tester) async {
      final core = FakeDeviceCoreClient();
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      await tester.runAsync(hub.attach);
      core.eventsPageHook = ({limit = 64, beforeRowid, excludeTypes}) async => {
            'entries': [
              {
                'rowid': 1,
                'summary': 'hello',
                'type': 'mix_added',
                'device_name': 'wabaz',
                'created_at': '2026-12-14T10:00:00',
                'payload': {'title': 'Track'},
              },
            ],
            'has_more': false,
            'next_before_rowid': 1,
          };

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ActivityPage(core: core, hub: hub)),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      await tester.tap(find.text('hello'));
      await tester.pumpAndSettle();
      expect(find.text('Payload'), findsOneWidget);
      expect(find.textContaining('"title": "Track"'), findsOneWidget);
      expect(find.textContaining('Source: wabaz'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('LAN browse leaves Offer / device actions enabled',
        (tester) async {
      final gate = Completer<Map<String, dynamic>>();
      final core = FakeDeviceCoreClient();
      core.refreshDiscoveryHook = () => gate.future;
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);

      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: PeersPage(core: core, hub: hub))),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      expect(find.text('Scanning LAN…'), findsOneWidget);
      final offer = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Offer to pair'),
      );
      expect(offer.onPressed, isNotNull);
      final music = tester.widget<IconButton>(
        find.byKey(const Key('peers-pick-music-dir')),
      );
      expect(music.onPressed, isNotNull);
      final sync = tester.widget<ButtonStyleButton>(
        find.byKey(const Key('peers-sync-catalog')),
      );
      expect(sync.onPressed, isNotNull);

      gate.complete(await core.peersSnapshot());
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(find.text('Refresh LAN'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Peers shows event log seq sync info', (tester) async {
      final core = FakeDeviceCoreClient(
        localDeviceSeq: 42,
        peers: [
          {
            'id': 'peer-1',
            'name': 'Kitchen',
            'locator': 'https://192.168.1.40:8443',
            'status': 'online',
            'receivedSeq': 10,
            'tipSeq': 12,
          },
        ],
      );
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);

      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: PeersPage(core: core, hub: hub))),
      );
      await tester.pump();

      expect(find.textContaining('Event log seq: 42'), findsOneWidget);
      expect(find.textContaining('Seq received 10 / tip 12'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Peers has Refresh LAN; Sync stays', (tester) async {
      final core = FakeDeviceCoreClient();
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);

      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: PeersPage(core: core, hub: hub))),
      );
      await tester.pump();

      expect(find.text('Refresh LAN'), findsOneWidget);
      expect(find.text('Offer to pair'), findsOneWidget);
      expect(find.text('Sync catalog with peers'), findsOneWidget);
      // Pair actions sit below the trusted peers heading.
      expect(
        tester.getTopLeft(find.text('Offer to pair')).dy,
        greaterThan(tester.getTopLeft(find.textContaining('Trusted peers')).dy),
      );
      // Pair join / Scan QR sit further down the lazy ListView.
      await tester.drag(find.byType(ListView), const Offset(0, -1200));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('peers-lan-join-dropdown')), findsOneWidget);
      expect(find.byKey(const Key('peers-scan-qr')), findsOneWidget);
      // Cancel PeersController status poll Timer.periodic.
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Peers LAN dropdown fills locator for join', (tester) async {
      final core = FakeDeviceCoreClient(
        candidates: [
          {
            'name': 'Kitchen',
            'locator': 'https://192.168.1.40:8443',
          },
        ],
      );
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);

      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: PeersPage(core: core, hub: hub))),
      );
      await tester.pump();
      await tester.pump();

      await tester.tap(find.byKey(const Key('peers-lan-join-dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kitchen').last);
      await tester.pumpAndSettle();

      expect(find.text('https://192.168.1.40:8443'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Peers rows show color-coded status labels', (tester) async {
      final core = FakeDeviceCoreClient(
        peers: [
          {
            'id': 'peer-online',
            'name': 'Laptop',
            'locator': 'https://192.168.1.2:8443',
            'status': 'online',
          },
          {
            'id': 'peer-offline',
            'name': 'Phone',
            'locator': 'https://192.168.1.3:8443',
            'status': 'offline',
          },
          {
            'id': 'peer-noloc',
            'name': 'Tablet',
            'locator': '',
            'status': 'no_locator',
          },
        ],
      );
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);

      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: PeersPage(core: core, hub: hub))),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('Laptop'), findsOneWidget);
      expect(find.textContaining('Online'), findsWidgets);
      expect(find.textContaining('Offline'), findsWidgets);
      expect(find.textContaining('No locator'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Cache keeps Metered and symbol Fill all', (tester) async {
      final core = FakeDeviceCoreClient();
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);

      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: CachePage(core: core, hub: hub))),
      );
      await tester.pump();

      expect(find.text('Metered'), findsOneWidget);
      expect(find.byKey(const Key('cache-fill-all')), findsOneWidget);
      expect(find.byIcon(Icons.arrow_downward), findsOneWidget);
      expect(find.text('Fill all'), findsNothing);
    });

    testWidgets(
        'Cache folds intents: overview on fold, releases only when expanded',
        (tester) async {
      final core = FakeDeviceCoreClient();
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      core.snapshotHooks['cache'] = () async => {
            'groups': [
              {
                'id': 'intent-1',
                'name': 'Tribal',
                'overview': {
                  'cached': {
                    'count': 1,
                    'duration_seconds': 3600,
                    'size_bytes': 5 * 1024 * 1024,
                  },
                  'loading': {
                    'count': 0,
                    'duration_seconds': 0,
                    'size_bytes': 0,
                  },
                  'pending': {
                    'count': 1,
                    'duration_seconds': 1800,
                    'size_bytes': 0,
                  },
                  'failed': {
                    'count': 1,
                    'duration_seconds': 900,
                    'size_bytes': 0,
                  },
                },
                'mixes': [
                  {
                    'id': 'm1',
                    'title': 'Deep Forest',
                    'artist': 'DJ X',
                    'release_year': 1992,
                    'platform': 'soundcloud',
                    'url': 'https://soundcloud.com/djx/deep-forest',
                    'duration_seconds': 3600,
                    'status': 'cached',
                    'size_bytes': 5 * 1024 * 1024,
                  },
                  {
                    'id': 'm2',
                    'title': 'Pending Mix',
                    'artist': 'DJ Y',
                    'duration_seconds': 1800,
                    'status': 'pending',
                  },
                  {
                    'id': 'm3',
                    'title': 'Broken Cut',
                    'artist': 'DJ Z',
                    'duration_seconds': 900,
                    'status': 'failed',
                    'cache_error': 'origin 403',
                  },
                ],
              },
            ],
            'cache_summary': {
              'count': 1,
              'duration_seconds': 3600,
              'size_bytes': 5 * 1024 * 1024,
            },
            'fill_in_progress': false,
            'downloads': <Map<String, Object?>>[],
            'downloading_mix_id': null,
          };

      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: CachePage(core: core, hub: hub))),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      expect(find.text('Tribal'), findsOneWidget);
      expect(
        find.byKey(const Key('cache-overview-bar-intent-1')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('cache-overview-seg-cached')), findsWidgets);
      expect(find.byKey(const Key('cache-overview-seg-pending')), findsWidgets);
      expect(find.byKey(const Key('cache-overview-total')), findsOneWidget);
      expect(find.text('Total'), findsOneWidget);
      expect(find.byKey(const Key('cache-overview-cached-size')), findsWidgets);
      expect(find.byKey(const Key('cache-intent-fold-intent-1')), findsOneWidget);
      expect(find.textContaining('Local files:'), findsNothing);
      expect(find.text('Deep Forest'), findsNothing);
      expect(find.text('Pending Mix'), findsNothing);

      await tester.tap(find.text('Tribal'));
      await tester.pumpAndSettle();

      expect(find.text('DJ X · 1992 · Deep Forest'), findsOneWidget);
      expect(find.text('DJ Y · Pending Mix'), findsOneWidget);
      expect(find.text('DJ Z · Broken Cut'), findsOneWidget);
      expect(
        find.text('1:00 · cached · 5 MB'),
        findsOneWidget,
      );
      expect(find.text('0:30 · pending'), findsOneWidget);
      expect(find.text('0:15 · failed'), findsOneWidget);
      expect(find.text('origin 403'), findsOneWidget);
      expect(find.byKey(const Key('cache-mix-reject-m1')), findsOneWidget);
      expect(find.byKey(const Key('cache-mix-reject-m2')), findsOneWidget);
      expect(find.byKey(const Key('cache-mix-reject-m3')), findsOneWidget);
      expect(find.byTooltip('Reject'), findsNWidgets(3));
      // One link per expanded mix; only m1 has a URL so only one tip paints.
      expect(find.byType(PlatformSourceLink), findsNWidgets(3));
      expect(
        find.byTooltip('Open release page on SoundCloud'),
        findsOneWidget,
      );
    });

    testWidgets(
        'Cache remount with stale PageStorage does not assert during build',
        (tester) async {
      final core = FakeDeviceCoreClient();
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      core.snapshotHooks['cache'] = () async => {
            'groups': [
              {
                'id': '00000000-0000-4000-8000-000000000001',
                'name': 'Tribal',
                'overview': {
                  'cached': {
                    'count': 0,
                    'duration_seconds': 0,
                    'size_bytes': 0,
                  },
                  'loading': {
                    'count': 0,
                    'duration_seconds': 0,
                    'size_bytes': 0,
                  },
                  'pending': {
                    'count': 1,
                    'duration_seconds': 1800,
                    'size_bytes': 0,
                  },
                  'failed': {
                    'count': 0,
                    'duration_seconds': 0,
                    'size_bytes': 0,
                  },
                },
                'mixes': [
                  {
                    'id': 'm1',
                    'title': 'Pending Mix',
                    'status': 'pending',
                  },
                ],
              },
            ],
            'cache_summary': {
              'count': 0,
              'duration_seconds': 0,
              'size_bytes': 0,
            },
            'fill_in_progress': false,
            'downloads': <Map<String, Object?>>[],
            'downloading_mix_id': null,
          };

      final bucket = PageStorageBucket();
      Widget page() => MaterialApp(
            home: PageStorage(
              bucket: bucket,
              child: Scaffold(body: CachePage(core: core, hub: hub)),
            ),
          );

      await tester.pumpWidget(page());
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      // Seed PageStorage the way Expansible used to under PageStorageKey.
      bucket.writeState(
        tester.element(find.text('Tribal')),
        true,
        identifier: 'cache-intent-00000000-0000-4000-8000-000000000001',
      );

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(page());
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Tribal'), findsOneWidget);
    });
  });

  group('ActivityController (eventsPage + scroll)', () {
    test('hydrates once, then merges newer rows on activity notices', () async {
      final r = await rig();
      var page1 = <Map<String, Object?>>[
        {
          'rowid': 1,
          'summary': 'first',
          'type': 'mix_added',
          'created_at': 't1',
        },
      ];
      r.core.eventsPageHook = ({limit = 64, beforeRowid, excludeTypes}) async {
        if (beforeRowid != null) {
          return {
            'entries': <Map<String, Object?>>[],
            'has_more': false,
            'next_before_rowid': null,
          };
        }
        return {
          'entries': page1,
          'has_more': false,
          'next_before_rowid': page1.isEmpty ? null : page1.last['rowid'],
        };
      };
      final c = ActivityController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      expect(c.entries.map((e) => e['summary']), ['first']);

      page1 = [
        {
          'rowid': 2,
          'summary': 'second',
          'type': 'played',
          'created_at': 't2',
        },
        ...page1,
      ];
      r.core.emitSectionNotice('activity');
      await settle();

      expect(c.entries.map((e) => e['summary']), ['second', 'first']);
      expect(r.core.eventsPageCalls.length, greaterThanOrEqualTo(2));
    });

    test('does not poll: no pulls without a notice', () async {
      final r = await rig();
      final c = ActivityController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      final pulls = r.core.eventsPageCalls.length;

      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(r.core.eventsPageCalls.length, pulls);
    });

    test('loadMore appends older pages', () async {
      final r = await rig();
      r.core.eventsPageHook = ({limit = 64, beforeRowid, excludeTypes}) async {
        if (beforeRowid == null) {
          return {
            'entries': [
              {
                'rowid': 20,
                'summary': 'newer',
                'type': 'played',
                'created_at': 't20',
              },
            ],
            'has_more': true,
            'next_before_rowid': 20,
          };
        }
        return {
          'entries': [
            {
              'rowid': 10,
              'summary': 'older',
              'type': 'mix_added',
              'created_at': 't10',
            },
          ],
          'has_more': false,
          'next_before_rowid': 10,
        };
      };
      final c = ActivityController(core: r.core, hub: r.hub, pageSize: 1);
      addTearDown(c.dispose);
      await settle();
      expect(c.entries.map((e) => e['summary']), ['newer']);
      expect(c.hasMore, isTrue);

      await c.loadMore();
      expect(c.entries.map((e) => e['summary']), ['newer', 'older']);
      expect(c.hasMore, isFalse);
    });

    test('notifies listeners when a notice merges a newer row', () async {
      final r = await rig();
      var rows = <Map<String, Object?>>[
        {
          'rowid': 1,
          'summary': 'first',
          'type': 'mix_added',
          'created_at': 't1',
        },
      ];
      r.core.eventsPageHook = ({limit = 64, beforeRowid, excludeTypes}) async => {
            'entries': rows,
            'has_more': false,
            'next_before_rowid': rows.isEmpty ? null : rows.last['rowid'],
          };
      final c = ActivityController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      var notified = 0;
      c.addListener(() => notified++);

      rows = [
        {
          'rowid': 2,
          'summary': 'second',
          'type': 'played',
          'created_at': 't2',
        },
        ...rows,
      ];
      r.core.emitSectionNotice('activity');
      await settle();

      expect(notified, greaterThanOrEqualTo(1));
      expect(c.entries.first['summary'], 'second');
    });

    test('dispose during _loadInitial does not notify after dispose', () async {
      final r = await rig();
      final gate = Completer<void>();
      r.core.eventsPageHook = ({limit = 64, beforeRowid, excludeTypes}) async {
        await gate.future;
        return {
          'entries': [
            {
              'rowid': 1,
              'summary': 'late',
              'type': 'played',
              'created_at': 't1',
            },
          ],
          'has_more': false,
          'next_before_rowid': 1,
        };
      };
      final c = ActivityController(core: r.core, hub: r.hub);
      await settle();
      expect(c.loadingInitial, isTrue);

      c.dispose();
      gate.complete();
      await settle();

      // Completing the in-flight page after dispose must not throw
      // (ChangeNotifier used after dispose).
    });

    test('merges notes with events by timestamp', () async {
      final r = await rig();
      r.core.eventsPageHook = ({limit = 64, beforeRowid, excludeTypes}) async => {
            'entries': [
              {
                'rowid': 1,
                'summary': 'Played — Set',
                'type': 'played',
                'created_at': '2026-12-14T10:00:00+00:00',
              },
            ],
            'has_more': false,
            'next_before_rowid': 1,
          };
      r.core.activityNotes = [
        {
          'ts': '2026-12-14T10:01:00+00:00',
          'level': 'WARNING',
          'message': 'fill caches failed: boom',
        },
        {
          'ts': '2026-12-14T09:59:00+00:00',
          'level': 'INFO',
          'message': 'sync ok',
        },
      ];
      final c = ActivityController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();

      expect(c.entries.map((e) => e['kind']), ['note', 'event', 'note']);
      expect(c.entries[0]['message'], 'fill caches failed: boom');
      expect(c.entries[1]['summary'], 'Played — Set');
      expect(c.entries[2]['message'], 'sync ok');
      expect(r.core.activitySnapshotCalls, greaterThanOrEqualTo(1));
    });
  });

  group('ActivityPage note colors', () {
    testWidgets('INFO green, WARNING orange, ERROR theme error', (tester) async {
      final core = FakeDeviceCoreClient();
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      await tester.runAsync(hub.attach);
      core.eventsPageHook = ({limit = 64, beforeRowid, excludeTypes}) async => {
            'entries': <Map<String, Object?>>[],
            'has_more': false,
            'next_before_rowid': null,
          };
      core.activityNotes = [
        {
          'ts': '2026-12-14T10:02:00+00:00',
          'level': 'ERROR',
          'message': 'hard fail',
        },
        {
          'ts': '2026-12-14T10:01:00+00:00',
          'level': 'WARNING',
          'message': 'soft fail',
        },
        {
          'ts': '2026-12-14T10:00:00+00:00',
          'level': 'INFO',
          'message': 'all good',
        },
      ];

      late Color errorColor;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue).copyWith(
              error: const Color(0xFFE57373),
            ),
          ),
          home: Builder(
            builder: (context) {
              errorColor = Theme.of(context).colorScheme.error;
              return Scaffold(body: ActivityPage(core: core, hub: hub));
            },
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      TextStyle? styleOf(String text) {
        final widget = tester.widget<Text>(find.text(text).first);
        return widget.style;
      }

      expect(styleOf('all good')?.color, kActivityInfoGreen);
      expect(styleOf('soft fail')?.color, kActivityWarningOrange);
      expect(styleOf('hard fail')?.color, errorColor);

      await tester.pumpWidget(const SizedBox());
    });
  });

  group('PeersController (peers + pairing_session live)', () {
    test('opening Peers browses LAN discovery', () async {
      final r = await rig();
      final c = PeersController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      expect(r.core.refreshDiscoveryCalls, greaterThan(0));
    });

    test('LAN browse uses discovering, not busy', () async {
      final gate = Completer<CoreJson>();
      final r = await rig();
      r.core.refreshDiscoveryHook = () => gate.future;
      final c = PeersController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();

      expect(c.discovering, isTrue);
      expect(c.busy, isFalse);

      gate.complete(await r.core.peersSnapshot());
      await settle();
      expect(c.discovering, isFalse);
      expect(c.busy, isFalse);
    });

    test('discovering stays up until the core pass lands', () async {
      final r = await rig();
      var running = true;
      r.core.snapshotHooks['peers'] = () async => {
            'peers': <CoreJson>[],
            'candidates': <CoreJson>[],
            'discovering': running,
          };
      final c = PeersController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();

      // The browse reply is back; core's background pass is not done.
      expect(c.discovering, isTrue);
      expect(c.busy, isFalse);

      running = false;
      r.core.emitSectionNotice('peers');
      await settle();
      expect(c.discovering, isFalse);
    });

    test('peers and pairing_session update from soft bus notices', () async {
      final r = await rig();
      final c = PeersController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      expect(c.peers, isEmpty);
      expect(c.session?['active'], false);

      r.core.peers = [
        {'id': 'p1', 'name': 'Phone'},
      ];
      r.core.emitSectionNotice('peers');
      await settle();
      expect(c.peers.single['name'], 'Phone');

      r.core.snapshotHooks['pairing_session'] = () async => {
            'active': true,
            'state': 'pending_confirm',
            'sas': 'WXYZ',
          };
      r.core.emitSectionNotice('pairing_session');
      await settle();
      expect(c.session?['state'], 'pending_confirm');
      expect(c.session?['sas'], 'WXYZ');
    });

    test('pairing_session pulls ask for the PIN (own-device chrome)', () async {
      final r = await rig();
      await r.core.startPairingSession();
      final c = PeersController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();

      expect(r.core.includePinPulls, everyElement(isTrue));
      expect(c.session?['pin'], '12345678');
    });

    test('Offer to pair hard-applies pairing_session (no manual reload)',
        () async {
      final r = await rig();
      final c = PeersController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      final causes = <HubViewCause>[];
      r.hub
          .subscribe(ShellSection.pairingSession)
          .listen((e) => causes.add(e.cause));

      await c.startPairing();

      expect(causes, [HubViewCause.replaceHard]);
      expect(c.session?['active'], true);
      expect(c.session?['pin'], '12345678');
      expect(c.error, isNull);
    });

    test('unpair hard-applies peers', () async {
      final r = await rig();
      r.core.peers = [
        {'id': 'p1', 'name': 'Phone'},
        {'id': 'p2', 'name': 'Tablet'},
      ];
      final c = PeersController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      expect(c.peers, hasLength(2));

      await c.unpair('p1');

      expect(c.peers.single['id'], 'p2');
    });

    test('confirm retries trust refresh when waiting, then hard-applies',
        () async {
      var confirms = 0;
      var trustRefreshes = 0;
      final core = _ConfirmCore(
        onConfirm: () {
          confirms++;
          return {'ok': true, 'waiting': true};
        },
        onTrust: () {
          trustRefreshes++;
          return {'ok': true, 'complete': true};
        },
      );
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      final c = PeersController(
        core: core,
        hub: hub,
        trustRetryDelay: Duration.zero,
      );
      addTearDown(c.dispose);
      await settle();

      await c.confirm();

      expect(confirms, 1);
      expect(trustRefreshes, 1);
      expect(core.snapshotPulls, contains('pairing_session'));
    });

    test('Sync refreshes peers snapshot for received/tip seq', () async {
      final r = await rig();
      final c = PeersController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      final peersPullsBefore =
          r.core.snapshotPulls.where((p) => p == 'peers').length;

      await c.syncCatalog();

      expect(r.core.syncCatalogCalls, 1);
      expect(
        r.core.snapshotPulls.where((p) => p == 'peers').length,
        greaterThan(peersPullsBefore),
      );
    });

    test('verb failure surfaces error and clears busy', () async {
      final core = _ConfirmCore(
        onConfirm: () => throw StateError('nope'),
        onTrust: () => {},
      );
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      final c = PeersController(core: core, hub: hub);
      addTearDown(c.dispose);
      await settle();

      await c.confirm();

      expect(c.error, contains('nope'));
      expect(c.busy, isFalse);
    });
  });

  group('CacheController (replace + patch live)', () {
    Map<String, dynamic> cache({
      required List<String> downloading,
      required int bytes,
      bool fill = true,
    }) =>
        {
          'groups': [
            {
              'name': 'Intent',
              'mixes': [
                {'id': 'm', 'title': 'T', 'artist': 'A', 'status': 'loading'},
              ],
            },
          ],
          'fill_in_progress': fill,
          'downloads': [
            for (final id in downloading)
              {'mix_id': id, 'downloaded_bytes': bytes, 'total_bytes': 100},
          ],
        };

    test('progress notices patch the Cache DTO (no replace)',
        () async {
      final r = await rig();
      r.core.snapshotHooks['cache'] =
          () async => cache(downloading: ['m'], bytes: 10);
      final c = CacheController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      expect(c.filling, isTrue);
      expect(c.downloads.single['downloaded_bytes'], 10);

      final causes = <HubViewCause>[];
      r.hub.subscribe(ShellSection.cache).listen((e) => causes.add(e.cause));
      r.core.snapshotHooks['cache'] =
          () async => cache(downloading: ['m'], bytes: 70);
      r.core.emitSectionNotice('cache');
      await settle();

      expect(causes, [HubViewCause.patch]);
      expect(c.downloads.single['downloaded_bytes'], 70);
    });

    test('fill end replaces and clears filling', () async {
      final r = await rig();
      r.core.snapshotHooks['cache'] =
          () async => cache(downloading: ['m'], bytes: 10);
      final c = CacheController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();

      r.core.snapshotHooks['cache'] =
          () async => cache(downloading: [], bytes: 0, fill: false);
      r.core.emitSectionNotice('cache');
      await settle();

      expect(c.filling, isFalse);
      expect(c.downloads, isEmpty);
    });

    test('headline and metered load with the first Cache apply', () async {
      final r = await rig();
      r.core.headlineKind = 'filling';
      r.core.metered = true;
      final c = CacheController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();

      expect(c.headline?['kind'], 'filling');
      expect(c.metered, isTrue);
    });

    test('intent folds start collapsed and toggle via setGroupExpanded',
        () async {
      final r = await rig();
      final c = CacheController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();

      expect(CacheController.groupKey({'id': null}), 'other');
      expect(CacheController.groupKey({'id': 'i1'}), 'i1');
      expect(c.isGroupExpanded('i1'), isFalse);

      c.setGroupExpanded('i1', true);
      expect(c.isGroupExpanded('i1'), isTrue);
      // Accordion: opening another fold closes the previous.
      c.setGroupExpanded('i2', true);
      expect(c.isGroupExpanded('i1'), isFalse);
      expect(c.isGroupExpanded('i2'), isTrue);
      c.setGroupExpanded('i2', false);
      expect(c.isGroupExpanded('i2'), isFalse);
    });

    test('Metered toggle sets the switch and hard-applies Cache', () async {
      final r = await rig();
      final c = CacheController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      final causes = <HubViewCause>[];
      r.hub.subscribe(ShellSection.cache).listen((e) => causes.add(e.cause));

      await c.setMetered(true);

      expect(r.core.metered, isTrue);
      expect(c.metered, isTrue);
      expect(causes, [HubViewCause.replaceHard]);
    });

    test('Fill all requests override-all and hard-applies Cache', () async {
      final r = await rig();
      final c = CacheController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      final causes = <HubViewCause>[];
      r.hub.subscribe(ShellSection.cache).listen((e) => causes.add(e.cause));

      await c.fillAll();

      expect(r.core.fillAllRequests, [true]);
      expect(causes, [HubViewCause.replaceHard]);
    });

    test('Fill all failure surfaces error and keeps the snapshot', () async {
      final core = _FailingFillCore();
      await core.start();
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      final c = CacheController(core: core, hub: hub);
      addTearDown(c.dispose);
      await settle();

      await c.fillAll();

      expect(c.error, contains('fill failed'));
      expect(c.snapshot, isNotNull);
    });

    test('a failed cache pull is non-fatal and keeps confirmed state',
        () async {
      final r = await rig();
      final c = CacheController(core: r.core, hub: r.hub);
      addTearDown(c.dispose);
      await settle();
      r.core.snapshotHooks['cache'] = () async => throw StateError('x');

      r.core.emitSectionNotice('cache');
      await settle();

      expect(c.snapshot, isNotNull);
    });
  });
}

class _FailingFillCore extends FakeDeviceCoreClient {
  @override
  Future<Map<String, dynamic>> requestFill({
    String? overrideIntentId,
    bool overrideAllIntents = false,
  }) async =>
      throw StateError('fill failed');
}

/// Fake whose confirm / trust verbs are scripted.
class _ConfirmCore extends FakeDeviceCoreClient {
  _ConfirmCore({required this.onConfirm, required this.onTrust});

  final Map<String, dynamic> Function() onConfirm;
  final Map<String, dynamic> Function() onTrust;

  @override
  Future<Map<String, dynamic>> confirmPairingSession() async => onConfirm();

  @override
  Future<Map<String, dynamic>> refreshPairingSessionTrust() async => onTrust();
}
