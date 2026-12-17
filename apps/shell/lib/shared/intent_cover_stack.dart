import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import 'cover_image.dart';
import 'cover_thumb.dart';

/// Overlapping sequence covers for an Intent row (Web `.intent-cover-stack`).
///
/// [mixIds] should already be filtered to cover-bearing mixes (max 3). First
/// id paints on top; later thumbs fan down-right.
class IntentCoverStack extends StatelessWidget {
  const IntentCoverStack({
    super.key,
    required this.core,
    required this.mixIds,
    this.thumbSize = 40,
  });

  final DeviceCoreClient core;

  /// Cover-bearing mix ids in sequence order (caller caps at 3).
  final List<String> mixIds;

  /// Edge length of each thumb (Web ≈ 2.75rem).
  final double thumbSize;

  static const _offsets = <Offset>[
    Offset.zero,
    Offset(8, 8),
    Offset(16, 16),
  ];

  @override
  Widget build(BuildContext context) {
    final count = mixIds.length.clamp(0, 3);
    final stackSize = thumbSize + (count <= 1 ? 0 : (count == 2 ? 8 : 16));
    if (count == 0) {
      return SizedBox(
        width: thumbSize,
        height: thumbSize,
        child: CoverMissing(width: thumbSize, height: thumbSize),
      );
    }
    return SizedBox(
      width: stackSize,
      height: stackSize,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Paint back-to-front so sequence #1 (index 0) ends on top.
          for (var i = count - 1; i >= 0; i--)
            Positioned(
              left: _offsets[i].dx,
              top: _offsets[i].dy,
              child: CoverThumb(
                core: core,
                mixId: mixIds[i],
                hasCover: true,
                size: thumbSize,
              ),
            ),
        ],
      ),
    );
  }
}
