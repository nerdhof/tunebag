import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

/// Next seekbar position after a Player section apply.
///
/// While playing, decode ticks are fresher than the snapshot (Device core only
/// hears the throttled playhead), so the local value wins unless it drifted far
/// (Seek / Skip landed elsewhere). When not playing the snapshot is truth.
double reconcileSeekPosition({
  required double local,
  required double snapshot,
  required bool playing,
  double drift = 3,
}) {
  if (!playing || (snapshot - local).abs() > drift) {
    return snapshot;
  }
  return local;
}

/// Album-timeline clock for the seekbar (minutes padded to [durationSeconds]).
///
/// Seconds always use two digits. Minute width matches the duration label so
/// digit-count changes (`9:59` → `10:00`) do not resize the string.
@visibleForTesting
String seekbarClock(double seconds, double durationSeconds) {
  final total = seconds.round().clamp(0, 1 << 30);
  final s = total % 60;
  final m = total ~/ 60;
  final durationMinutes = durationSeconds.round().clamp(0, 1 << 30) ~/ 60;
  final minuteWidth = '$durationMinutes'.length;
  return '${m.toString().padLeft(minuteWidth, '0')}:${s.toString().padLeft(2, '0')}';
}

/// Prefix-sum boundaries (seconds) between album tracks — internal only.
@visibleForTesting
List<double> trackBoundarySeconds(List<double> trackDurations, double total) {
  if (trackDurations.length < 2 || total <= 0) {
    return const [];
  }
  final marks = <double>[];
  var cumulative = 0.0;
  for (var i = 0; i < trackDurations.length - 1; i++) {
    cumulative += trackDurations[i].clamp(0.0, double.infinity);
    if (cumulative > 0 && cumulative < total) {
      marks.add(cumulative);
    }
  }
  return marks;
}

/// Seekbar whose position ticks stay Shell-local ([ticks] from decode). Hub
/// applies only resync via [reconcileSeekPosition]; they never remount it.
class PlayerSeekbar extends StatefulWidget {
  const PlayerSeekbar({
    super.key,
    required this.ticks,
    required this.snapshotSeconds,
    required this.durationSeconds,
    required this.playing,
    required this.onSeek,
    this.tracks = const [],
    this.albumIndex,
  });

  /// Album-timeline seconds from the decode port.
  final Stream<double> ticks;

  /// `position_seconds` from the confirmed Player section.
  final double snapshotSeconds;
  final double durationSeconds;
  final bool playing;
  final Future<void> Function(double seconds) onSeek;

  /// Player section `tracks` (`title`, `duration_seconds`). Used for section
  /// marks when length ≥ 2; titles are not painted.
  final List<Map<String, dynamic>> tracks;

  /// Current album track index for section tint (`null` / out of range = none).
  final int? albumIndex;

  @override
  State<PlayerSeekbar> createState() => _PlayerSeekbarState();
}

class _PlayerSeekbarState extends State<PlayerSeekbar> {
  late double _position = widget.snapshotSeconds;
  double? _dragging;
  StreamSubscription<double>? _sub;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  void _listen() {
    _sub = widget.ticks.listen((seconds) {
      if (_dragging == null && mounted) {
        setState(() => _position = seconds);
      }
    });
  }

