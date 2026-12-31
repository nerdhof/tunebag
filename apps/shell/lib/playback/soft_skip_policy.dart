/// Soft Skip: the device-local first path of the Skip control (seek inside the
/// Release before sticky Skipped). Never Catalog state and never an Event.
///
/// Device core chooses the target (`playerState.soft_skip_target_seconds`,
/// ADR-0020). Here: the arm window, and what the Shell shows and protects around
/// a stale bookmark.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

/// "Early in playback": `timeline < window`. Inside it a stale bookmark is the
/// soft target and near-start ticks are not committed.
const Duration softSkipPlayheadWindow = Duration(seconds: 10);

/// A playhead below this is noise, not a bookmark (same rule as Device core).
const double softSkipMinBookmarkSeconds = 1.0;

/// Second Skip inside this window after a soft seek is a hard Skip.
const Duration softSkipArmWindow = Duration(seconds: 3);

/// Player Skip chip chrome driven by soft-Skip policy.
@immutable
class SoftSkipChrome {
  const SoftSkipChrome({
    this.armedUntil,
    this.bookmarkCue = false,
  });

  static const SoftSkipChrome idle = SoftSkipChrome();

  /// Wall clock until which Skip shows `>|` and a second press hard-Skips.
  final DateTime? armedUntil;

  /// First 10s with a stale bookmark: cyan cue (Skip seeks to the bookmark).
  final bool bookmarkCue;

  bool get isArmed {
    final until = armedUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  @override
  bool operator ==(Object other) =>
      other is SoftSkipChrome &&
      other.armedUntil == armedUntil &&
      other.bookmarkCue == bookmarkCue;

  @override
  int get hashCode => Object.hash(armedUntil, bookmarkCue);
}

bool isSoftSkipBookmark(double? seconds) =>
    seconds != null && seconds >= softSkipMinBookmarkSeconds;

bool _isEarly(double timelineSeconds) =>
    timelineSeconds < softSkipPlayheadWindow.inSeconds;

/// Bookmark still ahead of the live playhead (not yet reached / passed).
bool isSoftSkipBookmarkAhead(double? bookmarkSeconds, double timelineSeconds) =>
    isSoftSkipBookmark(bookmarkSeconds) &&
    bookmarkSeconds! > timelineSeconds + 0.05;

/// Seekbar tap within this distance of the playhead or bookmark seeks there.
const double _snapToleranceSeconds = 3;

/// Where a seekbar tap snaps to, or `null` to treat it as a plain tap. An early
/// live playhead is not a target while a stale bookmark is shown: it would
/// fight the bookmark Skip. A bookmark at or behind the live playhead is not
/// shown and is not a snap target.
double? softSkipSnapSeconds({
  required double tapSeconds,
  required double playheadSeconds,
  double? bookmarkSeconds,
}) {
  bool near(double seconds) =>
      (tapSeconds - seconds).abs() <= _snapToleranceSeconds;
  final bookmark = isSoftSkipBookmarkAhead(bookmarkSeconds, playheadSeconds)
      ? bookmarkSeconds
      : null;
  if (!(bookmark != null && _isEarly(playheadSeconds)) &&
      near(playheadSeconds)) {
    return playheadSeconds;
  }
  if (bookmark != null && near(bookmark)) {
    return bookmark;
  }
  return null;
}

/// Soft Skip state for the loaded Release: sticky bookmark, arm and chip chrome.
class SoftSkipPolicy {
  SoftSkipPolicy({
    required double Function() timelineSeconds,
    DateTime Function() now = DateTime.now,
  })  : _timelineSeconds = timelineSeconds,
        _now = now;

  /// Live album-timeline playhead of the decoder.
  final double Function() _timelineSeconds;
  final DateTime Function() _now;

  final ValueNotifier<SoftSkipChrome> chrome =
      ValueNotifier(SoftSkipChrome.idle);

  DateTime? _armedUntil;
  Timer? _armTimer;

  double? _stickyBookmarkSeconds;

  /// Stale playhead captured at a 0:00 load. Survives near-zero ticks so Skip
  /// and the seekbar marker can still use it.
  double? get stickyBookmarkSeconds => _stickyBookmarkSeconds;

  void captureBookmark(double? seconds) {
    _stickyBookmarkSeconds = isSoftSkipBookmark(seconds) ? seconds : null;
  }

  /// Whether this playhead may be committed to Device core. While a sticky
  /// bookmark is held, early ticks would overwrite it; a forced commit (pause,
  /// seek) past the noise floor replaces it, as does leaving the window.
  bool admitPlayhead(double timelineSeconds, {bool force = false}) {
    if (_stickyBookmarkSeconds == null) {
      return true;
    }
    if (_isEarly(timelineSeconds) &&
        (!force || timelineSeconds < softSkipMinBookmarkSeconds)) {
      return false;
    }
    _stickyBookmarkSeconds = null;
    publish();
    return true;
  }

  /// The bookmark in play: sticky first, else what Device core reports.
  /// Hidden once the live playhead has reached or passed it.
  double? bookmarkSeconds(double? coreBookmarkSeconds) {
    final bookmark = _stickyBookmarkSeconds ?? coreBookmarkSeconds;
    return isSoftSkipBookmarkAhead(bookmark, _timelineSeconds())
        ? bookmark
        : null;
  }

  /// A Skip while armed is the hard Skip.
  bool get isArmed {
    final until = _armedUntil;
    return until != null && _now().isBefore(until);
  }

  void arm() {
    _armTimer?.cancel();
    _armedUntil = _now().add(softSkipArmWindow);
    _armTimer = Timer(softSkipArmWindow, () {
      _armedUntil = null;
      publish();
    });
    publish();
  }

  void disarm() {
    _armTimer?.cancel();
    _armTimer = null;
    _armedUntil = null;
    publish();
  }

  /// Stop and hard Skip: nothing soft survives.
  void reset() {
    _stickyBookmarkSeconds = null;
    disarm();
  }

  /// Recompute [chrome]; call when the playhead moves.
  void publish() {
    final armed = isArmed;
    final timeline = _timelineSeconds();
    chrome.value = SoftSkipChrome(
      armedUntil: armed ? _armedUntil : null,
      bookmarkCue: !armed &&
          isSoftSkipBookmarkAhead(_stickyBookmarkSeconds, timeline) &&
          _isEarly(timeline),
    );
  }

  void dispose() {
    _armTimer?.cancel();
    chrome.dispose();
  }
}
