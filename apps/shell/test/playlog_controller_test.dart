import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/playlog/playlog_controller.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';


final _now = DateTime.utc(2026, 12, 7, 12);

Future<void> settle() => Future<void>.delayed(Duration.zero);

Map<String, dynamic> row(
  String id,
  int offset, {
  int? stars,
  bool rejected = false,
  DateTime? rejectedAt,
  bool? softFlag,
  String cacheStatus = 'cached',
  bool playable = true,
  bool? matchesIntentFilter,
  String? switchIntentId,
}) {
  final map = <String, dynamic>{
    'offset': offset,
    'id': id,
    'title': 'Title $id',
    'stars': stars,
    'rejected': rejected,
    'rejected_at': rejectedAt?.toIso8601String(),
    'soft_rejected': softFlag ?? false,
    'cache_status': cacheStatus,
    'playable': playable,
    'size_bytes': 2048,
  };
  if (offset < 0) {
    map['matches_intent_filter'] = matchesIntentFilter ?? true;
    map['switch_intent_id'] = switchIntentId;
  }
  return map;
}

Map<String, dynamic> snapshot(
  List<Map<String, dynamic>> items, {
  bool playing = false,
}) =>
    {'intent_id': 'i1', 'playing': playing, 'items': items};

class Rig {
  Rig() {
    core = FakeDeviceCoreClient()
      ..intentSummaries = [
        const IntentSummary(id: 'i1', name: 'One'),
        const IntentSummary(id: 'i2', name: 'Two'),
      ];
    decode = FakeDecodePort();
    playback = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );
    hub = ShellViewHub(core: core);
    controller = PlaylogController(
      core: core,
      playback: playback,
      hub: hub,
      clock: () => _now,
    );
    addTearDown(() async {
      controller.dispose();
      await hub.dispose();
    });
  }

  late final FakeDeviceCoreClient core;
  late final FakeDecodePort decode;
  late final ShellPlaybackController playback;
  late final ShellViewHub hub;
  late final PlaylogController controller;

  /// Playlog snapshots the Device would return, in order of pulls.
  /// Idle-shaped: no offset 0; upcoming from +1; [anchor_mix_id] is Play intent target.
  Map<String, dynamic> current = {
    'intent_id': 'i1',
    'playing': false,
    'anchor_mix_id': 'a',
    'items': [
      row('a', 1, stars: 2),
      row('b', 2),
      row('p', -1),
    ],
  };

  Future<void> boot() async {
    core.snapshotHooks['playlog'] = () async => current;
    await hub.attach();
    await controller.start();
  }

  PlaylogRowView rowFor(String id) =>
      controller.rows.firstWhere((r) => r.id == id);

  int pulls(String section) =>
      core.snapshotPulls.where((s) => s == section).length;
}

