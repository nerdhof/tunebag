import 'dart:async';

import 'package:flutter/material.dart';

/// One side of a [SwipeActions] row (left swipe or right swipe).
class SwipeAction {
  const SwipeAction({
    required this.id,
    required this.icon,
    required this.label,
    required this.color,
    required this.onCommit,
    this.destructive = false,
    this.enabled = true,
  });

  final String id;
  final IconData icon;
  final String label;
  final Color color;

  /// Reject / Drop: chip tap arms explode (💥), second tap commits.
  /// Non-destructive: one chip tap commits.
  final bool destructive;
  final VoidCallback onCommit;
  final bool enabled;
}

/// Shared Shell swipe host: left = remove, right = play/progress/queue.
///
/// Swipe past threshold **arms** a confirm chip (never commits on release).
/// Tap the chip to commit; destructive actions need a second tap after 💥.
class SwipeActions extends StatefulWidget {
  const SwipeActions({
    super.key,
    required this.child,
    this.left,
    this.right,
    this.enabled = true,
  });

  final Widget child;
  final SwipeAction? left;
  final SwipeAction? right;

  /// When false, gestures pass through (desktop hover menus stay primary).
  final bool enabled;

  /// Companion `PLAYLOG_SWIPE_THRESHOLD_PX`.
  static const double thresholdPx = 56;

  /// Horizontal must beat vertical by this ratio after slop.
  static const double axisRatio = 1.5;

  /// Matches companion / Drop-button confirm timeout.
  static const Duration armTimeout = Duration(seconds: 4);

  static const double _slopPx = 8;

  @override
  State<SwipeActions> createState() => _SwipeActionsState();
}

enum _SwipeSide { none, left, right }

class _SwipeActionsState extends State<SwipeActions> {
  double _dx = 0;
  double _progress = 0;
  _SwipeSide _preview = _SwipeSide.none;
  _SwipeSide _armed = _SwipeSide.none;
  bool _explodeArmed = false;
  bool _axisLocked = false;
  bool _horizontal = false;
  Timer? _armTimer;

  SwipeAction? get _activePreview {
    switch (_preview) {
      case _SwipeSide.left:
        return widget.left;
      case _SwipeSide.right:
        return widget.right;
      case _SwipeSide.none:
        return null;
    }
  }

  SwipeAction? get _activeArmed {
    switch (_armed) {
      case _SwipeSide.left:
        return widget.left;
      case _SwipeSide.right:
        return widget.right;
      case _SwipeSide.none:
        return null;
    }
  }

  @override
  void dispose() {
    _armTimer?.cancel();
    super.dispose();
  }

  void _clearPreview() {
    _dx = 0;
    _progress = 0;
    _preview = _SwipeSide.none;
    _axisLocked = false;
    _horizontal = false;
  }

  void _disarm() {
    _armTimer?.cancel();
    _armTimer = null;
    _armed = _SwipeSide.none;
    _explodeArmed = false;
    _clearPreview();
  }

  void _scheduleArmTimeout() {
    _armTimer?.cancel();
    _armTimer = Timer(SwipeActions.armTimeout, () {
      if (!mounted) return;
      setState(_disarm);
    });
  }

  void _onDragStart(DragStartDetails _) {
    if (_armed != _SwipeSide.none) {
      setState(_disarm);
    }
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!widget.enabled) return;
    final dx = details.delta.dx;
    final dy = details.delta.dy;
    if (!_axisLocked) {
      final moved = (_dx + dx).abs() + dy.abs();
      if (moved < SwipeActions._slopPx) {
        _dx += dx;
        return;
      }
      _axisLocked = true;
      _horizontal = _dx.abs() + dx.abs() > dy.abs() * SwipeActions.axisRatio;
      if (!_horizontal) {
        _clearPreview();
        return;
      }
    }
    if (!_horizontal) return;

