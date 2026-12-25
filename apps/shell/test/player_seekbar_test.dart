import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/player/player_seekbar.dart';

void main() {
  test('reconcileSeekPosition keeps local while playing unless drifted', () {
    expect(
      reconcileSeekPosition(local: 10, snapshot: 11, playing: true),
      10,
    );
    expect(
      reconcileSeekPosition(local: 10, snapshot: 20, playing: true),
      20,
    );
    expect(
      reconcileSeekPosition(local: 10, snapshot: 11, playing: false),
      11,
    );
  });

  test('seekbarClock leaves minutes unpadded', () {
    expect(seekbarClock(9), '0:09');
    expect(seekbarClock(70), '1:10');
    // No leading zero on minutes; layout width comes from the duration label.
    expect(seekbarClock(9 * 60 + 59), '9:59');
    expect(seekbarClock(10 * 60), '10:00');
    expect(seekbarClock(20 * 60), '20:00');
  });

  test('trackBoundarySeconds returns internal cumulative marks only', () {
    expect(trackBoundarySeconds(const [], 180), isEmpty);
    expect(trackBoundarySeconds(const [180], 180), isEmpty);
    expect(
      trackBoundarySeconds(const [60, 90, 30], 180),
      [60.0, 150.0],
    );
  });

  test('trackStartSeconds includes 0:00 and internal starts', () {
    expect(trackStartSeconds(const [], 180), isEmpty);
    expect(trackStartSeconds(const [180], 180), isEmpty);
    expect(
      trackStartSeconds(const [60, 90, 30], 180),
      [0.0, 60.0, 150.0],
    );
  });

  test('sectionLabelAlignFront only back-aligns a too-wide last track', () {
    expect(
      sectionLabelAlignFront(
        labelWidth: 100,
        sectionWidth: 80,
        isLastTrack: false,
      ),
      isTrue,
    );
    expect(
      sectionLabelAlignFront(
        labelWidth: 40,
        sectionWidth: 80,
        isLastTrack: true,
      ),
      isTrue,
    );
    expect(
      sectionLabelAlignFront(
        labelWidth: 100,
        sectionWidth: 80,
        isLastTrack: true,
      ),
      isFalse,
    );
  });

  test('remoteUncertaintyEnd is known + 15m clamped to duration', () {
    expect(
      remoteUncertaintyEnd(
        knownSeconds: 120,
        durationSeconds: 3600,
        showUncertainty: true,
      ),
      1020,
    );
    expect(
      remoteUncertaintyEnd(
        knownSeconds: 3500,
        durationSeconds: 3600,
        showUncertainty: true,
      ),
      3600,
    );
    expect(
      remoteUncertaintyEnd(
        knownSeconds: 120,
        durationSeconds: 3600,
        showUncertainty: false,
      ),
      120,
    );
    expect(playheadReportThrottle, const Duration(minutes: 15));
  });

  testWidgets('remote playing paints status and keeps seek disabled',
      (tester) async {
    final ticks = StreamController<double>.broadcast();
    addTearDown(ticks.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: PlayerSeekbar(
              ticks: ticks.stream,
              snapshotSeconds: 120,
              durationSeconds: 3600,
              playing: true,
              onSeek: (_) async {},
              remoteStatusLabel: 'playing on Mac',
              remoteUncertainty: true,
              seekEnabled: false,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('remote-listening-status')), findsOneWidget);
    expect(find.text('playing on Mac'), findsOneWidget);
    // Display-only: drag must not move the known clock.
    final rail = find.byKey(const Key('player-seek-rail'));
    await tester.drag(rail, const Offset(80, 0));
    await tester.pump();
    expect(find.text('2:00'), findsOneWidget);
  });

  testWidgets('mix hover shows seek preview time under the cursor',
      (tester) async {
    final ticks = StreamController<double>.broadcast();
    addTearDown(ticks.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: PlayerSeekbar(
              ticks: ticks.stream,
              snapshotSeconds: 10,
              durationSeconds: 100,
              playing: true,
              onSeek: (_) async {},
            ),
          ),
        ),
      ),
    );

    final rail = find.byKey(const Key('player-seek-rail'));
    final box = tester.getRect(rail);
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    // Enter on the rail first so MouseRegion gets onEnter/onHover.
    final at = Offset(box.left + box.width * 0.4, box.center.dy);
    await gesture.addPointer(location: at);
    await tester.pump();
    await gesture.moveTo(at.translate(4, 0));
    await tester.pump();
    expect(find.byKey(const Key('seek-preview-time')), findsOneWidget);
  });

  testWidgets('hovered section seeks on first click', (tester) async {
    final ticks = StreamController<double>.broadcast();
    addTearDown(ticks.close);
    final sought = <double>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: PlayerSeekbar(
              ticks: ticks.stream,
              snapshotSeconds: 10,
              durationSeconds: 180,
              playing: true,
              albumIndex: 0,
              tracks: const [
                {'title': 'Alpha', 'duration_seconds': 60},
                {'title': 'Beta', 'duration_seconds': 90},
                {'title': 'Gamma', 'duration_seconds': 30},
              ],
              onSeek: (seconds) async {
                sought.add(seconds);
              },
            ),
          ),
        ),
      ),
    );

    final rail = find.byKey(const Key('player-seek-rail'));
    final box = tester.getRect(rail);
    // Hover over Beta (~middle of album timeline).
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(Offset(box.left + box.width * 0.5, box.center.dy));
    await tester.pump();
    expect(find.text('Beta'), findsOneWidget);

    await tester.tapAt(Offset(box.left + box.width * 0.5, box.center.dy));
    await tester.pump();
    expect(sought, [60.0]);
  });

  testWidgets(
      'starting non-current track keeps highlight for immediate in-track seek',
      (tester) async {
    final ticks = StreamController<double>.broadcast();
    addTearDown(ticks.close);
    final sought = <double>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: PlayerSeekbar(
              ticks: ticks.stream,
              snapshotSeconds: 10,
              durationSeconds: 180,
              playing: true,
              // Stays on track 0 so we cover the albumIndex lag case.
              albumIndex: 0,
              tracks: const [
                {'title': 'Alpha', 'duration_seconds': 60},
                {'title': 'Beta', 'duration_seconds': 90},
                {'title': 'Gamma', 'duration_seconds': 30},
              ],
              onSeek: (seconds) async {
                sought.add(seconds);
              },
            ),
          ),
        ),
      ),
    );

    final rail = find.byKey(const Key('player-seek-rail'));
    final box = tester.getRect(rail);
    // Mid-Beta on a 180s / 400px rail (pad accounted inside hit mapping).
    final betaMid = Offset(box.left + box.width * 0.5, box.center.dy);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(betaMid);
    await tester.pump();
    expect(find.text('Beta'), findsOneWidget);

    // First click starts Beta; section stays active (seek preview replaces the
    // title once the playhead is inside and in-track scrub is allowed).
    await tester.tapAt(betaMid);
    await tester.pump();
    expect(sought, [60.0]);
    expect(find.byKey(const Key('seek-preview-time')), findsOneWidget);

    // Second click (still highlighted, albumIndex not yet updated) seeks inside
    // — no re-arm tap and no mouse wiggle required.
    await tester.tapAt(betaMid);
    await tester.pump();
    expect(sought.length, 2);
    expect(sought.last, greaterThan(60.0));
    expect(sought.last, lessThan(150.0));
  });

  testWidgets(
      'section second tap keeps highlight after seeking to track start',
      (tester) async {
    final ticks = StreamController<double>.broadcast();
    addTearDown(ticks.close);
    final sought = <double>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerSeekbar(
            ticks: ticks.stream,
            snapshotSeconds: 10,
            durationSeconds: 180,
            playing: true,
            albumIndex: 0,
            tracks: const [
              {'title': 'Alpha', 'duration_seconds': 60},
              {'title': 'Beta', 'duration_seconds': 90},
              {'title': 'Gamma', 'duration_seconds': 30},
            ],
            onSeek: (seconds) async {
              sought.add(seconds);
            },
          ),
        ),
      ),
    );

    final beta = find.byKey(const Key('seek-section-track-1'));
    await tester.tap(beta);
    await tester.pump();
    expect(find.text('Beta'), findsOneWidget);
    expect(sought, isEmpty);

    await tester.tap(beta);
    await tester.pump();
    expect(sought, [60.0]);
    // Highlight survives the seek-to-start (label strip, no mouse hover).
    expect(find.text('Beta'), findsOneWidget);
  });

  testWidgets('hovered section strips artist prefix and packaging',
      (tester) async {
    final ticks = StreamController<double>.broadcast();
    addTearDown(ticks.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: PlayerSeekbar(
              ticks: ticks.stream,
              snapshotSeconds: 10,
              durationSeconds: 180,
              playing: true,
              albumIndex: 0,
              artist: 'System Of A Down',
              releaseYear: 2005,
              tracks: const [
                {
                  'title': 'System Of A Down - Attack (Official HD Video)',
                  'duration_seconds': 60,
                },
                {
                  'title': 'System Of A Down - Hypnotize (Official Video)',
                  'duration_seconds': 90,
                },
                {
                  'title': 'Lonely Day (Live aus Berlin)',
                  'duration_seconds': 30,
                },
              ],
              onSeek: (_) async {},
            ),
          ),
        ),
      ),
    );

    final rail = find.byKey(const Key('player-seek-rail'));
    final box = tester.getRect(rail);
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    // Hover middle track (Hypnotize).
    await gesture.moveTo(Offset(box.left + box.width * 0.5, box.center.dy));
    await tester.pump();
    expect(find.text('Hypnotize'), findsOneWidget);
    expect(
      find.text('System Of A Down - Hypnotize (Official Video)'),
      findsNothing,
    );
  });

  testWidgets('section first tap highlights; second on non-playing seeks start',
      (tester) async {
    final ticks = StreamController<double>.broadcast();
    addTearDown(ticks.close);
    final sought = <double>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerSeekbar(
            ticks: ticks.stream,
            snapshotSeconds: 10,
            durationSeconds: 180,
            playing: true,
            albumIndex: 0,
            bookmarkSeconds: 42,
            tracks: const [
              {'title': 'Alpha', 'duration_seconds': 60},
              {'title': 'Beta', 'duration_seconds': 90},
              {'title': 'Gamma', 'duration_seconds': 30},
            ],
            onSeek: (seconds) async {
              sought.add(seconds);
            },
          ),
        ),
      ),
    );

    expect(find.text('Beta'), findsNothing);
    final beta = find.byKey(const Key('seek-section-track-1'));
    await tester.tap(beta);
    await tester.pump();
    expect(find.text('Beta'), findsOneWidget);
    expect(sought, isEmpty);

    await tester.tap(beta);
    await tester.pump();
    expect(sought, [60.0]);
  });

  testWidgets('drag scrub freezes ticks until seek completes', (tester) async {
    final ticks = StreamController<double>.broadcast();
    addTearDown(ticks.close);
    final sought = <double>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: PlayerSeekbar(
              ticks: ticks.stream,
              snapshotSeconds: 10,
              durationSeconds: 100,
              playing: true,
              onSeek: (seconds) async {
                sought.add(seconds);
              },
            ),
          ),
        ),
      ),
    );

    ticks.add(12);
    await tester.pump();
    expect(find.text('0:12'), findsOneWidget);

    final rail = find.byKey(const Key('player-seek-rail'));
    final center = tester.getCenter(rail);
    // Drag across the rail — ticks must not overwrite the scrub target.
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(80, 0));
    await tester.pump();

    ticks.add(15);
    await tester.pump();
    expect(find.text('0:15'), findsNothing);
    expect(sought, isEmpty);

    await gesture.up();
    await tester.pump();
    expect(sought, isNotEmpty);
  });

  testWidgets('padded clocks keep the slider rail from shifting',
      (tester) async {
    final ticks = StreamController<double>.broadcast();
    addTearDown(ticks.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerSeekbar(
            ticks: ticks.stream,
            snapshotSeconds: 9 * 60 + 59,
            durationSeconds: 20 * 60,
            playing: true,
            onSeek: (_) async {},
          ),
        ),
      ),
    );

    expect(find.text('9:59'), findsOneWidget);
    final beforeLeft = tester.getTopLeft(find.byType(Slider)).dx;
    ticks.add(10 * 60);
    await tester.pump();
    expect(find.text('10:00'), findsOneWidget);
    expect(find.text('9:59'), findsNothing);
    expect(tester.getTopLeft(find.byType(Slider)).dx, beforeLeft);
  });

  testWidgets('album tracks paint section overlay and keep scrub freeze',
      (tester) async {
    final ticks = StreamController<double>.broadcast();
    addTearDown(ticks.close);
    final sought = <double>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerSeekbar(
            ticks: ticks.stream,
            snapshotSeconds: 10,
            durationSeconds: 180,
            playing: true,
            albumIndex: 0,
            tracks: const [
              {'title': 'A', 'duration_seconds': 60},
              {'title': 'B', 'duration_seconds': 90},
              {'title': 'C', 'duration_seconds': 30},
            ],
            onSeek: (seconds) async {
              sought.add(seconds);
            },
          ),
        ),
      ),
    );

    expect(find.byType(CustomPaint), findsWidgets);
    expect(find.text('0:10'), findsOneWidget);
    expect(find.text('3:00'), findsOneWidget);

    final rail = find.byKey(const Key('player-seek-rail'));
    final center = tester.getCenter(rail);
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    ticks.add(80);
    await tester.pump();
    expect(find.text('1:20'), findsNothing); // live tick ignored while dragging
    expect(sought, isEmpty);

    await gesture.up();
    await tester.pump();
    expect(sought, isNotEmpty);
  });

  testWidgets('rail snap follows SoftSkipPolicy at the 10s and 1s boundaries',
      (tester) async {
    final ticks = StreamController<double>.broadcast();
    addTearDown(ticks.close);
    final sought = <double>[];

    Future<void> tapAt(
      double seconds, {
      required double playhead,
      required double bookmark,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerSeekbar(
              key: UniqueKey(),
              ticks: ticks.stream,
              snapshotSeconds: playhead,
              durationSeconds: 100,
              playing: true,
              bookmarkSeconds: bookmark,
              onSeek: (target) async {
                sought.add(target);
              },
            ),
          ),
        ),
      );
      final box = tester.getRect(find.byKey(const Key('player-seek-rail')));
      // Rail paint and hit mapping are inset 8px on each side.
      final x = box.left + 8 + (box.width - 16) * seconds / 100;
      await tester.tapAt(Offset(x, box.center.dy));
      await tester.pump();
    }

    // Bookmark at exactly 10s: the early live playhead is not a snap target.
    await tapAt(4, playhead: 2, bookmark: 10);
    expect(sought.single, closeTo(4, 0.2));

    // Below 1s there is no bookmark to snap to.
    sought.clear();
    await tapAt(2.5, playhead: 50, bookmark: 0.5);
    expect(sought.single, closeTo(2.5, 0.2));
  });
}
