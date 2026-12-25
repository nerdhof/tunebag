import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/player/player_bar.dart';
import 'package:tunebag_shell/player/player_seekbar.dart';
import 'package:tunebag_shell/shared/cover_image.dart';
import 'package:tunebag_shell/shell_scaffold.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub_scope.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeDeviceCoreClient core;
  late ShellViewHub hub;
  late ShellPlaybackController playback;

  setUp(() {
    core = FakeDeviceCoreClient()
      ..intentSummaries = [
        const IntentSummary(id: 'i1', name: 'One'),
      ];
    core.snapshotHooks['player'] = () async => {
          'current_mix_id': 'mix-a',
          'intent_id': 'i1',
          'title': 'Title A',
          'artist': 'Artist',
          'playing': false,
          'position_seconds': 10,
          'duration_seconds': 120,
          'stars': null,
          'rejected': false,
          'tags': <String>[],
        };
    hub = ShellViewHub(core: core);
    playback = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );
  });

  tearDown(() async {
    await hub.dispose();
  });

  Future<void> pumpPlayer(WidgetTester tester, {required double width}) async {
    await tester.runAsync(() async {
      await hub.attach();
      await settle();
    });
    await tester.pumpWidget(
      ShellViewHubScope(
        hub: hub,
        child: MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(size: Size(width, 800)),
            child: Scaffold(
              body: PlayerBar(core: core, playback: playback, hub: hub),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.runAsync(settle);
    await tester.pump();
  }

  testWidgets('narrow: seek under cover, full content width', (tester) async {
    await pumpPlayer(tester, width: 390);

    expect(find.byType(PlayerSeekbar), findsOneWidget);
    expect(find.byType(CoverMissing), findsOneWidget);

    final coverLeft = tester.getTopLeft(find.byType(CoverMissing)).dx;
    final seekLeft = tester.getTopLeft(find.byType(PlayerSeekbar)).dx;
    final seekTop = tester.getTopLeft(find.byType(PlayerSeekbar)).dy;
    final coverBottom = tester.getBottomLeft(find.byType(CoverMissing)).dy;

    expect(seekLeft, closeTo(coverLeft, 1));
    expect(seekTop, greaterThan(coverBottom));
  });

  testWidgets('Skip chip shows skip_next (next Release) while soft-Skip armed',
      (tester) async {
    await pumpPlayer(tester, width: 390);

    // Idle: >> = in-Release soft seek.
    expect(find.byIcon(Icons.fast_forward), findsOneWidget);
    expect(find.byTooltip('Seek track'), findsOneWidget);

    playback.softSkipChrome.value = SoftSkipChrome(
      armedUntil: DateTime.now().add(softSkipArmWindow),
    );
    await tester.pump();

    // Armed: >| = next Release hard Skip.
    expect(find.byIcon(Icons.skip_next), findsOneWidget);
    expect(find.byIcon(Icons.fast_forward), findsNothing);
    expect(find.byTooltip('Skip release'), findsOneWidget);

    // Mid-fade: still exactly one glyph (no >> under >|).
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byIcon(Icons.skip_next), findsOneWidget);
    expect(find.byIcon(Icons.fast_forward), findsNothing);
  });

  testWidgets('Skip chip reverts to fast_forward when arm fade completes',
      (tester) async {
    await pumpPlayer(tester, width: 390);

    playback.softSkipChrome.value = SoftSkipChrome(
      armedUntil: DateTime.now().add(softSkipArmWindow),
    );
    await tester.pump();
    expect(find.byIcon(Icons.skip_next), findsOneWidget);

    await tester.pump(softSkipArmWindow);
    await tester.pump();

    expect(find.byIcon(Icons.skip_next), findsNothing);
    expect(find.byIcon(Icons.fast_forward), findsOneWidget);
  });

  testWidgets('Skip chip fade ends at the armedUntil it is given',
      (tester) async {
    await pumpPlayer(tester, width: 390);

    // Shorter than softSkipArmWindow: the chip has no duration of its own.
    playback.softSkipChrome.value = SoftSkipChrome(
      armedUntil: DateTime.now().add(const Duration(seconds: 1)),
    );
    await tester.pump();
    expect(find.byIcon(Icons.skip_next), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(find.byIcon(Icons.fast_forward), findsOneWidget);
  });

  testWidgets('Skip chip green bookmark cue tooltip', (tester) async {
    await pumpPlayer(tester, width: 390);

    playback.softSkipChrome.value = const SoftSkipChrome(bookmarkCue: true);
    await tester.pump();

    expect(find.byIcon(Icons.fast_forward), findsOneWidget);
    expect(find.byTooltip('Skip to bookmark'), findsOneWidget);
  });

  testWidgets(
      'Skip chip re-shows Skip release tooltip while pointer stays after arm',
      (tester) async {
    await pumpPlayer(tester, width: 390);

    final seekChip = find.byTooltip('Seek track');
    final gesture =
        await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await tester.pump();
    await gesture.moveTo(tester.getCenter(seekChip));
    // Default tooltip wait; then overlay text is in the tree.
    await tester.pump(const Duration(milliseconds: 1500));
    expect(find.text('Seek track'), findsWidgets);

    await tester.tap(seekChip);
    await tester.pump();

    playback.softSkipChrome.value = SoftSkipChrome(
      armedUntil: DateTime.now().add(softSkipArmWindow),
    );
    await tester.pump();
    // Two post-frame callbacks: dismissAll then ensureTooltipVisible.
    await tester.pump();
    await tester.pump();

    expect(find.byTooltip('Skip release'), findsOneWidget);
    expect(find.text('Skip release'), findsWidgets);
  });

  testWidgets('long-press transport opens full playback menu', (tester) async {
    await pumpPlayer(tester, width: 390);

    await tester.longPress(find.byTooltip('Play'));
    await tester.pumpAndSettle();

    expect(find.text('Play'), findsWidgets);
    expect(find.text('Pause'), findsOneWidget);
    expect(find.text('Mark played'), findsOneWidget);
    expect(find.text('Stop'), findsOneWidget);
    expect(find.text('Skip'), findsOneWidget);

    final playItem = tester.widget<PopupMenuItem<String>>(
      find.ancestor(
        of: find.text('Play').last,
        matching: find.byType(PopupMenuItem<String>),
      ),
    );
    // Snapshot has playing: false → Play enabled, Pause/Mark disabled.
    expect(playItem.enabled, isTrue);
  });

  testWidgets('wide: seek in text column past cover', (tester) async {
    await pumpPlayer(tester, width: kShellWideBreakpoint);

    expect(find.byType(PlayerSeekbar), findsOneWidget);
    expect(find.byType(CoverMissing), findsOneWidget);

    final coverRight = tester.getTopRight(find.byType(CoverMissing)).dx;
    final seekLeft = tester.getTopLeft(find.byType(PlayerSeekbar)).dx;
    final seekTop = tester.getTopLeft(find.byType(PlayerSeekbar)).dy;
    final coverTop = tester.getTopLeft(find.byType(CoverMissing)).dy;
    final coverBottom = tester.getBottomLeft(find.byType(CoverMissing)).dy;

    expect(seekLeft, greaterThan(coverRight));
    expect(seekTop, greaterThan(coverTop));
    expect(seekTop, lessThan(coverBottom));
  });

  testWidgets('album: track title on top, release name on artist line',
      (tester) async {
    await hub.dispose();
    core.snapshotHooks['player'] = () async => {
          'current_mix_id': 'mix-a',
          'intent_id': 'i1',
          'title': 'Hypnotize',
          'artist': 'System Of A Down',
          'release_year': 2005,
          'playing': false,
          'position_seconds': 10,
          'duration_seconds': 120,
          'stars': null,
          'rejected': false,
          'tags': <String>[],
          'album_index': 0,
          'tracks': [
            {'title': 'Attack', 'duration_seconds': 60},
            {'title': 'Dreaming', 'duration_seconds': 60},
          ],
        };
    hub = ShellViewHub(core: core);

    await pumpPlayer(tester, width: kShellWideBreakpoint);

    expect(find.text('Attack'), findsOneWidget);
    expect(
      find.text('System Of A Down · 2005 · Hypnotize'),
      findsOneWidget,
    );
  });
}