  @override
  void didUpdateWidget(PlayerSeekbar old) {
    super.didUpdateWidget(old);
    if (old.ticks != widget.ticks) {
      unawaited(_sub?.cancel());
      _listen();
    }
    if (old.snapshotSeconds != widget.snapshotSeconds ||
        old.playing != widget.playing) {
      _position = reconcileSeekPosition(
        local: _position,
        snapshot: widget.snapshotSeconds,
        playing: widget.playing,
      );
    }
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  List<double> get _trackDurations {
    return [
      for (final t in widget.tracks)
        if (t['duration_seconds'] is num)
          (t['duration_seconds'] as num).toDouble()
        else
          0.0,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final max = widget.durationSeconds <= 0 ? 1.0 : widget.durationSeconds;
    final shown = (_dragging ?? _position).clamp(0.0, max);
    final scheme = Theme.of(context).colorScheme;
    final baseStyle = Theme.of(context).textTheme.bodySmall;
    final clockStyle = (baseStyle ?? const TextStyle()).copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final durationLabel = seekbarClock(max, max);
    final clockWidth = _measureClockWidth(durationLabel, clockStyle);
    final durations = _trackDurations;
    final boundaries = trackBoundarySeconds(durations, max);
    final showSections = boundaries.isNotEmpty;

    return Row(
      children: [
        SizedBox(
          width: clockWidth,
          child: Text(
            seekbarClock(shown, max),
            style: clockStyle,
            textAlign: TextAlign.right,
            maxLines: 1,
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              thumbShape: const RoundSliderThumbShape(
                enabledThumbRadius: 0,
                disabledThumbRadius: 0,
              ),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 0),
              activeTrackColor: scheme.primary,
              inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.18),
              thumbColor: scheme.primary,
              overlayColor: Colors.transparent,
              trackShape: const RoundedRectSliderTrackShape(),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Slider(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
                  value: shown,
                  max: max,
                  // Freeze ticks on pointer-down so tap-to-seek while playing is
                  // not rebuilt back to the live playhead mid-gesture.
                  onChangeStart: (v) => setState(() => _dragging = v),
                  onChanged: (v) => setState(() => _dragging = v),
                  onChangeEnd: (v) {
                    setState(() => _position = v);
                    // Hold the scrub lock until seek lands; otherwise live ticks
                    // overwrite the target during pause→seek→play. Use
                    // whenComplete (not async void) so unlock always schedules.
                    unawaited(
                      widget.onSeek(v).whenComplete(() {
                        if (!mounted) return;
                        setState(() {
                          _position = v;
                          _dragging = null;
                        });
                      }),
                    );
                  },
                ),
                if (showSections)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: Padding(
                        // Match Slider horizontal padding so marks align with track.
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: CustomPaint(
                          painter: _TrackSectionPainter(
                            durations: durations,
                            total: max,
                            currentIndex: widget.albumIndex,
                            markColor: scheme.onSurface.withValues(alpha: 0.55),
                            currentFill:
                                scheme.primary.withValues(alpha: 0.22),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        SizedBox(
          width: clockWidth,
          child: Text(
            durationLabel,
            style: clockStyle,
            textAlign: TextAlign.left,
            maxLines: 1,
          ),
        ),
      ],
    );
  }

  static double _measureClockWidth(String sample, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: sample, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    return painter.width;
  }
}

/// Draws current-track tint + internal boundary ticks on the seek rail.
class _TrackSectionPainter extends CustomPainter {
  const _TrackSectionPainter({
    required this.durations,
    required this.total,
    required this.currentIndex,
    required this.markColor,
    required this.currentFill,
  });

  final List<double> durations;
  final double total;
  final int? currentIndex;
  final Color markColor;
  final Color currentFill;

  @override
  void paint(Canvas canvas, Size size) {
    if (durations.length < 2 || total <= 0 || size.width <= 0) {
      return;
    }
    final barTop = (size.height - 4) / 2;
    final barHeight = 4.0;
    final barRect = Rect.fromLTWH(0, barTop, size.width, barHeight);

    var cumulative = 0.0;
    for (var i = 0; i < durations.length; i++) {
      final trackDur = durations[i].clamp(0.0, double.infinity);
      final startFrac = cumulative / total;
      final widthFrac = trackDur / total;
      if (currentIndex == i && widthFrac > 0) {
        final left = startFrac * size.width;
        final width = widthFrac * size.width;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(left, barRect.top, width, barRect.height),
            const Radius.circular(2),
          ),
          Paint()..color = currentFill,
        );
      }
      cumulative += trackDur;
      if (i < durations.length - 1 && cumulative > 0 && cumulative < total) {
        final x = (cumulative / total) * size.width;
        canvas.drawRect(
          Rect.fromCenter(
            center: Offset(x, barRect.center.dy),
            width: 2,
            height: barRect.height,
          ),
          Paint()..color = markColor,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _TrackSectionPainter old) {
    return old.total != total ||
        old.currentIndex != currentIndex ||
        old.markColor != markColor ||
        old.currentFill != currentFill ||
        !_listEquals(old.durations, durations);
  }

  static bool _listEquals(List<double> a, List<double> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
