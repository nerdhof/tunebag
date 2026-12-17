import 'dart:async';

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
  });

  /// Album-timeline seconds from the decode port.
  final Stream<double> ticks;

  /// `position_seconds` from the confirmed Player section.
  final double snapshotSeconds;
  final double durationSeconds;
  final bool playing;
  final Future<void> Function(double seconds) onSeek;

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

  @override
  Widget build(BuildContext context) {
    final max = widget.durationSeconds <= 0 ? 1.0 : widget.durationSeconds;
    final shown = (_dragging ?? _position).clamp(0.0, max);
    final clockStyle = Theme.of(context).textTheme.bodySmall;
    return Row(
      children: [
        Text(_clock(shown), style: clockStyle),
        Expanded(
          child: Slider(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
            value: shown,
            max: max,
            // Freeze ticks on pointer-down so tap-to-seek while playing is not
            // rebuilt back to the live playhead mid-gesture.
            onChangeStart: (v) => setState(() => _dragging = v),
            onChanged: (v) => setState(() => _dragging = v),
            onChangeEnd: (v) {
              setState(() => _position = v);
              // Hold the scrub lock until seek lands; otherwise live ticks
              // overwrite the target during pause→seek→play. Use whenComplete
              // (not async void) so unlock always schedules.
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
        ),
        Text(_clock(max), style: clockStyle),
      ],
    );
  }

  static String _clock(double seconds) {
    final total = seconds.round();
    final m = total ~/ 60;
    final s = total % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}
