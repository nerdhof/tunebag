import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/shared/annotate_kit.dart';
import 'package:tunebag_shell/shared/tag_editor.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub_scope.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

({FakeDeviceCoreClient core, ShellViewHub hub}) _rig() {
  final core = FakeDeviceCoreClient()
    ..intentSummaries = [const IntentSummary(id: 'i1', name: 'One')];
  final hub = ShellViewHub(core: core);
  addTearDown(hub.dispose);
  return (core: core, hub: hub);
}

void main() {
  group('normalizeTag', () {
    test('trims and lowercases', () {
      expect(normalizeTag('  Deep House '), 'deep house');
      expect(normalizeTag(''), '');
    });
  });

  group('tag chip OKLCH (companion parity)', () {
    test('hash matches companion FNV-1a for house/ambient', () {
      expect(tagChipHash('house'), 217793883);
      expect(tagChipHash('ambient'), 479609067);
      expect(tagChipHash('house') % 64, 27);
      expect(tagChipHash('ambient') % 64, 43);
    });

    test('assignTagChipSlots prefers hash and probes alphabetically', () {
      expect(assignTagChipSlots(['house']), {'house': 27});
      expect(assignTagChipSlots(['house', 'ambient']), {
        'ambient': 43,
        'house': 27,
      });
      expect(assignTagChipSlots(['zzz', 'aaa', 'house']), {
        'aaa': 34,
        'house': 27,
        'zzz': 29,
      });
    });

    test('tagChipSwatch border RGB matches companion house slot', () {
      final swatch = tagChipSwatch('house');
      expect(swatch.border.r, closeTo(203 / 255, 0.02));
      expect(swatch.border.g, closeTo(126 / 255, 0.02));
      expect(swatch.border.b, closeTo(150 / 255, 0.02));
      expect(swatch.fill.a, closeTo(0.2, 0.001));
    });

    test('create suggestion uses muted create swatch', () {
      final create = tagChipSwatch('brand-new', create: true);
      final real = tagChipSwatch('brand-new');
      expect(create.border, isNot(equals(real.border)));
      expect(create.border.r, closeTo(128 / 255, 0.02));
      expect(create.border.g, closeTo(120 / 255, 0.02));
      expect(create.border.b, closeTo(122 / 255, 0.02));
    });
  });

  group('TagEditor', () {
    testWidgets('renders chips from tags', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TagEditor(
              tags: const ['house', 'ambient'],
              onAdd: (_) async {},
              onRemove: (_) async {},
              suggestTags: ({query = ''}) async => const [],
            ),
          ),
        ),
      );
      expect(find.text('house'), findsOneWidget);
      expect(find.text('ambient'), findsOneWidget);
      expect(find.byTooltip('Add tag'), findsOneWidget);
    });

    testWidgets('picker lists existing catalog tags and create row',
        (tester) async {
      String? added;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TagEditor(
              tags: const ['house'],
              onAdd: (t) async => added = t,
              onRemove: (_) async {},
              suggestTags: ({query = ''}) async => const ['house', 'ambient'],
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('Add tag'));
      await tester.pumpAndSettle();

      // Owned "house" is excluded from suggestions; ambient is selectable.
      expect(find.widgetWithText(ListTile, 'ambient'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'house'), findsNothing);

      await tester.enterText(find.byType(TextField), 'techno');
      await tester.pumpAndSettle();
      expect(find.text('create'), findsOneWidget);
      await tester.tap(find.widgetWithText(ListTile, 'techno'));
      await tester.pumpAndSettle();
      expect(added, 'techno');
    });

    testWidgets('selecting an existing suggestion calls onAdd', (tester) async {
      String? added;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TagEditor(
              tags: const [],
              onAdd: (t) async => added = t,
              onRemove: (_) async {},
              suggestTags: ({query = ''}) async => const ['ambient'],
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('Add tag'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ambient'));
      await tester.pumpAndSettle();
      expect(added, 'ambient');
    });

    testWidgets('hides remove until chip tap, then confirm-to-remove',
        (tester) async {
      String? removed;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TagEditor(
              tags: const ['house'],
              onAdd: (_) async {},
              onRemove: (t) async => removed = t,
              suggestTags: ({query = ''}) async => const [],
            ),
          ),
        ),
      );

      expect(find.byTooltip('Remove “house”'), findsNothing);

      // First chip tap reveals the × overlay.
      await tester.tap(find.text('house'));
      await tester.pump();
      expect(find.byTooltip('Remove “house”'), findsOneWidget);

      // × tap arms confirm.
      await tester.tap(find.byTooltip('Remove “house”'));
      await tester.pump();
      expect(removed, isNull);
      expect(find.byTooltip('Really remove “house”?'), findsOneWidget);

      await tester.tap(find.byTooltip('Really remove “house”?'));
      await tester.pumpAndSettle();
      expect(removed, 'house');
    });

    testWidgets('confirm-remove auto-disarms after 4s', (tester) async {
      String? removed;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TagEditor(
              tags: const ['house'],
              onAdd: (_) async {},
              onRemove: (t) async => removed = t,
              suggestTags: ({query = ''}) async => const [],
            ),
          ),
        ),
      );

      await tester.tap(find.text('house'));
      await tester.pump();
      await tester.tap(find.byTooltip('Remove “house”'));
      await tester.pump();
      expect(find.byTooltip('Really remove “house”?'), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
      expect(find.byTooltip('Really remove “house”?'), findsNothing);
      expect(removed, isNull);
    });
  });

  group('AnnotateKit Reject confirm', () {
    testWidgets('auto-disarms after 4s without calling onReject', (tester) async {
      var rejected = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnnotateKit(
              mix: const {
                'rejected': false,
                'stars': null,
                'tags': <String>[],
              },
              onRate: (_) async {},
              onTag: (_) async {},
              onReject: () async => rejected = true,
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('Reject'));
      await tester.pump();
      expect(find.byTooltip('Confirm Reject'), findsOneWidget);
      expect(rejected, isFalse);

      await tester.pump(const Duration(seconds: 4));
      expect(find.byTooltip('Reject'), findsOneWidget);
      expect(find.byTooltip('Confirm Reject'), findsNothing);
      expect(rejected, isFalse);
    });

    testWidgets('second tap before timeout still Rejects', (tester) async {
      var rejected = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnnotateKit(
              mix: const {
                'rejected': false,
                'stars': null,
                'tags': <String>[],
              },
              onRate: (_) async {},
              onTag: (_) async {},
              onReject: () async => rejected = true,
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('Reject'));
      await tester.pump();
      await tester.tap(find.byTooltip('Confirm Reject'));
      await tester.pump();
      expect(rejected, isTrue);
    });
  });

  group('AnnotateKit tag chips', () {
    testWidgets('shows mix tags and hides tag editor when rejected',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnnotateKit(
              mix: const {
                'rejected': false,
                'stars': null,
                'tags': ['dub'],
              },
              onRate: (_) async {},
              onTag: (_) async {},
              onReject: () async {},
            ),
          ),
        ),
      );
      expect(find.text('dub'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnnotateKit(
              mix: const {
                'rejected': true,
                'tags': ['dub'],
              },
              onRate: (_) async {},
              onTag: (_) async {},
              onReject: () async {},
              onUnreject: () async {},
            ),
          ),
        ),
      );
      expect(find.text('dub'), findsNothing);
      expect(find.byTooltip('Add tag'), findsNothing);
    });

    testWidgets('picker open keeps hub soft applies pendingOnly',
        (tester) async {
      final r = _rig();
      await tester.runAsync(r.hub.attach);
      await tester.pumpWidget(
        ShellViewHubScope(
          hub: r.hub,
          child: MaterialApp(
            home: Scaffold(
              body: AnnotateKit(
                mix: const {
                  'rejected': false,
                  'stars': null,
                  'tags': <String>[],
                },
                editorSection: ShellSection.mixes,
                onRate: (_) async {},
                onTag: (_) async {},
                onReject: () async {},
                suggestTags: ({query = ''}) async => const ['house'],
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
}
