import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/catalog/catalog_page.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

ScrollController catalogScroll(WidgetTester tester) {
  final view = tester.widget<ListView>(find.byType(ListView));
  return view.controller!;
}

Finder catalogScrollable() => find.descendant(
      of: find.byType(ListView),
      matching: find.byType(Scrollable),
    );

Map<String, dynamic> mix({
  required String id,
  required String artistId,
  required String artist,
  required String title,
}) =>
    {
      'id': id,
      'artist_id': artistId,
      'artist': artist,
      'title': title,
      'platform': 'soundcloud',
      'tags': <String>[],
      'has_cover': false,
      'played': false,
      'rejected': false,
      'rejected_at': null,
    };

void main() {
  testWidgets('expanding a low artist scrolls so the fold line stays in view',
      (tester) async {
    final mixes = <Map<String, dynamic>>[
      for (var a = 1; a <= 16; a++)
        for (var m = 1; m <= 5; m++)
          mix(
            id: 'a${a}_m$m',
            artistId: 'art-$a',
            artist: 'Artist $a',
            title: 'Track $m',
          ),
    ];
    final core = FakeDeviceCoreClient()
      ..snapshotHooks['mixes'] = () async => {'mixes': mixes};
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);

    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          // Short pane: dense artist headers still need overflow to exercise
          // reveal-on-expand.
          data: const MediaQueryData(size: Size(400, 320)),
          child: Scaffold(
            body: CatalogPage(core: core, hub: hub),
          ),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.pump();

    final list = find.byType(ListView);
    final scroll = catalogScroll(tester);
    expect(scroll.position.maxScrollExtent, greaterThan(0));

    // Bring a lower artist into the pane (still near the bottom), then expand
    // so the mix list grows past the fold and reveal must keep the header.
    final fold = find.byKey(const Key('catalog-artist-fold-art-12'));
    await tester.scrollUntilVisible(fold, 80, scrollable: catalogScrollable());
    await tester.pumpAndSettle();
    final before = scroll.offset;

    await tester.tap(fold);
    await tester.pumpAndSettle();

    expect(tester.widget<Icon>(fold).icon, Icons.chevron_left);
    expect(
      tester.getRect(fold).top,
      greaterThanOrEqualTo(tester.getRect(list).top - 1),
      reason: 'Artist fold line must stay in the scrollport after unfold',
    );
    expect(
      tester.getRect(fold).top,
      lessThan(tester.getRect(list).bottom),
    );
    // Reveal may nudge scroll either way so the header stays in view.
    expect(
      (scroll.offset - before).abs(),
      lessThan(scroll.position.viewportDimension),
      reason: 'Reveal keeps scroll adjustment within one viewport',
    );
  });

  testWidgets('accordion switch re-reveals the newly opened artist',
      (tester) async {
    final mixes = <Map<String, dynamic>>[
      for (var a = 1; a <= 8; a++)
        for (var m = 1; m <= 5; m++)
          mix(
            id: 'a${a}_m$m',
            artistId: 'art-$a',
            artist: 'Artist $a',
            title: 'Track $m',
          ),
    ];
    final core = FakeDeviceCoreClient()
      ..snapshotHooks['mixes'] = () async => {'mixes': mixes};
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);

    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(400, 360)),
          child: Scaffold(
            body: CatalogPage(core: core, hub: hub),
          ),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.pump();

    final list = find.byType(ListView);

    await tester.tap(find.byKey(const Key('catalog-artist-fold-art-1')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Icon>(find.byKey(const Key('catalog-artist-fold-art-1'))).icon,
      Icons.chevron_left,
    );

    final nextFold = find.byKey(const Key('catalog-artist-fold-art-6'));
    await tester.scrollUntilVisible(
      nextFold,
      80,
      scrollable: catalogScrollable(),
    );
    await tester.pumpAndSettle();
    await tester.tap(nextFold);
    await tester.pumpAndSettle();

    // art-1 may be unbuilt (lazy list) after scrolling — assert the open fold.
    expect(
      tester.widget<Icon>(find.byKey(const Key('catalog-artist-fold-art-6'))).icon,
      Icons.chevron_left,
    );
    expect(
      tester.getRect(nextFold).top,
      greaterThanOrEqualTo(tester.getRect(list).top - 1),
      reason: 'After accordion, newly opened artist line must stay in view',
    );
    expect(
      tester.getRect(nextFold).top,
      lessThan(tester.getRect(list).bottom),
    );
  });

  testWidgets(
      'bottom fold control keeps the artist line in view after collapse',
      (tester) async {
    final mixes = <Map<String, dynamic>>[
      for (var a = 1; a <= 10; a++)
        for (var m = 1; m <= 12; m++)
          mix(
            id: 'a${a}_m$m',
            artistId: 'art-$a',
            artist: 'Artist $a',
            title: 'Track $m',
          ),
    ];
    final core = FakeDeviceCoreClient()
      ..snapshotHooks['mixes'] = () async => {'mixes': mixes};
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);

    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(400, 320)),
          child: Scaffold(
            body: CatalogPage(core: core, hub: hub),
          ),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.pump();

    final list = find.byType(ListView);
    final fold = find.byKey(const Key('catalog-artist-fold-art-4'));
    await tester.scrollUntilVisible(fold, 80, scrollable: catalogScrollable());
    await tester.pumpAndSettle();
    await tester.tap(fold);
    await tester.pumpAndSettle();

    final collapse = find.byKey(const Key('catalog-artist-collapse-art-4'));
    await tester.scrollUntilVisible(
      collapse,
      80,
      scrollable: catalogScrollable(),
    );
    await tester.pumpAndSettle();
    // Collapse control at the bottom: header is typically above the pane.
    expect(
      tester.getRect(fold).bottom,
      lessThanOrEqualTo(tester.getRect(list).top + 1),
      reason: 'Precondition: scrolled so artist header is above the viewport',
    );

    await tester.tap(collapse);
    await tester.pumpAndSettle();

    expect(
      tester.widget<Icon>(fold).icon,
      Icons.chevron_right,
    );
    expect(
      tester.getRect(fold).top,
      greaterThanOrEqualTo(tester.getRect(list).top - 1),
      reason: 'After bottom-fold, artist line must be back in the scrollport',
    );
    expect(
      tester.getRect(fold).top,
      lessThan(tester.getRect(list).bottom),
    );
  });
}