void main() {
  group('live paint from ShellViewHub', () {
    test('start resolves the first Intent, scopes the hub and paints rows',
        () async {
      final r = Rig();
      await r.boot();

      expect(r.controller.intentId, 'i1');
      expect(r.hub.playbackIntentId, 'i1');
      expect(r.core.playlogIntentIds, ['i1']);
      expect(r.controller.rows.map((x) => x.id), ['p', 'a', 'b']);
      expect(r.playback.intentId, 'i1');
    });

    test('rows come back in offset order with the hub as sole source',
        () async {
      final r = Rig();
      await r.boot();

      expect(r.controller.rows.map((x) => x.offset), [-1, 1, 2]);
      expect(r.hub.view(ShellSection.playlog).snapshot, isNotNull);
    });

    test('soft notice from a Peer / local Catalog change repaints the Playlog',
        () async {
      final r = Rig();
      await r.boot();
      var paints = 0;
      r.controller.addListener(() => paints++);

      r.current = snapshot([
        row('a', 0, stars: 5), // Peer synced a Rating
        row('b', 1),
        row('c', 2), // Sequence fillup landed a new Release
        row('p', -1),
      ]);
      r.core.emitSectionNotice('playlog');
      await settle();

      expect(paints, greaterThan(0));
      expect(r.rowFor('a').data['stars'], 5);
      expect(r.controller.rows.map((x) => x.id), contains('c'));
    });

    test('an intents notice reloads the Intent list', () async {
      final r = Rig();
      await r.boot();
      r.core.intentSummaries = [const IntentSummary(id: 'i1', name: 'One')];

      r.core.emitSectionNotice('intents');
      await settle();

      expect(r.controller.intents.map((i) => i.id), ['i1']);
    });

    test('Intent removed under us falls back to the first remaining Intent',
        () async {
      final r = Rig();
      await r.boot();
      await r.controller.selectIntent('i2');
      r.core.intentSummaries = [const IntentSummary(id: 'i1', name: 'One')];

      r.core.emitSectionNotice('intents');
      await settle();

      expect(r.controller.intentId, 'i1');
      expect(r.hub.playbackIntentId, 'i1');
    });
  });

  group('annotate verbs', () {
    test('Rate shows pending stars immediately, hard apply commits and clears',
        () async {
      final r = Rig();
      await r.boot();
      final gate = Completer<void>();
      r.core.mutationHooks['rate'] = () => gate.future;

      final done = r.controller.rate('a', 4);
      await settle();

      expect(r.rowFor('a').data['stars'], 4);
      expect(r.rowFor('a').ratePending, isTrue);

      r.current = snapshot([row('a', 0, stars: 4), row('b', 1), row('p', -1)]);
      gate.complete();
      await done;

      expect(r.core.mutationCalls, ['rate:a:4']);
      expect(r.rowFor('a').ratePending, isFalse);
      expect(r.rowFor('a').data['stars'], 4);
      // Hard intake: Playlog + player (mixes soft-refresh from annotate notices).
      expect(r.pulls('playlog'), 2);
      expect(r.pulls('player'), 1);
      expect(r.controller.lastError, isNull);
    });

    test('failed Rate drops its pending entry and surfaces the error',
        () async {
      final r = Rig();
      await r.boot();
      r.core.mutationHooks['rate'] = () async => throw StateError('offline');

      await r.controller.rate('a', 5);

      expect(r.rowFor('a').ratePending, isFalse);
      expect(r.rowFor('a').data['stars'], 2); // confirmed value wins
      expect(r.controller.lastError, contains('offline'));
      expect(r.pulls('playlog'), 1); // no hard refresh after a failed write
    });

    test('Reject pends as Soft Rejected, then commits from the hard apply',
        () async {
      final r = Rig();
      await r.boot();
      final gate = Completer<void>();
      r.core.mutationHooks['reject'] = () => gate.future;

      final done = r.controller.reject('b');
      await settle();

      expect(r.rowFor('b').rejectKind, PlaylogRejectKind.soft);
      expect(r.rowFor('b').rejectPending, isTrue);

      r.current = snapshot([
        row('a', 0, stars: 2),
        row('b', 1, rejected: true, rejectedAt: _now, softFlag: true),
        row('p', -1),
      ]);
      gate.complete();
      await done;

      expect(r.core.mutationCalls, ['reject:b']);
      expect(r.rowFor('b').rejectPending, isFalse);
      expect(r.rowFor('b').rejectKind, PlaylogRejectKind.soft);
    });

    test('Reject on Current advances via rejectAndContinue, not mixReject',
        () async {
      final r = Rig();
      r.current = snapshot([
        row('cur', 0, stars: 2),
        row('b', 1),
        row('p', -1),
      ], playing: true);
      r.core.snapshotHooks['player'] = () async => {
            'intent_id': 'i1',
            'focused_intent_id': 'i1',
            'current_mix_id': 'cur',
            'playing': true,
          };
      await r.boot();
      expect(r.rowFor('cur').isCurrent, isTrue);
      final playlogBefore = r.pulls('playlog');
      final playerBefore = r.pulls('player');

      r.current = snapshot([
        row('b', 0, stars: 2),
        row('p', -1),
      ], playing: true);
      await r.controller.rejectCurrentAndContinue();

      expect(r.core.rejectAndContinueCalls, ['i1']);
      expect(r.core.mutationCalls, isNot(contains('reject:cur')));
      expect(r.pulls('playlog'), greaterThan(playlogBefore));
      expect(r.pulls('player'), greaterThan(playerBefore));
    });

    test('Reject and Rate on one Release do not clobber each other', () async {
      final r = Rig();
      await r.boot();
      final rateGate = Completer<void>();
      final rejectGate = Completer<void>();
      r.core.mutationHooks['rate'] = () => rateGate.future;
      r.core.mutationHooks['reject'] = () => rejectGate.future;

      unawaited(r.controller.rate('b', 3));
      unawaited(r.controller.reject('b'));
      await settle();

      expect(r.rowFor('b').ratePending, isTrue);
      expect(r.rowFor('b').rejectPending, isTrue);
      expect(r.rowFor('b').data['stars'], 3);
      expect(r.rowFor('b').rejectKind, PlaylogRejectKind.soft);

      rateGate.complete();
      rejectGate.complete();
      await settle();
    });

    test('Un-reject pends back to a normal row and failure restores it',
        () async {
      final r = Rig();
      r.current = snapshot([
        row('a', 0),
        row('b', 1, rejected: true, rejectedAt: _now, softFlag: true),
      ]);
      await r.boot();
      final gate = Completer<void>();
      r.core.mutationHooks['unreject'] = () => gate.future;

      final done = r.controller.unreject('b');
      await settle();
      expect(r.rowFor('b').rejectKind, PlaylogRejectKind.none);
      expect(r.rowFor('b').unrejectPending, isTrue);

      gate.completeError(StateError('refused'));
      await done;

      expect(r.rowFor('b').unrejectPending, isFalse);
      expect(r.rowFor('b').rejectKind, PlaylogRejectKind.soft);
      expect(r.controller.lastError, contains('refused'));
    });

    test('Tag is a hard mutation with no pending overlay', () async {
      final r = Rig();
      await r.boot();

      await r.controller.tag('a', 'chill');

      expect(r.core.mutationCalls, ['tag:a:chill']);
      expect(r.hub.view(ShellSection.playlog).pending, isEmpty);
      expect(r.pulls('playlog'), 2);
      expect(r.pulls('player'), 1);
    });

    test('Untag is a hard mutation with no pending overlay', () async {
      final r = Rig();
      await r.boot();

      await r.controller.untag('a', 'chill');

      expect(r.core.mutationCalls, ['untag:a:chill']);
      expect(r.hub.view(ShellSection.playlog).pending, isEmpty);
      expect(r.pulls('playlog'), 2);
      expect(r.pulls('player'), 1);
    });

    test('suggestTags returns catalog tags from Device core', () async {
      final r = Rig();
      r.core.mixTags['a'] = ['house', 'ambient'];
      r.core.mixTags['b'] = ['house'];
      await r.boot();

      final all = await r.controller.suggestTags();
      expect(all, ['house', 'ambient']);
      final prefix = await r.controller.suggestTags(query: 'ho');
      expect(prefix, ['house']);
      // Prefix reuses the hub cache (one empty-query tagsSuggest).
      expect(r.core.tagsSuggestCalls, 1);
    });

    test('suggestTags second empty query does not re-hit Device core', () async {
      final r = Rig();
      r.core.mixTags['a'] = ['house'];
      await r.boot();

      expect(await r.controller.suggestTags(), ['house']);
      expect(await r.controller.suggestTags(), ['house']);
      expect(r.core.tagsSuggestCalls, 1);
    });

    test('Tag add inserts into available-tags cache', () async {
      final r = Rig();
      r.core.mixTags['a'] = ['house'];
      await r.boot();
      await r.controller.suggestTags();

      await r.controller.tag('a', 'ambient');

      expect(r.hub.availableTags, contains('ambient'));
      expect(await r.controller.suggestTags(query: 'am'), ['ambient']);
      expect(r.core.tagsSuggestCalls, 1);
    });
  });

  group('Soft / Hard Rejected visibility (UI-ACTIONS)', () {
    test('rejected under 5 minutes is Soft: ✕ with size', () async {
      final r = Rig();
      r.current = snapshot([
        row('a', 0),
        row('b', 1,
            rejected: true,
            rejectedAt: _now.subtract(const Duration(minutes: 4, seconds: 59)),
            softFlag: true),
      ]);
      await r.boot();

      final b = r.rowFor('b');
      expect(b.rejectKind, PlaylogRejectKind.soft);
      expect(b.statusGlyph, '✕');
      expect(b.showSize, isTrue);
    });

    test(
        'rejected 5 minutes or older is Hard: ✕ without size, even when the '
        'Device flag is stale', () async {
      final r = Rig();
      r.current = snapshot([
        row('a', 0),
        row('b', 1,
            rejected: true,
            rejectedAt: _now.subtract(const Duration(minutes: 5)),
            softFlag: true), // pulled while still soft
      ]);
      await r.boot();

      final b = r.rowFor('b');
      expect(b.rejectKind, PlaylogRejectKind.hard);
      expect(b.statusGlyph, '✕');
      expect(b.showSize, isFalse);
    });

    test('without Reject time the Device soft flag decides', () async {
      final r = Rig();
      r.current = snapshot([
        row('a', 0, rejected: true, softFlag: true),
        row('b', 1, rejected: true, softFlag: false),
      ]);
      await r.boot();

      expect(r.rowFor('a').rejectKind, PlaylogRejectKind.soft);
      expect(r.rowFor('b').rejectKind, PlaylogRejectKind.hard);
    });

    test('Not Rejected rows keep the Cache glyphs', () async {
      final r = Rig();
      r.current = snapshot([
        row('a', 0, cacheStatus: 'cached'),
        row('b', 1, cacheStatus: 'loading'),
        row('c', 2, cacheStatus: 'pending'),
        row('d', 3, cacheStatus: 'failed'),
        row('e', 4, cacheStatus: 'later'),
      ]);
      await r.boot();

      expect(r.controller.rows.map((x) => x.statusGlyph),
          ['✓', '←', '⋮ pending', '! failed', '» later']);
      // Cached rows may show size; Soft Rejected is the other size case.
      expect(r.rowFor('a').showSize, isTrue);
      expect(
        r.controller.rows.where((x) => x.id != 'a').every((x) => !x.showSize),
        isTrue,
      );
      expect(r.rowFor('b').isDownloading, isTrue);
      expect(r.rowFor('b').progressLabel, '← …');
    });

    test('Rejected rows are not playable', () async {
      final r = Rig();
      r.current = snapshot([
        row('a', 0, playable: true),
        row('b', 1,
            rejected: true, rejectedAt: _now, softFlag: true, playable: true),
      ]);
      await r.boot();

      expect(r.rowFor('a').canPlay, isTrue);
      expect(r.rowFor('b').canPlay, isFalse);
    });
  });

  group('Drop from sequence', () {
    test('upcoming Drop greys the row via hub pending until hard apply',
        () async {
      final r = Rig();
      await r.boot();
      final gate = Completer<void>();
      r.core.mutationHooks['drop'] = () => gate.future;

      final done = r.controller.dropFromSequence('b');
      await settle();

      expect(r.rowFor('b').dropPending, isTrue);
      expect(r.rowFor('b').canDrop, isFalse);
      expect(
          r.hub.view(ShellSection.playlog).pending.single.verb, HubVerb.drop);

      r.current = snapshot([row('a', 0, stars: 2), row('c', 1), row('p', -1)]);
      gate.complete();
      await done;

      expect(r.core.mutationCalls, ['drop:i1:b']);
      expect(r.controller.rows.map((x) => x.id), ['p', 'a', 'c']);
      expect(r.hub.view(ShellSection.playlog).pending, isEmpty);
      // Drop trims the Sequence: Intents are hard-refreshed too.
      expect(r.pulls('intents'), 1);
    });

    test('failed Drop un-greys the row and surfaces the error', () async {
      final r = Rig();
      await r.boot();
      r.core.mutationHooks['drop'] = () async => throw StateError('nope');

      await r.controller.dropFromSequence('b');

      expect(r.rowFor('b').dropPending, isFalse);
      expect(r.controller.lastError, contains('nope'));
    });

    test('only upcoming rows can be dropped (not past or live current)',
        () async {
      final r = Rig();
      r.current = {
        'intent_id': 'i1',
        'playing': true,
        'anchor_mix_id': 'a',
        'items': [
          row('a', 0, stars: 2),
          row('b', 1),
          row('p', -1),
        ],
      };
      await r.boot();

      expect(r.rowFor('p').canDrop, isFalse);
      expect(r.rowFor('a').canDrop, isFalse);
      expect(r.rowFor('b').canDrop, isTrue);

      await r.controller.dropFromSequence('a');
      await r.controller.dropFromSequence('p');
      expect(r.core.mutationCalls, isEmpty);
    });
  });

  group('Queue next from past', () {
    test('only past rows without a local File can Queue next', () async {
      final r = Rig();
      r.current = snapshot([
        row('a', 0, playable: true),
        row('b', 1, playable: true),
        row('cached-past', -1, playable: true, cacheStatus: 'cached'),
        row('absent-past', -2, playable: false, cacheStatus: 'absent'),
        row('rejected-past', -3,
            playable: false,
            rejected: true,
            rejectedAt: _now,
            softFlag: true,
            cacheStatus: 'absent'),
      ]);
      await r.boot();

      expect(r.rowFor('a').canQueueNext, isFalse);
      expect(r.rowFor('b').canQueueNext, isFalse);
      expect(r.rowFor('cached-past').canQueueNext, isFalse);
      expect(r.rowFor('absent-past').canQueueNext, isTrue);
      expect(r.rowFor('rejected-past').canQueueNext, isFalse);
    });

    test('queueNext places front on the browsed Intent and hard-refreshes',
        () async {
      final r = Rig();
      r.current = snapshot([
        row('a', 0),
        row('absent-past', -1, playable: false, cacheStatus: 'absent'),
      ]);
      await r.boot();
      r.core.snapshotPulls.clear();

      await r.controller.queueNext('absent-past');

      expect(r.core.mutationCalls, ['queue:i1:absent-past:front']);
      expect(r.core.snapshotPulls.toSet(), {'intents', 'playlog'});
    });

    test('queueNext no-ops for playable past or upcoming', () async {
      final r = Rig();
      r.current = snapshot([
        row('a', 0),
        row('b', 1),
        row('p', -1, playable: true),
      ]);
      await r.boot();

      await r.controller.queueNext('p');
      await r.controller.queueNext('b');
      expect(r.core.mutationCalls, isEmpty);
    });

    test('non-matching past shows ⇄ and cannot Queue next', () async {
      final r = Rig();
      r.current = snapshot([
        row('a', 0),
        row(
          'mismatch',
          -1,
          playable: false,
          cacheStatus: 'absent',
          matchesIntentFilter: false,
          switchIntentId: 'i2',
        ),
        row(
          'match-absent',
          -2,
          playable: false,
          cacheStatus: 'absent',
          matchesIntentFilter: true,
        ),
      ]);
      await r.boot();

      expect(r.rowFor('mismatch').canSwitchIntent, isTrue);
      expect(r.rowFor('mismatch').canQueueNext, isFalse);
      expect(r.rowFor('match-absent').canSwitchIntent, isFalse);
      expect(r.rowFor('match-absent').canQueueNext, isTrue);

      await r.controller.queueNext('mismatch');
      expect(r.core.mutationCalls, isEmpty);
    });

    test('focusSwitchIntent Focuses the switch Intent without playing',
        () async {
      final r = Rig();
      r.current = snapshot([
        row('a', 0),
        row(
          'mismatch',
          -1,
          playable: true,
          matchesIntentFilter: false,
          switchIntentId: 'i2',
        ),
      ]);
      await r.boot();

      await r.controller.focusSwitchIntent(r.rowFor('mismatch'));

      expect(r.core.focusIntentIds, ['i2']);
      expect(r.controller.intentId, 'i2');
      expect(r.core.previousRestoreCalls, isEmpty);
      expect(r.core.playIntentCalls, isEmpty);
      expect(r.core.beginTransportMixIds, isEmpty);
    });

    test('playRow on non-matching past Focuses instead of Previous', () async {
      final r = Rig();
      r.current = snapshot([
        row('a', 0),
        row(
          'mismatch',
          -1,
          playable: true,
          matchesIntentFilter: false,
          switchIntentId: 'i2',
        ),
      ]);
      await r.boot();

      await r.controller.playRow(r.rowFor('mismatch'));

      expect(r.core.focusIntentIds, ['i2']);
      expect(r.core.previousRestoreCalls, isEmpty);
    });
  });

  group('Intent select + Play intent', () {
    test(
        'select commits Focus intent to the Device core and scopes Playlog '
        'pulls without switching playback', () async {
      final r = Rig();
      await r.boot();

      await r.controller.selectIntent('i2');

      expect(r.core.focusIntentIds, ['i2']);
      expect(r.controller.intentId, 'i2');
      expect(r.hub.playbackIntentId, 'i2');
      expect(r.core.playlogIntentIds.last, 'i2');
      expect(r.playback.intentId, 'i1');
      expect(r.core.beginTransportMixIds, isEmpty);
      expect(r.core.pauseCalls, 0);
    });

    test('a refused Focus keeps the previous Intent and reports the error',
        () async {
      final r = Rig();
      await r.boot();
      r.core.focusIntentError = StateError('unknown intent i2');

      await r.controller.selectIntent('i2');

      expect(r.controller.intentId, 'i1');
      expect(r.hub.playbackIntentId, 'i1');
      expect(r.controller.lastError, contains('unknown intent'));
    });

    test(
        'playRow after Focus does not send a stale Sequence mix against the '
        'new Intent (Skip to INVOKE_FAILED)', () async {
      final r = Rig();
      r.core.playableResult = const PlayablePathResult.ready(
        path: '/tmp/a.m4a',
        startSeconds: 0,
      );
      await r.boot();

      // Post-Focus, pre-refresh: dropdown Intent is i2, hub still paints i1.
      r.controller.intentId = 'i2';
      r.hub.playbackIntentId = 'i2';
      expect(r.controller.snapshotIntentId, 'i1');
      expect(r.rowFor('a').isUpcoming, isTrue);

      await r.controller.playRow(r.rowFor('a'));

      // Toolbar-style Play intent (no mixId). Sending (i2, a) is the bug:
      // core refuses "Release does not match Intent filter" → INVOKE_FAILED.
      expect(r.controller.lastError, isNull);
      expect(r.core.playIntentCalls, [(intentId: 'i2', mixId: null)]);
    });

    test('Focus leaves the painted rows until the hard refresh replaces them',
        () async {
      final r = Rig();
      await r.boot();
      final gate = Completer<Map<String, dynamic>>();
      r.core.snapshotHooks['playlog'] = () => gate.future;

      final done = r.controller.selectIntent('i2');
      await settle();

      expect(r.controller.intentId, 'i2');
      expect(r.controller.rows.map((x) => x.id), ['p', 'a', 'b']);

      gate.complete({'intent_id': 'i2', 'items': [row('c', 1)]});
      await done;

      expect(r.controller.rows.map((x) => x.id), ['c']);
    });

    test(
        'toolbar ▶ before the refresh is Play intent, not a Pause or resume '
        'read from the previous Intent', () async {
      final r = Rig();
      r.core.playableResult = const PlayablePathResult.ready(
        path: '/tmp/a.m4a',
        startSeconds: 0,
      );
      r.current = snapshot([row('a', 0)], playing: true);
      await r.boot();

      // Post-Focus, pre-refresh: dropdown is i2, hub still paints i1 playing.
      r.controller.intentId = 'i2';

      expect(r.controller.playing, isFalse);
      await r.controller.playIntentOrPause();

      expect(r.core.pauseCalls, 0);
      expect(r.core.playIntentCalls, [(intentId: 'i2', mixId: null)]);
    });

    test(
        'Drop on a row painted for the previous Intent does not reach the new '
        'Intent', () async {
      final r = Rig();
      await r.boot();

      // Post-Focus, pre-refresh: `b` is upcoming on i1, the dropdown says i2.
      r.controller.intentId = 'i2';
      await r.controller.dropFromSequence('b');

      expect(r.core.mutationCalls, isEmpty);
    });

    test(
        'Queue on a row painted for the previous Intent does not reach the '
        'new Intent', () async {
      final r = Rig();
      r.current = snapshot([
        row('a', 0),
        row('b', 1),
        row('absent-past', -1, playable: false, cacheStatus: 'absent'),
      ]);
      await r.boot();

      // Post-Focus, pre-refresh: rows are i1's, the dropdown says i2.
      r.controller.intentId = 'i2';
      await r.controller
          .queueOnBrowsedIntent(mixId: 'b', position: 'front');
      await r.controller.queueNext('absent-past');

      expect(r.core.mutationCalls, isEmpty);
    });

    test('a Focus synced from another Device moves the dropdown', () async {
      final r = Rig();
      await r.boot();
      r.current = {...r.current, 'intent_id': 'i2', 'focused_intent_id': 'i2'};

      await r.hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
      await settle();

      expect(r.controller.intentId, 'i2');
      expect(r.hub.playbackIntentId, 'i2');
    });

    test('start preselects mesh Focus when the hub snapshot already has it',
        () async {
      final r = Rig();
      r.current = {
        ...r.current,
        'intent_id': 'i2',
        'focused_intent_id': 'i2',
      };
      r.core.snapshotHooks['playlog'] = () async => r.current;
      await r.hub.attach();
      // Seed like Shell bootstrap: pull before PlaylogScreen mounts.
      r.hub.playbackIntentId = 'i1';
      await r.hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
      await settle();

      await r.controller.start();

      expect(r.controller.intentId, 'i2');
      expect(r.hub.playbackIntentId, 'i2');
      // Adopt-only: remount must not re-commit Focus.
      expect(r.core.focusIntentIds, isEmpty);
    });

    test('toolbar Play intent plays the selected Intent (not a Switch)',
        () async {
      final r = Rig();
      r.core.playableResult = const PlayablePathResult.ready(
        path: '/tmp/a.m4a',
        startSeconds: 0,
      );
      await r.boot();
      await r.controller.selectIntent('i2');

      await r.controller.playIntentOrPause();

      expect(r.core.playIntentCalls, [(intentId: 'i2', mixId: null)]);
      expect(r.playback.intentId, 'i2');
      expect(r.core.beginTransportMixIds, isEmpty); // core armed transport
      expect(r.decode.loadCalls, 1);
    });

    test('toolbar pauses when the browsed Intent is already playing',
        () async {
      final r = Rig();
      r.current = snapshot([row('a', 0)], playing: true);
      await r.boot();

      await r.controller.playIntentOrPause();

      expect(r.core.pauseCalls, 1);
      expect(r.decode.loadCalls, 0);
    });
  });

  group('resume vs Play intent (story 14)', () {
    Map<String, dynamic> pausedSnapshot({
      required bool head,
      List<Map<String, dynamic>>? items,
    }) =>
        {
          'intent_id': 'i1',
          'playing': false,
          'listening_mode': 'paused',
          'current_mix_id': 'a',
          'current_is_focused_head': head,
          'items': items ?? [row('a', 0), row('b', 1), row('p', -1)],
        };

    Rig pausedRig({required bool head}) {
      final r = Rig();
      r.core.playableResult = const PlayablePathResult.ready(
        path: '/tmp/a.m4a',
        startSeconds: 0,
      );
      r.current = pausedSnapshot(head: head);
      r.core.snapshotHooks['player'] = () async => {
            'current_mix_id': 'a',
            'position_seconds': 42.0,
            'playing': false,
            'listening_mode': 'paused',
          };
      r.core.resumeListeningResult = {
        'mixId': 'a',
        'intentId': 'i1',
        'playing': true,
        'positionSeconds': 42.0,
      };
      return r;
    }

    test('row ▶ on the paused Current resumes instead of Play intent',
        () async {
      final r = pausedRig(head: true);
      await r.boot();

      await r.controller.playRow(r.rowFor('a'));

      expect(r.core.playIntentCalls, isEmpty);
      expect(r.core.resumeListeningCalls, 1);
      expect(r.core.beginTransportMixIds, isEmpty);
      expect(r.decode.loadCalls, 1);
    });

    test('row ▶ on another row while paused is still Play intent', () async {
      final r = pausedRig(head: true);
      await r.boot();

      await r.controller.playRow(r.rowFor('b'));

      expect(r.core.playIntentCalls, [(intentId: 'i1', mixId: 'b')]);
    });

    test('toolbar ▶ resumes a paused Current that is the Focused head',
        () async {
      final r = pausedRig(head: true);
      await r.boot();

      await r.controller.playIntentOrPause();

      expect(r.core.playIntentCalls, isEmpty);
      expect(r.core.resumeListeningCalls, 1);
      expect(r.core.beginTransportMixIds, isEmpty);
      expect(r.decode.loadCalls, 1);
    });

    test('toolbar ▶ is Play intent when the paused Current is not the head',
        () async {
      final r = pausedRig(head: false);
      await r.boot();

      await r.controller.playIntentOrPause();

      expect(r.core.playIntentCalls, [(intentId: 'i1', mixId: null)]);
    });
  });

  group('row transport', () {
    test('playRow is Play intent with the row mix and hard-refreshes',
        () async {
      final r = Rig();
      r.core.playableResult = const PlayablePathResult.ready(
        path: '/tmp/b.m4a',
        startSeconds: 0,
      );
      await r.boot();
      final before = r.pulls('playlog');

      await r.controller.playRow(r.rowFor('b'));

      expect(r.core.playIntentCalls, [(intentId: 'i1', mixId: 'b')]);
      expect(r.core.beginTransportMixIds, isEmpty);
      expect(r.pulls('playlog'), before + 1);
    });

    test('playRow on a past row is Previous-restore, not a cushion replay',
        () async {
      final r = Rig();
      r.core.playableResult = const PlayablePathResult.ready(
        path: '/tmp/p.m4a',
        startSeconds: 0,
      );
      await r.boot();
      final before = r.pulls('playlog');

      await r.controller.playRow(r.rowFor('p'));

      expect(r.core.previousRestoreCalls, ['p']);
      expect(r.core.playIntentCalls, isEmpty);
      expect(r.core.beginTransportMixIds, isEmpty); // core armed transport
      expect(r.decode.loadCalls, 1);
      expect(r.pulls('playlog'), before + 1);
    });

    test('a refused Previous-restore surfaces the error', () async {
      final r = Rig();
      r.core.previousRestoreError = StateError('mix has no local file');
      await r.boot();

      await r.controller.playRow(r.rowFor('p'));

      expect(r.controller.lastError, contains('no local file'));
    });

    test('pauseCurrent pauses transport and refreshes', () async {
      final r = Rig();
      await r.boot();
      final before = r.pulls('playlog');

      await r.controller.pauseCurrent();

      expect(r.core.pauseCalls, 1);
      expect(r.pulls('playlog'), before + 1);
    });
  });

  test('dispose stops listening to the hub', () async {
    final r = Rig();
    await r.boot();
    var paints = 0;
    r.controller.addListener(() => paints++);
    r.controller.dispose();

    r.current = snapshot([row('z', 0)]);
    r.core.emitSectionNotice('playlog');
    await settle();

    expect(paints, 0);
  });
}
