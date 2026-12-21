import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/catalog/catalog_page.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/shared/cover_thumb.dart';
import 'package:tunebag_shell/shared/platform_source_link.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  testWidgets('artist row shows cover thumb and … menu (not inline icons)',
      (tester) async {
    final core = FakeDeviceCoreClient()
      ..originFetch = true
      ..snapshotHooks['mixes'] = () async => {
            'mixes': [
              {
                'id': 'm1',
                'artist_id': 'art-1',
                'artist': 'Alpha',
                'title': 'Track',
                'platform': 'soundcloud',
                'artist_url': 'https://soundcloud.com/alpha',
                'tags': <String>[],
                'has_cover': true,
                'played': true,
                'release_year': 2020,
                'rejected': false,
                'rejected_at': null,
              },
            ],
          };
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);

    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: CatalogPage(core: core, hub: hub)),
      ),
    );
    await tester.runAsync(settle);
    await tester.pump();

    expect(find.byKey(const Key('catalog-artist-cover-art-1')), findsOneWidget);
    expect(find.byType(CoverThumb), findsOneWidget);
    expect(find.byKey(const Key('catalog-artist-stats-art-1')), findsOneWidget);
    // Companion-style: count + ♪, then colored %★ / %# / %✕ / %▸ (played).
    expect(find.text('1 ♪'), findsOneWidget);
    expect(find.textContaining('mix'), findsNothing);
    expect(find.byTooltip('1 release'), findsOneWidget);
    expect(find.byTooltip('0% rated · no stars yet'), findsOneWidget);
    expect(find.byTooltip('0% tagged'), findsOneWidget);
    expect(find.byTooltip('0% rejected'), findsOneWidget);
    expect(find.byTooltip('100% played'), findsOneWidget);
    expect(find.byKey(const Key('catalog-artist-menu-art-1')), findsOneWidget);
    expect(find.byType(PlatformSourceLink), findsOneWidget);
    expect(
      find.byTooltip('Open artist page on SoundCloud'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.refresh), findsNothing);
    expect(find.byIcon(Icons.delete_outline), findsNothing);
    // No playback wired → cover stays a plain thumb (no ▶ / enqueue).
    expect(find.byKey(const Key('catalog-artist-play-art-1')), findsNothing);
    expect(find.byKey(const Key('catalog-artist-enqueue-art-1')), findsNothing);

    final fold = find.byKey(const Key('catalog-artist-fold-art-1'));
    expect(fold, findsOneWidget);
    expect(tester.widget<Icon>(fold).icon, Icons.chevron_right);

    // Expand via the tile (fold glyph is leading, display-only).
    await tester.tap(find.byType(ExpansionTile));
    await tester.pumpAndSettle();
    expect(tester.widget<Icon>(fold).icon, Icons.chevron_left);

    final artistCover = find.byKey(const Key('catalog-artist-cover-art-1'));
    final releaseCovers = find.descendant(
      of: find.byType(ExpansionTile),
      matching: find.byType(CoverThumb),
    );
    // Artist cover + one release cover.
    expect(releaseCovers, findsNWidgets(2));
    final artistThumb = tester
        .widgetList<CoverThumb>(
          find.descendant(of: artistCover, matching: find.byType(CoverThumb)),
        )
        .first;
    final mixThumb = tester.widgetList<CoverThumb>(releaseCovers).last;
    expect(mixThumb.size, artistThumb.size);
    expect(
      tester.getTopLeft(find.byWidget(mixThumb)).dx,
      tester.getTopLeft(artistCover).dx,
    );

    // Release queue is on the cover (no trailing …).
    expect(find.byKey(const Key('catalog-mix-enqueue-m1')), findsOneWidget);
    expect(find.text('Queue at front'), findsNothing);
    expect(find.text('Queue at back'), findsNothing);

    // End fold collapses without using the leading chevron.
    expect(
      find.byKey(const Key('catalog-artist-collapse-art-1')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('catalog-artist-collapse-art-1')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Icon>(find.byKey(const Key('catalog-artist-fold-art-1')))
          .icon,
      Icons.chevron_right,
    );
    expect(
      find.byKey(const Key('catalog-artist-collapse-art-1')),
      findsNothing,
    );

    await tester.tap(find.byType(ExpansionTile));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('catalog-artist-menu-art-1')));
    await tester.pumpAndSettle();

    // No playback wired → overflow stays manage-only (no Play / Enqueue).
    expect(find.text('Play artist'), findsNothing);
    expect(find.text('Enqueue artist'), findsNothing);
    expect(find.text('Refresh'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
  });

  testWidgets('artist … menu omits Refresh when origin_fetch is false',
      (tester) async {
    final core = FakeDeviceCoreClient()
      ..originFetch = false
      ..snapshotHooks['mixes'] = () async => {
            'mixes': [
              {
                'id': 'm1',
                'artist_id': 'art-1',
                'artist': 'Alpha',
                'title': 'Track',
                'platform': 'soundcloud',
                'tags': <String>[],
                'has_cover': false,
                'played': false,
                'rejected': false,
                'rejected_at': null,
              },
            ],
          };
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);

    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: CatalogPage(core: core, hub: hub)),
      ),
    );
    await tester.runAsync(settle);
    await tester.pump();

    await tester.tap(find.byKey(const Key('catalog-artist-menu-art-1')));
    await tester.pumpAndSettle();

    expect(find.text('Refresh'), findsNothing);
    expect(find.text('Delete'), findsOneWidget);
  });

  testWidgets('release cover enqueue: front default; can switch to back',
      (tester) async {
    final core = FakeDeviceCoreClient()
      ..matchingIntentsByMix['m1'] = [
        {'id': 'i1', 'name': 'Warmup'},
        {'id': 'i2', 'name': 'Night'},
      ]
      ..snapshotHooks['mixes'] = () async => {
            'mixes': [
              {
                'id': 'm1',
                'artist_id': 'art-1',
                'artist': 'Alpha',
                'title': 'Track',
                'platform': 'soundcloud',
                'tags': <String>[],
                'has_cover': true,
                'played': true,
                'release_year': 2020,
                'rejected': false,
                'rejected_at': null,
              },
            ],
          };
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);

    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: CatalogPage(core: core, hub: hub)),
      ),
    );
    await tester.runAsync(settle);
    await tester.pump();

    await tester.tap(find.byType(ExpansionTile));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('catalog-mix-enqueue-m1')));
    await tester.pumpAndSettle();

    expect(find.text('Queue in'), findsOneWidget);
    expect(find.byKey(const Key('catalog-queue-position')), findsOneWidget);
    expect(find.text('front'), findsOneWidget);
    expect(find.text('back'), findsOneWidget);
    expect(find.text('Warmup'), findsOneWidget);
    expect(find.text('Night'), findsOneWidget);

    // Default position is front.
    await tester.tap(find.byKey(const Key('catalog-queue-intent-i1')));
    await tester.pumpAndSettle();
    expect(core.mutationCalls, contains('queue:i1:m1:front'));

    core.mutationCalls.clear();
    await tester.tap(find.byKey(const Key('catalog-mix-enqueue-m1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('back'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('catalog-queue-intent-i2')));
    await tester.pumpAndSettle();
    expect(core.mutationCalls, contains('queue:i2:m1:back'));
  });

  testWidgets('artist … menu includes Play + Enqueue; Play disabled without local',
      (tester) async {
    final core = FakeDeviceCoreClient()
      ..originFetch = true
      ..snapshotHooks['mixes'] = () async => {
            'mixes': [
              {
                'id': 'm1',
                'artist_id': 'art-1',
                'artist': 'Alpha',
                'title': 'Track',
                'platform': 'soundcloud',
                'tags': <String>[],
                'has_cover': true,
                'played': false,
                'rejected': false,
                'rejected_at': null,
              },
            ],
          };
    final hub = ShellViewHub(core: core);
    final playback = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );
    addTearDown(hub.dispose);

    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CatalogPage(core: core, hub: hub, playback: playback),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.pump();

    expect(find.byKey(const Key('catalog-artist-enqueue-art-1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('catalog-artist-menu-art-1')));
    await tester.pumpAndSettle();

    expect(find.text('Play artist'), findsOneWidget);
    expect(find.text('Enqueue artist'), findsOneWidget);
    expect(find.text('Refresh'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);

    final playItem = tester.widget<PopupMenuItem<String>>(
      find.widgetWithText(PopupMenuItem<String>, 'Play artist'),
    );
    expect(playItem.enabled, isFalse);

    final enqueueItem = tester.widget<PopupMenuItem<String>>(
      find.widgetWithText(PopupMenuItem<String>, 'Enqueue artist'),
    );
    expect(enqueueItem.enabled, isTrue);
  });

  testWidgets('release cover long-press opens Queue menu then picker',
      (tester) async {
    final core = FakeDeviceCoreClient()
      ..matchingIntentsByMix['m1'] = [
        {'id': 'i1', 'name': 'Warmup'},
      ]
      ..snapshotHooks['mixes'] = () async => {
            'mixes': [
              {
                'id': 'm1',
                'artist_id': 'art-1',
                'artist': 'Alpha',
                'title': 'Track',
                'platform': 'soundcloud',
                'tags': <String>[],
                'has_cover': true,
                'played': true,
                'release_year': 2020,
                'rejected': false,
                'rejected_at': null,
              },
            ],
          };
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);

    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: CatalogPage(core: core, hub: hub)),
      ),
    );
    await tester.runAsync(settle);
    await tester.pump();

    await tester.tap(find.byType(ExpansionTile));
    await tester.pumpAndSettle();

    await tester.longPress(find.byKey(const Key('catalog-mix-enqueue-m1')));
    await tester.pumpAndSettle();

    expect(find.text('Queue'), findsOneWidget);
    await tester.tap(find.text('Queue'));
    await tester.pumpAndSettle();

    expect(find.text('Queue in'), findsOneWidget);
    expect(find.text('Warmup'), findsOneWidget);
  });

  testWidgets('release cover enqueue: empty matching shows No matching intents',
      (tester) async {
    final core = FakeDeviceCoreClient()
      ..matchingIntentsByMix['m1'] = []
      ..snapshotHooks['mixes'] = () async => {
            'mixes': [
              {
                'id': 'm1',
                'artist_id': 'art-1',
                'artist': 'Alpha',
                'title': 'Track',
                'platform': 'soundcloud',
                'tags': <String>[],
                'has_cover': true,
                'played': true,
                'release_year': 2020,
                'rejected': false,
                'rejected_at': null,
              },
            ],
          };
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);

    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: CatalogPage(core: core, hub: hub)),
      ),
    );
    await tester.runAsync(settle);
    await tester.pump();

    await tester.tap(find.byType(ExpansionTile));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('catalog-mix-enqueue-m1')));
    await tester.pumpAndSettle();

    expect(find.text('Queue in'), findsOneWidget);
    expect(find.byKey(const Key('catalog-queue-empty')), findsOneWidget);
    expect(find.text('No matching intents'), findsOneWidget);
    expect(find.byKey(const Key('catalog-queue-position')), findsNothing);
    expect(core.mutationCalls, isEmpty);
  });
}
