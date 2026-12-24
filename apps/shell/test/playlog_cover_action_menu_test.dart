import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/playlog/playlog_screen.dart';

void main() {
  String labelOf(PopupMenuEntry<String> entry) {
    final item = entry as PopupMenuItem<String>;
    final row = item.child! as Row;
    final text = row.children.whereType<Expanded>().single.child as Text;
    return text.data!;
  }

  List<String> labels(List<PopupMenuEntry<String>> items) =>
      items.map(labelOf).toList();

  test('past offset: Play now + enqueue front/back; play disabled without file',
      () {
    final disabled = playlogCoverActionItems(
      offset: -1,
      canPlay: false,
      livePlaying: false,
      listeningMode: 'playing',
    );
    expect(labels(disabled), [
      'Play now',
      'Enqueue front',
      'Enqueue back',
    ]);
    expect((disabled[0] as PopupMenuItem<String>).enabled, isFalse);

    final enabled = playlogCoverActionItems(
      offset: -2,
      canPlay: true,
      livePlaying: false,
      listeningMode: 'playing',
    );
    expect((enabled[0] as PopupMenuItem<String>).enabled, isTrue);

    final switchOnly = playlogCoverActionItems(
      offset: -1,
      canPlay: true,
      livePlaying: false,
      listeningMode: 'playing',
      canSwitchIntent: true,
    );
    expect(labels(switchOnly), ['Focus intent']);
  });

  test('current offset: full transport with mode disable', () {
    final playing = playlogCoverActionItems(
      offset: 0,
      canPlay: true,
      livePlaying: true,
      listeningMode: 'playing',
    );
    expect(labels(playing), [
      'Play',
      'Pause',
      'Mark played',
      'Stop',
      'Skip',
    ]);
    expect((playing[0] as PopupMenuItem<String>).enabled, isFalse); // Play
    expect((playing[1] as PopupMenuItem<String>).enabled, isTrue); // Pause
    expect((playing[2] as PopupMenuItem<String>).enabled, isTrue); // Mark
    expect((playing[3] as PopupMenuItem<String>).enabled, isTrue); // Stop

    final paused = playlogCoverActionItems(
      offset: 0,
      canPlay: true,
      livePlaying: false,
      listeningMode: 'paused',
    );
    expect((paused[0] as PopupMenuItem<String>).enabled, isTrue); // Play
    expect((paused[1] as PopupMenuItem<String>).enabled, isFalse); // Pause
    expect((paused[2] as PopupMenuItem<String>).enabled, isTrue); // Mark
    expect((paused[3] as PopupMenuItem<String>).enabled, isTrue); // Stop
  });

  test('next offset: Play now only', () {
    final items = playlogCoverActionItems(
      offset: 1,
      canPlay: true,
      livePlaying: false,
      listeningMode: 'playing',
    );
    expect(labels(items), ['Play now']);
  });

  test('later upcoming: Play now + enqueue front; play disabled without file',
      () {
    final items = playlogCoverActionItems(
      offset: 3,
      canPlay: false,
      livePlaying: false,
      listeningMode: 'playing',
    );
    expect(labels(items), ['Play now', 'Enqueue front']);
    expect((items[0] as PopupMenuItem<String>).enabled, isFalse);
  });
}
