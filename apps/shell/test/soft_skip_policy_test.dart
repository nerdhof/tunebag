import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/playback/soft_skip_policy.dart';

void main() {
  group('soft target', () {
    double? target({required double playhead, double? bookmark}) =>
        softSkipTarget(
          timelineSeconds: playhead,
          bookmarkSeconds: bookmark,
          durationSeconds: 3600,
          trackDurations: const [],
        );

    test('a bookmark exists from 1.0s, not below', () {
      expect(target(playhead: 0, bookmark: null), 300);
      expect(target(playhead: 0, bookmark: 0.5), 300);
      expect(target(playhead: 0, bookmark: 1.0), 1.0);
      expect(target(playhead: 0, bookmark: 10.5), 10.5);
    });

    test('the bookmark wins only before 10s of playhead', () {
      expect(target(playhead: 9.9, bookmark: 42), 42);
      expect(target(playhead: 10, bookmark: 42), 310);
      expect(target(playhead: 10.5, bookmark: 42), 310.5);
    });

    test('a bookmark at or behind the live playhead is ignored', () {
      expect(target(playhead: 5, bookmark: 5), 305);
      expect(target(playhead: 5, bookmark: 4.9), 305);
      expect(target(playhead: 9.9, bookmark: 9.9), 309.9);
    });
  });

  group('playhead flush suppression', () {
    var playhead = 0.0;
    late SoftSkipPolicy policy;

    setUp(() {
      playhead = 0.0;
      policy = SoftSkipPolicy(timelineSeconds: () => playhead);
    });
    tearDown(() => policy.dispose());

    bool admit(double seconds, {bool force = false}) {
      playhead = seconds;
      return policy.admitPlayhead(seconds, force: force);
    }

    test('only a real bookmark suppresses ticks', () {
      policy.captureBookmark(0.5);
      expect(policy.stickyBookmarkSeconds, isNull);
      expect(admit(0), isTrue);

      policy.captureBookmark(1.0);
      expect(policy.stickyBookmarkSeconds, 1.0);
      expect(admit(0), isFalse);
    });

    test('ticks are held before 10s and release the bookmark from 10s', () {
      for (final released in [10.0, 10.5]) {
        policy.captureBookmark(42);
        expect(admit(9.9), isFalse);
        expect(policy.stickyBookmarkSeconds, 42);
        expect(admit(released), isTrue);
        expect(policy.stickyBookmarkSeconds, isNull);
      }
    });

    test('a forced commit inside the window passes from 1.0s only', () {
      policy.captureBookmark(42);
      expect(admit(0.5, force: true), isFalse);
      expect(policy.stickyBookmarkSeconds, 42);
      expect(admit(1.0, force: true), isTrue);
      expect(policy.stickyBookmarkSeconds, isNull);
    });
  });

  group('soft-first then hard', () {
    var playhead = 0.0;
    var now = DateTime(2026, 12, 25, 10);
    late SoftSkipPolicy policy;

    setUp(() {
      playhead = 0.0;
      now = DateTime(2026, 12, 25, 10);
      policy = SoftSkipPolicy(timelineSeconds: () => playhead, now: () => now);
    });
    tearDown(() => policy.dispose());

    double? plan({double? coreBookmark, double duration = 3600}) =>
        policy.planSoftSeek(
          coreBookmarkSeconds: coreBookmark,
          durationSeconds: duration,
          tracks: null,
        );

    test('sticky bookmark beats the core value and is consumed once', () {
      policy.captureBookmark(42);
      expect(policy.bookmarkSeconds(7), 42);
      expect(plan(coreBookmark: 7), 42);
      expect(policy.stickyBookmarkSeconds, isNull);
    });

    test('core bookmark is used without a sticky one, noise is not', () {
      expect(policy.bookmarkSeconds(0.5), isNull);
      expect(policy.bookmarkSeconds(1.0), 1.0);
      expect(plan(coreBookmark: 7), 7);
    });

    test('a bookmark behind the live playhead is not exposed', () {
      playhead = 20;
      expect(policy.bookmarkSeconds(15), isNull);
      expect(policy.bookmarkSeconds(20.1), 20.1);
      policy.captureBookmark(15);
      expect(policy.bookmarkSeconds(null), isNull);
    });

    test('a soft seek arms hard Skip for exactly the arm window', () {
      expect(policy.isArmed, isFalse);
      expect(plan(), 300);
      policy.arm();
      expect(policy.chrome.value.armedUntil, now.add(softSkipArmWindow));

      now = now.add(softSkipArmWindow - const Duration(milliseconds: 1));
      expect(policy.isArmed, isTrue);
      now = now.add(const Duration(milliseconds: 1));
      expect(policy.isArmed, isFalse);
    });

    test('no soft seek target means hard Skip', () {
      expect(plan(duration: 120), isNull);
    });

    test('reset drops arm and bookmark', () {
      policy.captureBookmark(42);
      policy.arm();
      policy.reset();
      expect(policy.isArmed, isFalse);
      expect(policy.stickyBookmarkSeconds, isNull);
      expect(policy.chrome.value, SoftSkipChrome.idle);
    });
  });

  group('chip chrome', () {
    var playhead = 0.0;
    late SoftSkipPolicy policy;

    setUp(() {
      playhead = 0.0;
      policy = SoftSkipPolicy(timelineSeconds: () => playhead);
    });
    tearDown(() => policy.dispose());

    bool cueAt(double seconds) {
      playhead = seconds;
      policy.publish();
      return policy.chrome.value.bookmarkCue;
    }

    test('bookmark cue shows before 10s only', () {
      policy.captureBookmark(42);
      expect(cueAt(0), isTrue);
      expect(cueAt(9.9), isTrue);
      expect(cueAt(10), isFalse);
      expect(cueAt(10.5), isFalse);
    });

    test('bookmark cue hides once the live playhead passes it', () {
      policy.captureBookmark(5);
      expect(cueAt(0), isTrue);
      expect(cueAt(4.9), isTrue);
      expect(cueAt(5), isFalse);
      expect(cueAt(5.1), isFalse);
    });

    test('no bookmark, no cue', () {
      policy.captureBookmark(0.5);
      expect(cueAt(0), isFalse);
    });

    test('the armed state replaces the cue', () {
      policy.captureBookmark(42);
      policy.arm();
      expect(policy.chrome.value.armedUntil, isNotNull);
      expect(policy.chrome.value.bookmarkCue, isFalse);
    });
  });

  group('seekbar tap snap', () {
    double? snap(double tap, {required double playhead, double? bookmark}) =>
        softSkipSnapSeconds(
          tapSeconds: tap,
          playheadSeconds: playhead,
          bookmarkSeconds: bookmark,
        );

    test('snaps within 3s of the live playhead or an ahead bookmark', () {
      expect(snap(53, playhead: 50), 50);
      expect(snap(53.5, playhead: 50), isNull);
      expect(snap(45, playhead: 40, bookmark: 42), 42);
      // Behind the live playhead: not shown, not a snap target.
      expect(snap(45, playhead: 50, bookmark: 42), isNull);
    });

    test('an early live playhead is no target while a bookmark is shown', () {
      for (final bookmark in [9.9, 10.0, 10.5, 42.0]) {
        // Tap far from every bookmark in the table, on top of the playhead.
        expect(
          snap(6, playhead: 6, bookmark: bookmark),
          (bookmark - 6).abs() <= 3 ? bookmark : isNull,
          reason: 'bookmark $bookmark',
        );
      }
      // Bookmark behind live: playhead may snap again.
      expect(snap(6, playhead: 6, bookmark: 1.0), 6);
      expect(snap(10, playhead: 10, bookmark: 42), 10);
    });

    test('a sub-second bookmark neither snaps nor hides the playhead', () {
      expect(snap(2, playhead: 50, bookmark: 0.5), isNull);
      expect(snap(2, playhead: 2, bookmark: 0.5), 2);
    });
  });
}