    _dx += dx;
    final side = _dx < 0 ? _SwipeSide.left : _SwipeSide.right;
    final action = side == _SwipeSide.left ? widget.left : widget.right;
    if (action == null || !action.enabled) {
      setState(() {
        _preview = _SwipeSide.none;
        _progress = 0;
      });
      return;
    }
    setState(() {
      _preview = side;
      _progress = (_dx.abs() / SwipeActions.thresholdPx).clamp(0.0, 1.0);
    });
  }

  void _onDragEnd(DragEndDetails _) {
    if (!widget.enabled || !_horizontal) {
      setState(_clearPreview);
      return;
    }
    final action = _activePreview;
    final past = _dx.abs() >= SwipeActions.thresholdPx;
    if (action == null || !action.enabled || !past) {
      setState(_clearPreview);
      return;
    }
    // Always arm a confirm chip; never commit on swipe release.
    setState(() {
      _armed = _preview;
      _explodeArmed = false;
      _progress = 1;
      _dx = 0;
      _axisLocked = false;
      _horizontal = false;
      _preview = _SwipeSide.none;
    });
    _scheduleArmTimeout();
  }

  void _onDragCancel() {
    if (_armed == _SwipeSide.none) {
      setState(_clearPreview);
    }
  }

  void _onChipTap() {
    final action = _activeArmed;
    if (action == null) return;
    if (action.destructive && !_explodeArmed) {
      setState(() => _explodeArmed = true);
      _scheduleArmTimeout();
      return;
    }
    final commit = action.onCommit;
    setState(_disarm);
    commit();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || (widget.left == null && widget.right == null)) {
      return widget.child;
    }

    final tintAction = _armed != _SwipeSide.none
        ? _activeArmed
        : (_progress > 0 ? _activePreview : null);
    final tintProgress = _armed != _SwipeSide.none ? 1.0 : _progress;
    final showChip = (_armed != _SwipeSide.none) ||
        (_preview != _SwipeSide.none && _progress > 0.25);
    final chipAction =
        _armed != _SwipeSide.none ? _activeArmed : _activePreview;
    final chipArmed = _armed != _SwipeSide.none;
    final chipOnLeading = (_armed == _SwipeSide.left) ||
        (_armed == _SwipeSide.none && _preview == _SwipeSide.left);

    Color? tint;
    if (tintAction != null && tintProgress > 0) {
      tint = Color.lerp(
        Colors.transparent,
        tintAction.color.withValues(alpha: 0.32),
        tintProgress,
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: _onDragStart,
      onHorizontalDragUpdate: _onDragUpdate,
      onHorizontalDragEnd: _onDragEnd,
      onHorizontalDragCancel: _onDragCancel,
      onTap: _armed != _SwipeSide.none ? () => setState(_disarm) : null,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          widget.child,
          // Tint over the child so opaque panels (Intent cards) pick it up,
          // not only the margin/background behind them.
          if (tint != null)
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(color: tint),
              ),
            ),
          if (showChip && chipAction != null)
            Positioned(
              top: 0,
              bottom: 0,
              left: chipOnLeading ? 8 : null,
              right: chipOnLeading ? null : 8,
              child: Center(
                child: _SwipeConfirmChip(
                  key: Key('swipe-confirm-${chipAction.id}'),
                  icon: chipAction.icon,
                  label: chipAction.label,
                  color: chipAction.color,
                  progress: chipArmed ? 1 : tintProgress,
                  armed: chipArmed,
                  explodeArmed: chipArmed && _explodeArmed,
                  onConfirm: chipArmed ? _onChipTap : null,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SwipeConfirmChip extends StatelessWidget {
  const _SwipeConfirmChip({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.progress,
    required this.armed,
    required this.explodeArmed,
    this.onConfirm,
  });

  final IconData icon;
  final String label;
  final Color color;
  final double progress;
  final bool armed;
  final bool explodeArmed;
  final VoidCallback? onConfirm;

  @override
  Widget build(BuildContext context) {
    final opacity = 0.35 + 0.65 * progress;
    final child = Material(
      color: color.withValues(alpha: opacity),
      shape: const CircleBorder(),
      elevation: armed ? 2 : 0,
      child: SizedBox(
        width: 40,
        height: 40,
        child: explodeArmed
            ? const Center(
                child: Text('💥', style: TextStyle(fontSize: 20)),
              )
            : Icon(icon, color: Colors.white, size: 22),
      ),
    );
    if (!armed || onConfirm == null) {
      return IgnorePointer(
        child: Semantics(
          label: label,
          child: child,
        ),
      );
    }
    return Semantics(
      button: true,
      label: explodeArmed ? 'Confirm $label' : label,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onConfirm,
        child: child,
      ),
    );
  }
}

/// Semantic colors aligned with companion swipe tints.
abstract final class SwipeActionColors {
  static const reject = Color(0xFFE57373);
  static const drop = Color(0xFFE57373);
  static const play = Color(0xFF81C784);
  static const queue = Color(0xFF64B5F6);
  static const markPlayed = Color(0xFF81C784);
}
