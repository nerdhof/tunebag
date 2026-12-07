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
}
