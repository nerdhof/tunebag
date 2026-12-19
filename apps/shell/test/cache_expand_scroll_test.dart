import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/cache/cache_page.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

ScrollController cacheScroll(WidgetTester tester) {
  final view = tester.widget<ListView>(find.byType(ListView));
  return view.controller!;
}

Finder cacheScrollable() => find.descendant(
      of: find.byType(ListView),
      matching: find.byType(Scrollable),
    );

Map<String, dynamic> emptyOverview() => {
      'cached': {'count': 0, 'duration_seconds': 0, 'size_bytes': 0},
      'loading': {'count': 0, 'duration_seconds': 0, 'size_bytes': 0},
      'pending': {'count': 0, 'duration_seconds': 0, 'size_bytes': 0},
      'failed': {'count': 0, 'duration_seconds': 0, 'size_bytes': 0},
    };

Map<String, dynamic> mix({
  required String id,
  required String title,
}) =>
    {
      'id': id,
      'title': title,
      'artist': 'DJ',
      'duration_seconds': 600,
      'status': 'cached',
      'size_bytes': 1024 * 1024,
    };

Map<String, dynamic> group({
  required String id,
  required String name,
  required int mixCount,
}) =>
    {
      'id': id,
      'name': name,
      'overview': {
        ...emptyOverview(),
        'cached': {
          'count': mixCount,
          'duration_seconds': mixCount * 600,
          'size_bytes': mixCount * 1024 * 1024,
        },
      },
      'mixes': [
        for (var m = 1; m <= mixCount; m++)
          mix(id: '${id}_m$m', title: 'Track $m'),
      ],
    };

Map<String, dynamic> cacheSnapshot({
  required int groupCount,
  required int mixesPerGroup,
}) =>
    {
      'groups': [
        for (var i = 1; i <= groupCount; i++)
          group(
            id: 'intent-$i',
            name: 'Intent $i',
            mixCount: mixesPerGroup,
          ),
      ],
      'cache_summary': {
        'count': groupCount * mixesPerGroup,
        'duration_seconds': groupCount * mixesPerGroup * 600,
        'size_bytes': groupCount * mixesPerGroup * 1024 * 1024,
      },
      'fill_in_progress': false,
      'downloads': <Map<String, Object?>>[],
      'downloading_mix_id': null,
    };

void main() {
  testWidgets('expanding a low intent scrolls so the fold line stays in view',
      (tester) async {
    final core = FakeDeviceCoreClient()
      ..snapshotHooks['cache'] = () async =>
          cacheSnapshot(groupCount: 16, mixesPerGroup: 5);
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);

    await tester.runAsync(core.start);
    await tester.runAsync(() async {
      await hub.attach();
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(400, 320)),
          child: Scaffold(
            body: CachePage(core: core, hub: hub),
          ),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.runAsync(settle);
    await tester.pump();

    final list = find.byType(ListView);
    final scroll = cacheScroll(tester);
    expect(scroll.position.maxScrollExtent, greaterThan(0));

    final fold = find.byKey(const Key('cache-intent-fold-intent-12'));
    await tester.scrollUntilVisible(fold, 80, scrollable: cacheScrollable());
    await tester.pumpAndSettle();
    final before = scroll.offset;

    await tester.tap(fold);
    await tester.pumpAndSettle();

    expect(tester.widget<Icon>(fold).icon, Icons.chevron_left);
    expect(
      tester.getRect(fold).top,
      greaterThanOrEqualTo(tester.getRect(list).top - 1),
      reason: 'Intent fold line must stay in the scrollport after unfold',
    );
    expect(
      tester.getRect(fold).top,
      lessThan(tester.getRect(list).bottom),
    );
    expect(
      (scroll.offset - before).abs(),
      lessThan(scroll.position.viewportDimension),
      reason: 'Reveal keeps scroll adjustment within one viewport',
    );
  });

  testWidgets('accordion switch re-reveals the newly opened intent',
      (tester) async {
    final core = FakeDeviceCoreClient()
      ..snapshotHooks['cache'] = () async =>
          cacheSnapshot(groupCount: 8, mixesPerGroup: 5);
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);

    await tester.runAsync(core.start);
    await tester.runAsync(() async {
      await hub.attach();
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(400, 360)),
          child: Scaffold(
            body: CachePage(core: core, hub: hub),
          ),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.runAsync(settle);
    await tester.pump();

    final list = find.byType(ListView);

    await tester.tap(find.byKey(const Key('cache-intent-fold-intent-1')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Icon>(find.byKey(const Key('cache-intent-fold-intent-1')))
          .icon,
      Icons.chevron_left,
    );

    final nextFold = find.byKey(const Key('cache-intent-fold-intent-6'));
    await tester.scrollUntilVisible(
      nextFold,
      80,
      scrollable: cacheScrollable(),
    );
    await tester.pumpAndSettle();
    await tester.tap(nextFold);
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<Icon>(find.byKey(const Key('cache-intent-fold-intent-6')))
          .icon,
      Icons.chevron_left,
    );
    expect(
      tester.getRect(nextFold).top,
      greaterThanOrEqualTo(tester.getRect(list).top - 1),
      reason: 'After accordion, newly opened intent line must stay in view',
    );
    expect(
      tester.getRect(nextFold).top,
      lessThan(tester.getRect(list).bottom),
    );
  });

  testWidgets(
      'bottom fold control keeps the intent line in view after collapse',
      (tester) async {
    final core = FakeDeviceCoreClient()
      ..snapshotHooks['cache'] = () async =>
          cacheSnapshot(groupCount: 10, mixesPerGroup: 12);
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);

    await tester.runAsync(core.start);
    await tester.runAsync(() async {
      await hub.attach();
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(400, 320)),
          child: Scaffold(
            body: CachePage(core: core, hub: hub),
          ),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.runAsync(settle);
    await tester.pump();

    final list = find.byType(ListView);
    final fold = find.byKey(const Key('cache-intent-fold-intent-4'));
    await tester.scrollUntilVisible(fold, 80, scrollable: cacheScrollable());
    await tester.pumpAndSettle();
    await tester.tap(fold);
    await tester.pumpAndSettle();

    final collapse = find.byKey(const Key('cache-intent-collapse-intent-4'));
    await tester.scrollUntilVisible(
      collapse,
      80,
      scrollable: cacheScrollable(),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getRect(fold).bottom,
      lessThanOrEqualTo(tester.getRect(list).top + 1),
      reason: 'Precondition: scrolled so intent header is above the viewport',
    );

    await tester.tap(collapse);
    await tester.pumpAndSettle();

    expect(tester.widget<Icon>(fold).icon, Icons.chevron_right);
    expect(
      tester.getRect(fold).top,
      greaterThanOrEqualTo(tester.getRect(list).top - 1),
      reason: 'After bottom-fold, intent line must be back in the scrollport',
    );
    expect(
      tester.getRect(fold).top,
      lessThan(tester.getRect(list).bottom),
    );
  });
}
