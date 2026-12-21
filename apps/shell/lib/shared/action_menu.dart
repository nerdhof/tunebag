import 'package:flutter/material.dart';

/// Leading icon + label for Shell action menus (overflow and long-press).
PopupMenuItem<String> actionMenuItem({
  required String value,
  required IconData icon,
  required String label,
  bool enabled = true,
  Key? key,
}) {
  return PopupMenuItem<String>(
    key: key,
    value: value,
    enabled: enabled,
    child: Row(
      children: [
        Icon(icon, size: 20),
        const SizedBox(width: 12),
        Expanded(child: Text(label)),
      ],
    ),
  );
}

/// Flipped ↪ silhouette used for Queue / Enqueue cover verbs.
Widget queueReplyIcon({double size = 20, Color? color}) {
  return Transform.scale(
    scaleX: -1,
    scaleY: -1,
    child: Icon(Icons.reply, size: size, color: color),
  );
}

/// [PopupMenuItem] whose leading glyph is the Queue ↪ (not a plain [IconData]).
PopupMenuItem<String> actionMenuQueueItem({
  required String value,
  required String label,
  bool enabled = true,
  Key? key,
}) {
  return PopupMenuItem<String>(
    key: key,
    value: value,
    enabled: enabled,
    child: Row(
      children: [
        SizedBox(width: 20, height: 20, child: Center(child: queueReplyIcon())),
        const SizedBox(width: 12),
        Expanded(child: Text(label)),
      ],
    ),
  );
}

/// Show [items] anchored under [context]'s render box (cover disc / chip).
Future<void> showActionMenu({
  required BuildContext context,
  required List<PopupMenuEntry<String>> items,
  required void Function(String value) onSelected,
}) async {
  if (items.isEmpty) return;
  final box = context.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize) return;
  final overlay =
      Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null) return;
  final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
  final position = RelativeRect.fromRect(
    Rect.fromLTWH(topLeft.dx, topLeft.dy, box.size.width, box.size.height),
    Offset.zero & overlay.size,
  );
  final selected = await showMenu<String>(
    context: context,
    position: position,
    items: items,
  );
  if (selected != null) {
    onSelected(selected);
  }
}
