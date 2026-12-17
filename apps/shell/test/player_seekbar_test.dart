import 'dart:async';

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

  test('seekbarClock pads minutes to the duration digit width', () {
    expect(seekbarClock(9, 100), '0:09');
    expect(seekbarClock(70, 100), '1:10');
    // Duration ≥ 10 minutes → two-digit minutes so 9:59 → 10:00 stays same width.
    expect(seekbarClock(9 * 60 + 59, 20 * 60), '09:59');
    expect(seekbarClock(10 * 60, 20 * 60), '10:00');
    expect(seekbarClock(20 * 60, 20 * 60), '20:00');
  });

  test('trackBoundarySeconds returns internal cumulative marks only', () {
    expect(trackBoundarySeconds(const [], 180), isEmpty);
    expect(trackBoundarySeconds(const [180], 180), isEmpty);
    expect(
      trackBoundarySeconds(const [60, 90, 30], 180),
      [60.0, 150.0],
    );
  });

  testWidgets('onChangeStart freezes ticks so tap-to-seek keeps the target',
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
            durationSeconds: 100,
            playing: true,
            onSeek: (seconds) async {
              sought.add(seconds);
            },
          ),
        ),
      ),
    );

    ticks.add(12);
    await tester.pump();
    expect(find.text('0:12'), findsOneWidget);

    final slider = tester.widget<Slider>(find.byType(Slider));
    // Pointer-down freeze (tap and drag) — ticks must not rebuild the value
    // back to the live playhead before onChangeEnd.
    expect(slider.onChangeStart, isNotNull);
    slider.onChangeStart!(40);
    await tester.pump();
    slider.onChanged!(40);
    await tester.pump();

    ticks.add(15);
    await tester.pump();
    expect(find.text('0:40'), findsOneWidget);
    expect(find.text('0:15'), findsNothing);
    expect(sought, isEmpty);

    slider.onChangeEnd!(40);
    await tester.pump();
    expect(sought, [40]);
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

    expect(find.text('09:59'), findsOneWidget);
    final beforeLeft = tester.getTopLeft(find.byType(Slider)).dx;
    ticks.add(10 * 60);
    await tester.pump();
    expect(find.text('10:00'), findsOneWidget);
    expect(find.text('09:59'), findsNothing);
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

    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChangeStart!(70);
    await tester.pump();
    slider.onChanged!(70);
    await tester.pump();
    ticks.add(80);
    await tester.pump();
    expect(find.text('1:10'), findsOneWidget);
    expect(sought, isEmpty);

    slider.onChangeEnd!(70);
    await tester.pump();
    expect(sought, [70]);
  });
}
