import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Post-frame scroll so [key]'s render object is revealed in [scroll]'s
/// viewport: the whole block when it fits, otherwise top-pinned.
///
/// Retries a few frames when layout is not ready yet (accordion remount,
/// async list grow). No-op when the block is already fully visible.
void scheduleRevealExpanded({
  required GlobalKey key,
  required ScrollController scroll,
  bool Function()? isMounted,
  int maxRetries = 8,
  Duration duration = const Duration(milliseconds: 200),
  Curve curve = Curves.easeInOut,
}) {
  var retries = 0;

  void attempt() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (isMounted != null && !isMounted()) {
        return;
      }
      if (_revealExpandedOnce(
        key: key,
        scroll: scroll,
        duration: duration,
        curve: curve,
      )) {
        return;
      }
      if (retries >= maxRetries) {
        return;
      }
      retries++;
      attempt();
    });
  }

  attempt();
}

/// Returns true when reveal succeeded or was unnecessary; false to retry.
bool _revealExpandedOnce({
  required GlobalKey key,
  required ScrollController scroll,
  required Duration duration,
  required Curve curve,
}) {
  if (!scroll.hasClients) {
    return false;
  }
  final target = key.currentContext?.findRenderObject();
  if (target == null || !target.attached) {
    return false;
  }
  final viewport = RenderAbstractViewport.maybeOf(target);
  if (viewport == null) {
    return false;
  }

  final topReveal = viewport.getOffsetToReveal(target, 0);
  final bottomReveal = viewport.getOffsetToReveal(target, 1);
  final max = scroll.position.maxScrollExtent;
  final viewH = scroll.position.viewportDimension;

  // Before children have real extents, reveal stays near 0 — retry.
  if (max < 1 && topReveal.offset.abs() < 1 && bottomReveal.offset.abs() < 1) {
    final box = target is RenderBox ? target : null;
    if (box != null && box.hasSize && box.size.height > viewH * 0.5) {
      // Tall first child with no scroll room yet — still try pin-top.
    } else if (box == null || !box.hasSize) {
      return false;
    }
  }

  final targetHeight =
      target is RenderBox && target.hasSize ? target.size.height : 0.0;
  final current = scroll.offset;
  final double next;
  if (targetHeight > 0 && targetHeight <= viewH) {
    // Full visibility when offset is in [bottomReveal, topReveal].
    final lo = bottomReveal.offset;
    final hi = topReveal.offset;
    if (current + 1 >= lo && current - 1 <= hi) {
      return true;
    }
    if (current < lo) {
      next = lo;
    } else {
      next = hi;
    }
  } else {
    // Taller than the pane (or unknown size): pin the top.
    next = topReveal.offset;
  }

  final clamped = next.clamp(0.0, max);
  if ((current - clamped).abs() < 1) {
    return true;
  }
  if (duration == Duration.zero) {
    scroll.jumpTo(clamped);
  } else {
    scroll.animateTo(clamped, duration: duration, curve: curve);
  }
  return true;
}
