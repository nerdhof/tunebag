import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/cache/cache_page.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('Cache intent overview bar', () {
    late FakeDeviceCoreClient core;
    late ShellViewHub hub;

    setUp(() {
      core = FakeDeviceCoreClient();
      hub = ShellViewHub(core: core);
    });

    tearDown(() async {
      await hub.dispose();
    });

    Future<void> pumpCache(WidgetTester tester) async {
      await tester.runAsync(core.start);
      await tester.runAsync(() async {
        await hub.attach();
        await settle();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: CachePage(core: core, hub: hub)),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();
    }

    testWidgets('mixed durations paint layered status bars and size label',
        (tester) async {
      core.snapshotHooks['cache'] = () async => {
            'groups': [
              {
                'id': 'intent-a',
                'name': 'Tribal',
                'budget_seconds': 1800,
                'overview': {
                  'cached': {
                    'count': 1,
                    'duration_seconds': 3600,
                    'size_bytes': 5 * 1024 * 1024,
                  },
                  'loading': {
                    'count': 1,
                    'duration_seconds': 900,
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
                    'title': 'Deep Forest',
                    'artist': 'DJ X',
                    'duration_seconds': 3600,
                    'status': 'cached',
                    'size_bytes': 5 * 1024 * 1024,
                  },
                ],
              },
              {
                'id': 'intent-b',
                'name': 'Empty hours',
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
                    'duration_seconds': 0,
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
                    'id': 'm2',
                    'title': 'Zero Duration',
                    'artist': 'DJ Y',
                    'duration_seconds': 0,
                    'status': 'pending',
                  },
                ],
              },
            ],
            'cache_summary': {
              'count': 1,
              'duration_seconds': 3600,
              'size_bytes': 5 * 1024 * 1024,
            },
            'data_free_bytes': 12 * 1024 * 1024 * 1024,
            'fill_in_progress': false,
            'downloads': <Map<String, Object?>>[],
            'downloading_mix_id': null,
          };

      await pumpCache(tester);

      expect(find.byKey(const Key('cache-overview-total')), findsOneWidget);
      expect(find.text('Total'), findsOneWidget);
      expect(
        find.byKey(const Key('cache-overview-free-space')),
        findsOneWidget,
      );
      expect(
        find.byType(CacheOverviewFreeSpaceLabel),
        findsOneWidget,
      );
      // Free ≫ cached → free label takes the size slot (further right).
      final freeLabel = find.byKey(const Key('cache-overview-free-space'));
      final totalSize = find.descendant(
        of: find.byKey(const Key('cache-overview-title-total')),
        matching: find.byKey(const Key('cache-overview-cached-size')),
      );
      expect(totalSize, findsOneWidget);
      expect(
        tester.getTopLeft(freeLabel).dx,
        greaterThan(tester.getTopLeft(totalSize).dx),
      );
      // Free ≫ cached → striped free-space bar above Total (still overflows extended max).
      final freeSeg = find.descendant(
        of: find.byKey(const Key('cache-overview-bar-total')),
        matching: find.byKey(const Key('cache-overview-seg-free')),
      );
      expect(freeSeg, findsOneWidget);
      expect(tester.widget(freeSeg), isA<CustomPaint>());
      // Hover is category-only (no dense overview tooltip).
      expect(find.byTooltip('Free'), findsOneWidget);
      expect(find.byTooltip('Cached'), findsWidgets);
      expect(find.byTooltip('Pending'), findsWidgets);
      expect(find.byTooltip('Loading'), findsWidgets);
      expect(find.byTooltip('Failed'), findsWidgets);
      expect(
        find.byKey(const Key('cache-overview-duration-axis')),
        findsOneWidget,
      );
      expect(find.byType(Divider), findsNothing);
      // Assigned-hours tick on intent bars only (not Total).
      expect(
        find.descendant(
          of: find.byKey(const Key('cache-overview-bar-intent-a')),
          matching: find.byKey(const Key('cache-overview-assigned-mark')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('cache-overview-bar-total')),
          matching: find.byKey(const Key('cache-overview-assigned-mark')),
        ),
        findsNothing,
      );
      expect(find.byKey(const Key('cache-overview-bar-intent-a')), findsOneWidget);
      final barA = find.byKey(const Key('cache-overview-bar-intent-a'));
      expect(
        find.descendant(
          of: barA,
          matching: find.byKey(const Key('cache-overview-seg-cached')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: barA,
          matching: find.byKey(const Key('cache-overview-seg-cached-missing')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: barA,
          matching: find.byKey(const Key('cache-overview-seg-loading')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: barA,
          matching: find.byKey(const Key('cache-overview-seg-pending')),
        ),
        findsOneWidget,
      );
      // Empty failed row is reserved; no fill segment.
      expect(
        find.descendant(
          of: barA,
          matching: find.byKey(const Key('cache-overview-row-failed')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: barA,
          matching: find.byKey(const Key('cache-overview-seg-failed')),
        ),
        findsNothing,
      );
      // Total cached size on the intent title line (value + smaller unit).
      expect(
        find.descendant(
          of: find.byKey(const Key('cache-overview-title-intent-a')),
          matching: find.byKey(const Key('cache-overview-cached-size')),
        ),
        findsOneWidget,
      );
      expect(cacheOverviewSizeParts(5 * 1024 * 1024), (value: '5', unit: 'MB'));
      // Per-status counts when non-zero (failed is 0 → no label).
      expect(
        find.descendant(
          of: barA,
          matching: find.text('1 ♪'),
        ),
        findsNWidgets(3),
      );
      expect(
        find.descendant(
          of: barA,
          matching: find.byKey(const Key('cache-overview-release-count-failed')),
        ),
        findsNothing,
      );
      // Duration labels sit in front of each bar row.
      expect(
        find.descendant(
          of: barA,
          matching: find.text('1:00'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: barA,
          matching: find.text('0:15'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: barA,
          matching: find.text('0:30'),
        ),
        findsOneWidget,
      );

      final cached = tester.getRect(
        find.descendant(
          of: barA,
          matching: find.byKey(const Key('cache-overview-seg-cached')),
        ),
      );
      final missing = tester.getRect(
        find.descendant(
          of: barA,
          matching: find.byKey(const Key('cache-overview-seg-cached-missing')),
        ),
      );
      final loading = tester.getRect(
        find.descendant(
          of: barA,
          matching: find.byKey(const Key('cache-overview-seg-loading')),
        ),
      );
      final pending = tester.getRect(
        find.descendant(
          of: barA,
          matching: find.byKey(const Key('cache-overview-seg-pending')),
        ),
      );
      expect(cached.height, greaterThan(0));
      // Missing stacks after blue on the cached row (intended − cached).
      expect(missing.left, closeTo(cached.right, 1.0));
      expect(missing.top, closeTo(cached.top, 0.5));
      // Layered vertically: cached → failed → pending → loading.
      expect(pending.top, greaterThan(cached.bottom - 0.5));
      expect(loading.top, greaterThan(pending.bottom - 0.5));

      // Intent with no durations still reserves four empty rows (stable height).
      expect(find.byKey(const Key('cache-overview-bar-intent-b')), findsOneWidget);
      final rowsB = find.descendant(
        of: find.byKey(const Key('cache-overview-bar-intent-b')),
        matching: find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('cache-overview-row-'),
        ),
      );
      expect(rowsB, findsNWidgets(4));
      expect(find.text('Empty hours'), findsOneWidget);
    });

    testWidgets('bars use shared sqrt scale vs max bucket duration',
        (tester) async {
      core.snapshotHooks['cache'] = () async => {
            'groups': [
              {
                'id': 'long',
                'name': 'Long',
                'overview': {
                  'cached': {
                    'count': 1,
                    'duration_seconds': 7200,
                    'size_bytes': 5 * 1024 * 1024,
                  },
                  'loading': {
                    'count': 0,
                    'duration_seconds': 0,
                    'size_bytes': 0,
                  },
                  'pending': {
                    'count': 0,
                    'duration_seconds': 0,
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
                    'id': 'm-long',
                    'title': 'Long Mix',
                    'status': 'cached',
                    'duration_seconds': 7200,
                    'size_bytes': 5 * 1024 * 1024,
                  },
                ],
              },
              {
                'id': 'short',
                'name': 'Short',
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
                    'count': 0,
                    'duration_seconds': 0,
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
                    'id': 'm-short',
                    'title': 'Short Mix',
                    'status': 'cached',
                    'duration_seconds': 3600,
                    'size_bytes': 5 * 1024 * 1024,
                  },
                ],
              },
            ],
            'cache_summary': {
              'count': 2,
              'duration_seconds': 10800,
              'size_bytes': 10 * 1024 * 1024,
            },
            'fill_in_progress': false,
            'downloads': <Map<String, Object?>>[],
            'downloading_mix_id': null,
          };

      await pumpCache(tester);

      final longCached = tester.getSize(
        find.descendant(
          of: find.byKey(const Key('cache-overview-bar-long')),
          matching: find.byKey(const Key('cache-overview-seg-cached')),
        ),
      );
      final shortCached = tester.getSize(
        find.descendant(
          of: find.byKey(const Key('cache-overview-bar-short')),
          matching: find.byKey(const Key('cache-overview-seg-cached')),
        ),
      );

      final expected =
          longCached.width * cacheOverviewSqrtFraction(3600, 7200);
      expect(shortCached.width, closeTo(expected, 1.0));
      // Sqrt compresses less than log; half duration → ~√0.5 of max width.
      expect(shortCached.width, closeTo(longCached.width * math.sqrt(0.5), 1.0));
    });

    testWidgets('Total stays bag-wide when status filter hides intents',
        (tester) async {
      core.snapshotHooks['cache'] = () async => {
            'groups': [
              {
                'id': 'intent-a',
                'name': 'Cached Only',
                'overview': {
                  'cached': {
                    'count': 2,
                    'duration_seconds': 7200,
                    'size_bytes': 10 * 1024 * 1024,
                  },
                  'loading': {
                    'count': 0,
                    'duration_seconds': 0,
                    'size_bytes': 0,
                  },
                  'pending': {
                    'count': 0,
                    'duration_seconds': 0,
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
                    'title': 'A',
                    'artist': 'X',
                    'status': 'cached',
                    'duration_seconds': 3600,
                    'size_bytes': 5 * 1024 * 1024,
                  },
                  {
                    'id': 'm2',
                    'title': 'B',
                    'artist': 'Y',
                    'status': 'cached',
                    'duration_seconds': 3600,
                    'size_bytes': 5 * 1024 * 1024,
                  },
                ],
              },
              {
                'id': 'intent-b',
                'name': 'Pending Only',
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
                    'id': 'm3',
                    'title': 'C',
                    'artist': 'Z',
                    'status': 'pending',
                    'duration_seconds': 1800,
                  },
                ],
              },
            ],
            'cache_summary': {
              'count': 2,
              'duration_seconds': 7200,
              'size_bytes': 10 * 1024 * 1024,
            },
            'fill_in_progress': false,
            'downloads': <Map<String, Object?>>[],
          };

      await pumpCache(tester);

      // Pending-only filter drops the cached Intent from the list…
      await tester.tap(find.byKey(const Key('cache-status-filter-pending')));
      await tester.pumpAndSettle();

      expect(find.text('Cached Only'), findsNothing);
      expect(find.text('Pending Only'), findsOneWidget);
      // …but Total still includes the hidden Intent's cached bucket.
      expect(find.byKey(const Key('cache-overview-total')), findsOneWidget);
      final totalBar = find.byKey(const Key('cache-overview-bar-total'));
      expect(
        find.descendant(
          of: totalBar,
          matching: find.byKey(const Key('cache-overview-seg-cached')),
        ),
        findsOneWidget,
      );
      expect(
        tester.getSemantics(totalBar).label,
        contains('2 cached'),
      );
    });

    test('cacheOverviewLine keeps dense a11y breakdown', () {
      final line = cacheOverviewLine({
        'cached': {
          'count': 1,
          'duration_seconds': 3600,
          'size_bytes': 5 * 1024 * 1024,
        },
        'loading': {'count': 0, 'duration_seconds': 0, 'size_bytes': 0},
        'pending': {
          'count': 1,
          'duration_seconds': 1800,
          'size_bytes': 0,
        },
        'failed': {'count': 0, 'duration_seconds': 0, 'size_bytes': 0},
      });
      expect(line, contains('1 cached · 1:00 · 5 MB'));
      expect(line, contains('1 pending · 0:30'));
    });

    test('cacheOverviewSqrtFraction is √s/√max', () {
      expect(cacheOverviewSqrtFraction(0, 7200), 0);
      expect(cacheOverviewSqrtFraction(7200, 7200), 1);
      expect(cacheOverviewSqrtFraction(3600, 7200), closeTo(math.sqrt(0.5), 1e-9));
    });

    test('cacheOverviewAxisTicks snaps nice marks onto √ spacing', () {
      expect(cacheOverviewAxisTicks(0), [0]);
      const day = 24 * 3600;
      // 42d → fixed day set, at most 8 ticks including 0.
      final sixWeeks = cacheOverviewAxisTicks(42 * day);
      expect(sixWeeks, [0, day, 3 * day, 7 * day, 14 * day, 28 * day, 42 * day]);
      expect(sixWeeks.length, lessThanOrEqualTo(8));
      expect(sixWeeks, isNot(contains(21 * day)));
      expect(
        cacheOverviewSqrtFraction(sixWeeks[1], 42 * day),
        lessThan(0.5),
        reason: 'first non-zero tick must sit left of visual mid on √ scale',
      );
      // Long scale: subset of the day set, still ≤8, no awkward max.
      final long = cacheOverviewAxisTicks(700 * day);
      expect(long.length, lessThanOrEqualTo(8));
      expect(long, isNot(contains(5 * day)));
      expect(long.last, 700 * day);
      expect(cacheOverviewAxisTicks((2.1 * day).round()),
          isNot(contains((2.1 * day).round())));
      // Hour scale uses only 1/2/4/8/12h.
      expect(cacheOverviewAxisTicks(12 * 3600),
          [0, 3600, 2 * 3600, 4 * 3600, 8 * 3600, 12 * 3600]);
    });

    test('formatCacheOverviewAxisTick prefers d then h then m', () {
      expect(formatCacheOverviewAxisTick(0), '0');
      expect(formatCacheOverviewAxisTick(30 * 60), '30m');
      expect(formatCacheOverviewAxisTick(3600), '1h');
      expect(formatCacheOverviewAxisTick(8 * 3600), '8h');
      expect(formatCacheOverviewAxisTick(24 * 3600), '1d');
      expect(formatCacheOverviewAxisTick(48 * 3600), '2d');
    });

    test('cacheOverviewSizeParts formats MB/GB', () {
      expect(cacheOverviewSizeParts(123 * 1024 * 1024),
          (value: '123', unit: 'MB'));
      expect(cacheOverviewSizeParts((3.5 * 1024 * 1024 * 1024).round()),
          (value: '3.5', unit: 'GB'));
    });

    testWidgets('CacheOverviewFreeSpaceLabel uses smaller unit glyph',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CacheOverviewFreeSpaceLabel(
              key: Key('free-label'),
              bytes: 12 * 1024 * 1024 * 1024,
            ),
          ),
        ),
      );
      final rich = tester.widget<RichText>(
        find.descendant(
          of: find.byKey(const Key('free-label')),
          matching: find.byType(RichText),
        ),
      );
      final flat = <TextSpan>[];
      void walk(InlineSpan span) {
        if (span is TextSpan) {
          if (span.text != null && span.text!.isNotEmpty) {
            flat.add(span);
          }
          span.children?.forEach(walk);
        }
      }

      walk(rich.text);
      expect(flat.map((s) => s.text), ['12', 'GB', ' free']);
      expect(flat[0].style?.fontSize, 12);
      expect(flat[1].style?.fontSize, 9);
      expect(flat[2].style?.fontSize, 12);
    });

    test('cacheOverviewFreeSpaceBarRatio sqrt under cached, truncate above',
        () {
      final under = cacheOverviewFreeSpaceBarRatio(
        freeBytes: 1 * 1024 * 1024 * 1024,
        cachedBytes: 4 * 1024 * 1024 * 1024,
      );
      expect(under.truncated, isFalse);
      expect(under.ratio, closeTo(0.5, 1e-9));
      // Default maxRatio=1: free > cached → cap at cached width with stripes.
      final over = cacheOverviewFreeSpaceBarRatio(
        freeBytes: 12 * 1024 * 1024 * 1024,
        cachedBytes: 5 * 1024 * 1024 * 1024,
      );
      expect(over.truncated, isTrue);
      expect(over.ratio, 1.0);
      // Extended max (size-label width): mild overage draws a full solid bar.
      final mild = cacheOverviewFreeSpaceBarRatio(
        freeBytes: 6 * 1024 * 1024 * 1024,
        cachedBytes: 5 * 1024 * 1024 * 1024,
        maxRatio: 1.2,
      );
      expect(mild.truncated, isFalse);
      expect(mild.ratio, closeTo(math.sqrt(6 / 5), 1e-9));
      // Still too large for the extended max → stripes at maxRatio.
      final stillOver = cacheOverviewFreeSpaceBarRatio(
        freeBytes: 12 * 1024 * 1024 * 1024,
        cachedBytes: 5 * 1024 * 1024 * 1024,
        maxRatio: 1.2,
      );
      expect(stillOver.truncated, isTrue);
      expect(stillOver.ratio, 1.2);
    });

    testWidgets('Total size stays right of free when free < cached',
        (tester) async {
      core.snapshotHooks['cache'] = () async => {
            'groups': [
              {
                'id': 'intent-a',
                'name': 'Tribal',
                'overview': {
                  'cached': {
                    'count': 1,
                    'duration_seconds': 3600,
                    'size_bytes': 12 * 1024 * 1024 * 1024,
                  },
                  'loading': {
                    'count': 0,
                    'duration_seconds': 0,
                    'size_bytes': 0,
                  },
                  'pending': {
                    'count': 0,
                    'duration_seconds': 0,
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
                    'title': 'Deep Forest',
                    'artist': 'DJ X',
                    'duration_seconds': 3600,
                    'status': 'cached',
                    'size_bytes': 12 * 1024 * 1024 * 1024,
                  },
                ],
              },
            ],
            'cache_summary': {
              'count': 1,
              'duration_seconds': 3600,
              'size_bytes': 12 * 1024 * 1024 * 1024,
            },
            'data_free_bytes': 1 * 1024 * 1024 * 1024,
            'fill_in_progress': false,
            'downloads': <Map<String, Object?>>[],
            'downloading_mix_id': null,
          };

      await pumpCache(tester);

      final freeLabel = find.byKey(const Key('cache-overview-free-space'));
      final totalSize = find.descendant(
        of: find.byKey(const Key('cache-overview-title-total')),
        matching: find.byKey(const Key('cache-overview-cached-size')),
      );
      expect(freeLabel, findsOneWidget);
      expect(totalSize, findsOneWidget);
      expect(
        tester.getTopLeft(totalSize).dx,
        greaterThan(tester.getTopLeft(freeLabel).dx),
      );
    });

    test('cacheOverviewFreeSpaceLeft prefers bar end when between labels', () {
      // Bar end between Total and size → center on bar end.
      expect(
        cacheOverviewFreeSpaceLeft(
          maxWidth: 400,
          freeWidth: 100,
          nameWidth: 40,
          sizeLeft: 300,
          hasSize: true,
          barEndX: 180,
        ),
        closeTo(130, 0.1),
      );
      // Otherwise midway between Total and size.
      expect(
        cacheOverviewFreeSpaceLeft(
          maxWidth: 400,
          freeWidth: 100,
          nameWidth: 40,
          sizeLeft: 300,
          hasSize: true,
          barEndX: 20,
        ),
        closeTo(123, 0.1),
      );
    });

    test('cacheOverviewAggregateUniqueMixes counts each mix id once', () {
      final shared = {
        'id': 'shared',
        'status': 'cached',
        'duration_seconds': 3600,
        'size_bytes': 5 * 1024 * 1024,
      };
      final total = cacheOverviewAggregateUniqueMixes([
        {
          'mixes': [
            shared,
            {
              'id': 'only-a',
              'status': 'pending',
              'duration_seconds': 1800,
            },
          ],
        },
        {
          'mixes': [
            // Same File under a second Intent — must not double-count.
            {...shared},
            {
              'id': 'only-b',
              'status': 'failed',
              'duration_seconds': 600,
            },
          ],
        },
      ]);
      expect(total['cached'], {
        'count': 1,
        'duration_seconds': 3600,
        'size_bytes': 5 * 1024 * 1024,
      });
      expect(total['pending'], {
        'count': 1,
        'duration_seconds': 1800,
        'size_bytes': 0,
      });
      expect(total['failed'], {
        'count': 1,
        'duration_seconds': 600,
        'size_bytes': 0,
      });
      expect(total['loading'], {
        'count': 0,
        'duration_seconds': 0,
        'size_bytes': 0,
      });
    });

    test('cacheOverviewSizeLeft prefers bar-end center, else behind name', () {
      // Bar longer than name → center on bar end.
      expect(
        cacheOverviewSizeLeft(
          maxWidth: 400,
          sizeWidth: 40,
          nameWidth: 80,
          barEndX: 200,
        ),
        closeTo(180, 0.1),
      );
      // Bar shorter than name → behind name.
      expect(
        cacheOverviewSizeLeft(
          maxWidth: 400,
          sizeWidth: 40,
          nameWidth: 120,
          barEndX: 50,
        ),
        closeTo(126, 0.1),
      );
      // Bar only slightly past the name → keep clear of the name (not under it).
      expect(
        cacheOverviewSizeLeft(
          maxWidth: 400,
          sizeWidth: 40,
          nameWidth: 80,
          barEndX: 90,
        ),
        closeTo(86, 0.1),
      );
      // Centering would go left of name → sit behind name instead.
      expect(
        cacheOverviewSizeLeft(
          maxWidth: 400,
          sizeWidth: 40,
          nameWidth: 10,
          barEndX: 15,
        ),
        closeTo(16, 0.1),
      );
    });
  });
}
