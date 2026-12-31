import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:tunebag_shell/app_theme.dart';
import 'package:tunebag_shell/playback/soft_skip_policy.dart';
import 'package:tunebag_shell/shared/release_label.dart';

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

/// Album-timeline clock for the seekbar.
///
/// Seconds always use two digits. Minutes are unpadded (`9:59`, not `09:59`);
/// the seekbar sizes both labels to the duration string and right-aligns the
/// position so `9:59` → `10:00` does not shift the rail.
@visibleForTesting
String seekbarClock(double seconds) {
  final total = seconds.round().clamp(0, 1 << 30);
  final s = total % 60;
  final m = total ~/ 60;
  return '$m:${s.toString().padLeft(2, '0')}';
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

/// Track-start offsets including 0:00.
@visibleForTesting
List<double> trackStartSeconds(List<double> trackDurations, double total) {
  if (trackDurations.length < 2 || total <= 0) {
    return const [];
  }
  final starts = <double>[0.0];
  var cumulative = 0.0;
  for (var i = 0; i < trackDurations.length - 1; i++) {
    cumulative += trackDurations[i].clamp(0.0, double.infinity);
    if (cumulative > 0 && cumulative < total) {
      starts.add(cumulative);
    }
  }
  return starts;
}

/// Section titles are front-aligned by default. Only the last track back-aligns
/// when the title is wider than the section (overflow left, no ellipsis).
@visibleForTesting
bool sectionLabelAlignFront({
  required double labelWidth,
  required double sectionWidth,
  required bool isLastTrack,
}) {
  if (!isLastTrack) {
    return true;
  }
  return labelWidth <= sectionWidth;
}


/// Durable mid-play Playhead throttle — matches
/// [ShellPlaybackController.playheadThrottle]; remote uncertainty band length.
const Duration playheadReportThrottle = Duration(minutes: 15);

/// End of the remote uncertainty band (known playhead + throttle, clamped).
@visibleForTesting
double remoteUncertaintyEnd({
  required double knownSeconds,
  required double durationSeconds,
  required bool showUncertainty,
  Duration window = playheadReportThrottle,
}) {
  final known = knownSeconds.clamp(0.0, durationSeconds < 0 ? 0.0 : durationSeconds);
  if (!showUncertainty || durationSeconds <= 0) {
    return known;
  }
  return (known + window.inSeconds).clamp(0.0, durationSeconds);
}

/// Vertical thickness of the seek rail (Slider track + section marks).
const double _seekTrackHeight = 12;

/// Label strip under the rail (tap to arm / seek; hover highlight is on the bar).
const double _labelStripHeight = 26;

/// Horizontal inset matching Slider padding (rail paint + hit mapping).
const double _railPad = 8;

/// One hoverable span on the rail: track or stale-playhead bookmark.
class _SeekSection {
  const _SeekSection({
    required this.id,
    required this.startSeconds,
    required this.endSeconds,
    required this.seekSeconds,
    required this.label,
    required this.color,
    this.isLastTrack = false,
  });

  final String id;
  final double startSeconds;
  final double endSeconds;
  /// Seek target (track start or bookmark position).
  final double seekSeconds;
  final String label;
  final Color color;
  /// Last album track: may back-align a long title.
  final bool isLastTrack;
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
    this.artist,
    this.releaseYear,
    this.bookmarkSeconds,
    this.remoteStatusLabel,
    this.remoteStatusOffline = false,
    this.remoteUncertainty = false,
    this.seekEnabled = true,
  });

  /// Album-timeline seconds from the decode port.
  final Stream<double> ticks;

  /// `position_seconds` from the confirmed Player section.
  final double snapshotSeconds;
  final double durationSeconds;
  final bool playing;
  final Future<void> Function(double seconds) onSeek;

  /// Player section `tracks` (`title`, `duration_seconds`). Used for section
  /// marks when length ≥ 2.
  final List<Map<String, dynamic>> tracks;

  /// Current album track index for section tint (`null` / out of range = none).
  final int? albumIndex;

  /// Same artist / year as Player chrome — for [displayTitleCleanup] on labels.
  final String? artist;
  final Object? releaseYear;

  /// Stale Playhead bookmark (age > 10 min); Cache-cyan line when set.
  final double? bookmarkSeconds;

  /// When set (and not seek-preview hovering), painted in the label strip.
  final String? remoteStatusLabel;

  /// Grey offline copy (`played on … (offline)`) vs blue live remote status.
  final bool remoteStatusOffline;

  /// Online remote + mesh `playing`: angled-stripe band for the next durable report window.
  final bool remoteUncertainty;

  /// Remote-owned seekbar is display-only.
  final bool seekEnabled;

  @override
  State<PlayerSeekbar> createState() => _PlayerSeekbarState();
}

