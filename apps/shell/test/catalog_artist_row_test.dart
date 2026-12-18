import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/catalog/catalog_page.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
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

    // Expand via the tile (fold glyph is leading, not a separate control).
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

    await tester.tap(find.byKey(const Key('catalog-artist-menu-art-1')));
    await tester.pumpAndSettle();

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
}