class _PlayerSeekbarState extends State<PlayerSeekbar> {
  late double _position = widget.snapshotSeconds;
  double? _dragging;
  StreamSubscription<double>? _sub;
  /// First tap arms; second tap on the same section seeks.
  String? _armedSectionId;
  /// Hover preview on the rail (desktop); does not arm seek.
  String? _hoveredSectionId;
  /// Timeline seconds under the mouse (for seek-time preview).
  double? _hoverTimelineSeconds;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  void _listen() {
    _sub = widget.ticks.listen((seconds) {
      if (!widget.seekEnabled || _dragging != null || !mounted) {
        return;
      }
      setState(() => _position = seconds);
    });
  }

  @override
  void didUpdateWidget(PlayerSeekbar old) {
    super.didUpdateWidget(old);
    if (old.ticks != widget.ticks) {
      unawaited(_sub?.cancel());
      _listen();
    }
    if (!widget.seekEnabled) {
      if (old.snapshotSeconds != widget.snapshotSeconds) {
        _position = widget.snapshotSeconds;
      }
      return;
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

  List<String> get _trackTitles {
    return [
      for (final t in widget.tracks)
        if (t['title'] is String)
          t['title'] as String
        else
          '',
    ];
  }

  List<_SeekSection> _sections(double max, Color trackColor) {
    final durations = _trackDurations;
    final titles = _trackTitles;
    final starts = trackStartSeconds(durations, max);
    final out = <_SeekSection>[];
    for (var i = 0; i < starts.length; i++) {
      final start = starts[i];
      final end = i + 1 < starts.length ? starts[i + 1] : max;
      final raw = i < titles.length && titles[i].isNotEmpty
          ? titles[i]
          : 'Track ${i + 1}';
      final cleaned = displayTitleCleanup(
        raw,
        artist: widget.artist,
        releaseYear: widget.releaseYear,
      );
      out.add(
        _SeekSection(
          id: 'track-$i',
          startSeconds: start,
          endSeconds: end,
          seekSeconds: start,
          label: cleaned.isEmpty ? raw : cleaned,
          color: trackColor,
          isLastTrack: i == starts.length - 1,
        ),
      );
    }
    final bookmark = widget.bookmarkSeconds;
    final live = (_dragging ?? _position).clamp(0.0, max);
    // Only paint a bookmark still ahead of the live playhead.
    if (isSoftSkipBookmarkAhead(bookmark, live) && bookmark! < max) {
      // Narrow hover band around the bookmark line (still a full “section” for
      // `[` `]` + fill); prefer this over a track when the pointer is near it.
      final pad = (max * 0.01).clamp(2.0, 8.0);
      out.add(
        _SeekSection(
          id: 'bookmark',
          startSeconds: (bookmark - pad).clamp(0.0, max),
          endSeconds: (bookmark + pad).clamp(0.0, max),
          seekSeconds: bookmark,
          label: seekbarClock(bookmark),
          color: ShellAccents.of(context).cache,
        ),
      );
    }
    return out;
  }

  _SeekSection? _sectionAt(double timelineSeconds, List<_SeekSection> sections) {
    _SeekSection? bookmark;
    _SeekSection? track;
    for (final s in sections) {
      if (timelineSeconds < s.startSeconds || timelineSeconds > s.endSeconds) {
        continue;
      }
      if (s.id == 'bookmark') {
        bookmark = s;
      } else {
        track ??= s;
      }
    }
    return bookmark ?? track;
  }

  bool _isCurrentPlayingTrack(_SeekSection section) {
    if (section.id == 'bookmark') {
      return false;
    }
    final index = widget.albumIndex;
    if (index == null) {
      return false;
    }
    return section.id == 'track-$index';
  }

  /// In-track scrub when this is the playing track, or when we just started it
  /// (armed/hovered + playhead already inside) before [albumIndex] updates.
  bool _canSeekWithin(_SeekSection section) {
    if (section.id == 'bookmark') {
      return false;
    }
    if (_isCurrentPlayingTrack(section)) {
      return true;
    }
    final highlighted =
        _armedSectionId == section.id || _hoveredSectionId == section.id;
    if (!highlighted) {
      return false;
    }
    final playhead = _dragging ?? _position;
    return playhead >= section.startSeconds && playhead < section.endSeconds;
  }

  double _dxToTimeline(double dx, double railWidth, double max) {
    final x = (dx - _railPad).clamp(0.0, railWidth);
    if (railWidth <= 0 || max <= 0) {
      return 0;
    }
    return (x / railWidth) * max;
  }

  /// Commits a seek. [armSectionId] keeps that section highlighted after the
  /// seek (e.g. after starting a non-current track) so the next tap can seek
  /// inside it without re-arming or wiggling the mouse. Hover is owned by
  /// [MouseRegion] — do not clear it here; `onExit` handles leave.
  void _commitSeek(double seconds, {String? armSectionId}) {
    final max = widget.durationSeconds <= 0 ? 1.0 : widget.durationSeconds;
    final target = seconds.clamp(0.0, max);
    setState(() {
      _position = target;
      _dragging = null;
      _armedSectionId = armSectionId;
    });
    unawaited(
      widget.onSeek(target).whenComplete(() {
        if (!mounted) return;
        setState(() {
          _position = target;
          _dragging = null;
        });
      }),
    );
  }

  /// First tap arms (highlight only) unless the section is already hovered
  /// (mouse-over counts as the highlight step). Then: non-playing → start;
  /// current track → seek to tap position. Near live playhead / bookmark → snap.
  void _onTimelineTap(
    double timelineSeconds,
    List<_SeekSection> sections,
    double max,
  ) {
    final bookmark = widget.bookmarkSeconds;
    final snapped = softSkipSnapSeconds(
      tapSeconds: timelineSeconds,
      playheadSeconds: (_dragging ?? _position).clamp(0.0, max),
      bookmarkSeconds: bookmark,
    );
    if (snapped != null) {
      _commitSeek(
        snapped,
        armSectionId: snapped == bookmark ? 'bookmark' : null,
      );
      return;
    }

    final section = _sectionAt(timelineSeconds, sections);
    if (section == null) {
      // Mix / no track sections: tap seeks on the timeline.
      _commitSeek(timelineSeconds);
      return;
    }

    final alreadyHighlighted =
        _armedSectionId == section.id || _hoveredSectionId == section.id;
    if (!alreadyHighlighted) {
      setState(() => _armedSectionId = section.id);
      return;
    }

    if (_canSeekWithin(section)) {
      _commitSeek(
        timelineSeconds.clamp(section.startSeconds, section.endSeconds),
        armSectionId: section.id,
      );
    } else {
      // Starting a non-current track: keep it armed so highlight survives the
      // seek and the next tap can scrub inside without re-arm / mouse wiggle.
      _commitSeek(section.seekSeconds, armSectionId: section.id);
    }
  }

  void _onSectionLabelTap(_SeekSection section) {
    final alreadyHighlighted =
        _armedSectionId == section.id || _hoveredSectionId == section.id;
    if (!alreadyHighlighted) {
      setState(() => _armedSectionId = section.id);
      return;
    }
    // Label has no x-position; seek to section start (track or bookmark).
    _commitSeek(section.seekSeconds, armSectionId: section.id);
  }

  /// Seek-time chip under the cursor: current album track, or any Mix / single-track.
  bool _shouldShowSeekPreview(
    double? hoverSeconds,
    List<_SeekSection> sections,
  ) {
    if (hoverSeconds == null || _dragging != null) {
      return false;
    }
    if (_trackDurations.length < 2) {
      return true;
    }
    final section = _sectionAt(hoverSeconds, sections);
    if (section == null || section.id == 'bookmark') {
      return false;
    }
    return _canSeekWithin(section);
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
    final durationLabel = seekbarClock(max);
    final clockWidth = _measureTextWidth(durationLabel, clockStyle);
    final durations = _trackDurations;
    // Labels + mouseover use onSurface (dark↔light); bookmark stays Cache cyan.
    final sections = _sections(max, scheme.onSurface);
    final activeId = _hoveredSectionId ?? _armedSectionId;
    _SeekSection? active;
    for (final s in sections) {
      if (s.id == activeId) {
        active = s;
        break;
      }
    }
    final accents = ShellAccents.of(context);
    final remoteRail = widget.remoteStatusLabel != null;
    final remoteAccent = widget.remoteStatusOffline
        ? scheme.onSurface.withValues(alpha: 0.45)
        : accents.remotePlayback;
    final localAccent = accents.localPlayback;
    final inactiveTrack = scheme.onSurface.withValues(alpha: 0.18);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            SizedBox(
              width: clockWidth,
              child: Text(
                seekbarClock(shown),
                style: clockStyle,
                textAlign: TextAlign.right,
                maxLines: 1,
              ),
            ),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: _seekTrackHeight,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 0,
                    disabledThumbRadius: 0,
                  ),
                  overlayShape: const RoundSliderOverlayShape(overlayRadius: 0),
                  // Remote paints its own solid/stripe rail; mute stock fill.
                  activeTrackColor:
                      remoteRail ? Colors.transparent : localAccent,
                  inactiveTrackColor:
                      remoteRail ? Colors.transparent : inactiveTrack,
                  thumbColor: remoteRail ? Colors.transparent : localAccent,
                  overlayColor: Colors.transparent,
                  // Square ends so the fill meets section `|` / `[` `]` edges cleanly.
                  trackShape: const RectangularSliderTrackShape(),
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final railWidth =
                        (constraints.maxWidth - 2 * _railPad).clamp(0.0, double.infinity);
                    void updateHover(Offset local) {
                      final t = _dxToTimeline(local.dx, railWidth, max);
                      final id = _sectionAt(t, sections)?.id;
                      if (id != _hoveredSectionId ||
                          _hoverTimelineSeconds == null ||
                          (_hoverTimelineSeconds! - t).abs() >= 0.25) {
                        setState(() {
                          _hoveredSectionId = id;
                          _hoverTimelineSeconds = t;
                        });
                      }
                    }

                    return MouseRegion(
                      onEnter: (event) => updateHover(event.localPosition),
                      onHover: (event) => updateHover(event.localPosition),
                      onExit: (_) {
                        if (_hoveredSectionId != null ||
                            _hoverTimelineSeconds != null) {
                          setState(() {
                            _hoveredSectionId = null;
                            _hoverTimelineSeconds = null;
                          });
                        }
                      },
                      child: GestureDetector(
                        key: const Key('player-seek-rail'),
                        behavior: HitTestBehavior.opaque,
                        onTapUp: !widget.seekEnabled
                            ? null
                            : (details) {
                          final t = _dxToTimeline(
                            details.localPosition.dx,
                            railWidth,
                            max,
                          );
                          _onTimelineTap(t, sections, max);
                        },
                        onHorizontalDragStart: !widget.seekEnabled
                            ? null
                            : (details) {
                          final t = _dxToTimeline(
                            details.localPosition.dx,
                            railWidth,
                            max,
                          );
                          setState(() {
                            _dragging = t;
                            _armedSectionId = null;
                            _hoveredSectionId = null;
                            _hoverTimelineSeconds = null;
                          });
                        },
                        onHorizontalDragUpdate: !widget.seekEnabled
                            ? null
                            : (details) {
                          final t = _dxToTimeline(
                            details.localPosition.dx,
                            railWidth,
                            max,
                          );
                          setState(() => _dragging = t);
                        },
                        onHorizontalDragEnd: !widget.seekEnabled
                            ? null
                            : (_) {
                          final t = (_dragging ?? _position).clamp(0.0, max);
                          _commitSeek(t);
                        },
                        child: Stack(
                          alignment: Alignment.center,
                          clipBehavior: Clip.none,
                          children: [
                            // Visual only — taps / scrub handled by the overlay.
                            IgnorePointer(
                              child: Slider(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: _railPad,
                                  vertical: 4,
                                ),
                                value: shown,
                                max: max,
                                onChanged: (_) {},
                              ),
                            ),
                            Positioned.fill(
                              child: IgnorePointer(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: _railPad,
                                  ),
                                  child: CustomPaint(
                                    painter: _RemoteProgressPainter(
                                      knownSeconds: shown,
                                      durationSeconds: max,
                                      showUncertainty: remoteRail &&
                                          widget.remoteUncertainty,
                                      accent: remoteAccent,
                                      inactive: inactiveTrack,
                                      enabled: remoteRail,
                                    ),
                                    foregroundPainter: _SectionRailPainter(
                                      durations: durations,
                                      total: max,
                                      currentIndex: widget.albumIndex,
                                      sections: sections,
                                      activeId: activeId,
                                      markColor: scheme.onSurface
                                          .withValues(alpha: 0.55),
                                      currentFill: (remoteRail
                                              ? remoteAccent
                                              : localAccent)
                                          .withValues(alpha: 0.22),
                                      hoverAccent: scheme.onSurface,
                                      onSurface: scheme.onSurface,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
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
        ),
        // Always reserve the label strip so Mixes (no track sections / bookmark
        // cleared after seek) do not collapse the Player chrome vertically.
        Padding(
          padding: EdgeInsets.only(left: clockWidth, right: clockWidth),
          child: SizedBox(
            height: _labelStripHeight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: _railPad),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final railWidth = constraints.maxWidth;
                  final showSeekPreview = _shouldShowSeekPreview(
                    _hoverTimelineSeconds,
                    sections,
                  );
                  final remote = widget.remoteStatusLabel;
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      if (widget.seekEnabled)
                        for (final section in sections)
                          _sectionTapTarget(
                            section: section,
                            total: max,
                            railWidth: railWidth,
                          ),
                      if (showSeekPreview)
                        _seekPreviewLabel(
                          timelineSeconds: _hoverTimelineSeconds!,
                          total: max,
                          railWidth: railWidth,
                          style: clockStyle,
                        )
                      else if (remote != null && remote.isNotEmpty)
                        _remoteStatusLabel(
                          remote,
                          style: clockStyle,
                          offline: widget.remoteStatusOffline,
                        )
                      else if (active != null)
                        _sectionLabel(
                          section: active,
                          total: max,
                          railWidth: railWidth,
                          style: clockStyle,
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _remoteStatusLabel(
    String label, {
    required TextStyle style,
    required bool offline,
  }) {
    return Positioned(
      left: 0,
      right: 0,
      top: 2,
      child: Text(
        key: const Key('remote-listening-status'),
        label,
        style: style.copyWith(
          color: offline
              ? (style.color ?? Colors.grey).withValues(alpha: 0.45)
              : ShellAccents.of(context).remotePlayback,
          fontSize: (style.fontSize ?? 12) * 0.95,
        ),
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.left,
      ),
    );
  }

  /// MM:SS under the cursor (normal color) for in-track / Mix seek preview.
  Widget _seekPreviewLabel({
    required double timelineSeconds,
    required double total,
    required double railWidth,
    required TextStyle style,
  }) {
    if (total <= 0 || railWidth <= 0) {
      return const SizedBox.shrink();
    }
    final label = seekbarClock(timelineSeconds);
    final labelWidth = _measureTextWidth(label, style);
    final cursorX = (timelineSeconds / total) * railWidth;
    // Center under the cursor; clamp so the chip stays on the strip.
    final left = (cursorX - labelWidth / 2).clamp(0.0, railWidth - labelWidth);
    return Positioned(
      left: left,
      top: 2,
      child: Text(
        key: const Key('seek-preview-time'),
        label,
        style: style,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.visible,
      ),
    );
  }

  Widget _sectionTapTarget({
    required _SeekSection section,
    required double total,
    required double railWidth,
  }) {
    if (total <= 0 || railWidth <= 0) {
      return const SizedBox.shrink();
    }
    final left = (section.startSeconds / total) * railWidth;
    final right = (section.endSeconds / total) * railWidth;
    final width = (right - left).clamp(8.0, railWidth);
    return Positioned(
      left: left,
      width: width,
      top: 0,
      bottom: 0,
      child: GestureDetector(
        key: Key('seek-section-${section.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _onSectionLabelTap(section),
      ),
    );
  }

  Widget _sectionLabel({
    required _SeekSection section,
    required double total,
    required double railWidth,
    required TextStyle style,
  }) {
    if (total <= 0 || railWidth <= 0) {
      return const SizedBox.shrink();
    }
    final sectionLeft = (section.startSeconds / total) * railWidth;
    final sectionRight = (section.endSeconds / total) * railWidth;
    final sectionWidth = (sectionRight - sectionLeft).clamp(0.0, railWidth);
    final labelStyle = style.copyWith(
      color: section.color,
      fontSize: (style.fontSize ?? 12) * 0.95,
    );
    final labelWidth = _measureTextWidth(section.label, labelStyle);
    final alignFront = sectionLabelAlignFront(
      labelWidth: labelWidth,
      sectionWidth: sectionWidth,
      isLastTrack: section.isLastTrack,
    );
    // Front by default. Last track only: back-align when the title is too wide
    // (overflow left of the section, never ellipsis).
    final left = alignFront ? sectionLeft : sectionRight - labelWidth;
    return Positioned(
      left: left,
      top: 2,
      child: GestureDetector(
        onTap: () => _onSectionLabelTap(section),
        child: Text(
          section.label,
          style: labelStyle,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.visible,
        ),
      ),
    );
  }

  static double _measureTextWidth(String sample, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: sample, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    return painter.width;
  }
}

/// Remote Listening rail: muted rest, solid to known Playhead, optional
/// angled-stripe uncertainty through the next durable report window.
class _RemoteProgressPainter extends CustomPainter {
  const _RemoteProgressPainter({
    required this.knownSeconds,
    required this.durationSeconds,
    required this.showUncertainty,
    required this.accent,
    required this.inactive,
    required this.enabled,
  });

  final double knownSeconds;
  final double durationSeconds;
  final bool showUncertainty;
  final Color accent;
  final Color inactive;
  final bool enabled;

  /// Spacing between stripe centers along the band.
  static const double _stripePitch = 6;
  /// Diagonal stripe thickness.
  static const double _stripeWidth = 2.5;

  @override
  void paint(Canvas canvas, Size size) {
    if (!enabled || durationSeconds <= 0 || size.width <= 0) {
      return;
    }
    final barTop = (size.height - _seekTrackHeight) / 2;
    final barRect = Rect.fromLTWH(0, barTop, size.width, _seekTrackHeight);
    canvas.drawRect(barRect, Paint()..color = inactive);

    final known = knownSeconds.clamp(0.0, durationSeconds);
    final solidRight = (known / durationSeconds) * size.width;
    if (solidRight > 0) {
      canvas.drawRect(
        Rect.fromLTWH(0, barRect.top, solidRight, barRect.height),
        Paint()..color = accent,
      );
    }

    final bandEnd = remoteUncertaintyEnd(
      knownSeconds: known,
      durationSeconds: durationSeconds,
      showUncertainty: showUncertainty,
    );
    if (bandEnd <= known) {
      return;
    }
    final bandLeft = solidRight;
    final bandRight = (bandEnd / durationSeconds) * size.width;
    _paintAngledStripes(
      canvas,
      Rect.fromLTRB(bandLeft, barRect.top, bandRight, barRect.bottom),
      Paint()..color = accent,
    );
  }

  /// 45° hatch clipped to [track] (uncertainty band).
  void _paintAngledStripes(Canvas canvas, Rect track, Paint paint) {
    if (track.width <= 0 || track.height <= 0) {
      return;
    }
    canvas.save();
    canvas.clipRect(track);
    // Stripe normals along x+y; step covers the full clipped diamond.
    final start = track.left - track.height;
    final end = track.right + track.height;
    for (var x = start; x < end; x += _stripePitch) {
      final path = Path()
        ..moveTo(x, track.bottom)
        ..lineTo(x + _stripeWidth, track.bottom)
        ..lineTo(x + _stripeWidth + track.height, track.top)
        ..lineTo(x + track.height, track.top)
        ..close();
      canvas.drawPath(path, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _RemoteProgressPainter old) {
    return old.knownSeconds != knownSeconds ||
        old.durationSeconds != durationSeconds ||
        old.showUncertainty != showUncertainty ||
        old.accent != accent ||
        old.inactive != inactive ||
        old.enabled != enabled;
  }
}

/// Rail overlay: current-track tint, section `|` lines, and active `[` `]` + fill.
class _SectionRailPainter extends CustomPainter {
  const _SectionRailPainter({
    required this.durations,
    required this.total,
    required this.currentIndex,
    required this.sections,
    required this.activeId,
    required this.markColor,
    required this.currentFill,
    required this.hoverAccent,
    required this.onSurface,
  });

  final List<double> durations;
  final double total;
  final int? currentIndex;
  final List<_SeekSection> sections;
  final String? activeId;
  final Color markColor;
  final Color currentFill;
  /// Mouseover brackets + fill for tracks (theme onSurface: dark↔light).
  final Color hoverAccent;
  final Color onSurface;

  Color _barAccent(_SeekSection section) {
    if (section.id == 'bookmark') {
      return section.color;
    }
    return hoverAccent;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (total <= 0 || size.width <= 0) {
      return;
    }
    final barTop = (size.height - _seekTrackHeight) / 2;
    final barRect = Rect.fromLTWH(0, barTop, size.width, _seekTrackHeight);
    final midY = barRect.center.dy;
    final half = barRect.height / 2;

    // Current-track tint (album only).
    if (durations.length >= 2) {
      var cumulative = 0.0;
      for (var i = 0; i < durations.length; i++) {
        final trackDur = durations[i].clamp(0.0, double.infinity);
        final startFrac = cumulative / total;
        final widthFrac = trackDur / total;
        if (currentIndex == i && widthFrac > 0) {
          canvas.drawRect(
            Rect.fromLTWH(
              startFrac * size.width,
              barRect.top,
              widthFrac * size.width,
              barRect.height,
            ),
            Paint()..color = currentFill,
          );
        }
        cumulative += trackDur;
      }
    }

    _SeekSection? active;
    for (final s in sections) {
      if (s.id == activeId) {
        active = s;
        break;
      }
    }

    if (active != null) {
      final left = (active.startSeconds / total) * size.width;
      final right = (active.endSeconds / total) * size.width;
      final accent = _barAccent(active);
      canvas.drawRect(
        Rect.fromLTRB(left, barRect.top, right, barRect.bottom),
        Paint()..color = accent.withValues(alpha: 0.28),
      );
    }

    final linePaint = Paint()
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.square;

    bool isActiveEdge(double seconds) {
      if (active == null || active.id == 'bookmark') {
        return false;
      }
      return (seconds - active.startSeconds).abs() < 0.01 ||
          (seconds - active.endSeconds).abs() < 0.01;
    }

    void drawBarLine(double seconds, Color color) {
      if (isActiveEdge(seconds)) {
        return;
      }
      final x = (seconds / total) * size.width;
      linePaint.color = color;
      canvas.drawLine(
        Offset(x, midY - half),
        Offset(x, midY + half),
        linePaint,
      );
    }

    // Track `|` at each start (and the release end).
    if (durations.length >= 2) {
      var cumulative = 0.0;
      drawBarLine(0, markColor);
      for (var i = 0; i < durations.length; i++) {
        cumulative += durations[i].clamp(0.0, double.infinity);
        if (cumulative > 0 && cumulative <= total) {
          drawBarLine(cumulative, markColor);
        }
      }
    }

    // Bookmark cyan `|` at the stored playhead (brackets when active).
    for (final section in sections) {
      if (section.id != 'bookmark') {
        continue;
      }
      linePaint.color = section.color;
      if (section.id == activeId) {
        final startX = (section.startSeconds / total) * size.width;
        final endX = (section.endSeconds / total) * size.width;
        _drawBracket(canvas, linePaint, startX, midY, half, opening: true);
        _drawBracket(canvas, linePaint, endX, midY, half, opening: false);
      } else {
        drawBarLine(section.seekSeconds, section.color);
      }
    }

    if (active != null && active.id != 'bookmark') {
      linePaint.color = _barAccent(active);
      final startX = (active.startSeconds / total) * size.width;
      final endX = (active.endSeconds / total) * size.width;
      _drawBracket(canvas, linePaint, startX, midY, half, opening: true);
      _drawBracket(canvas, linePaint, endX, midY, half, opening: false);
    }
  }

  void _drawBracket(
    Canvas canvas,
    Paint paint,
    double x,
    double midY,
    double half, {
    required bool opening,
  }) {
    const arm = 4.0;
    final path = Path();
    if (opening) {
      path
        ..moveTo(x + arm, midY - half)
        ..lineTo(x, midY - half)
        ..lineTo(x, midY + half)
        ..lineTo(x + arm, midY + half);
    } else {
      path
        ..moveTo(x - arm, midY - half)
        ..lineTo(x, midY - half)
        ..lineTo(x, midY + half)
        ..lineTo(x - arm, midY + half);
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _SectionRailPainter old) {
    return old.total != total ||
        old.currentIndex != currentIndex ||
        old.activeId != activeId ||
        old.markColor != markColor ||
        old.currentFill != currentFill ||
        old.hoverAccent != hoverAccent ||
        old.onSurface != onSurface ||
        old.sections.length != sections.length ||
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
