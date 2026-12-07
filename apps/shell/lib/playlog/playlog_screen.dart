import 'package:flutter/material.dart';

import '../shared/annotate_kit.dart';
import 'playlog_controller.dart';

/// Playlog paints only from [PlaylogController] (hub-driven); there is no
/// manual refresh.
class PlaylogScreen extends StatefulWidget {
  const PlaylogScreen({super.key, required this.controller});

  final PlaylogController controller;

  @override
  State<PlaylogScreen> createState() => _PlaylogScreenState();
}

class _PlaylogScreenState extends State<PlaylogScreen> {
  PlaylogController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.addListener(_onChanged);
    _c.start();
  }

  @override
  void didUpdateWidget(PlaylogScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onChanged);
      widget.controller.addListener(_onChanged);
    }
  }

  @override
  void dispose() {
    _c.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) {
      return;
    }
    setState(() {});
    final error = _c.lastError;
    if (error != null) {
      _c.clearError();
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(error)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _c.rows;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Toolbar(controller: _c),
        Expanded(
          child: ListView.builder(
            itemCount: rows.length,
            itemBuilder: (context, index) =>
                _PlaylogRowTile(controller: _c, row: rows[index]),
          ),
        ),
      ],
    );
  }
}

/// `[Queued Intent select] [▶ Play now]` (UI-ACTIONS Playlog Filters).
class _Toolbar extends StatelessWidget {
  const _Toolbar({required this.controller});

  final PlaylogController controller;

  @override
  Widget build(BuildContext context) {
    final intents = controller.intents;
    final playing = controller.playing;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        children: [
          Expanded(
            child: DropdownButton<String>(
              isExpanded: true,
              hint: const Text('Intent'),
              value: intents.any((i) => i.id == controller.intentId)
                  ? controller.intentId
                  : null,
              items: [
                for (final intent in intents)
                  DropdownMenuItem(
                    value: intent.id,
                    child: Text(
                      intent.name.isEmpty ? intent.id : intent.name,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (id) {
                if (id != null) {
                  controller.selectIntent(id);
                }
              },
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: playing ? 'Pause' : 'Play now',
            onPressed: controller.intentId == null ? null : controller.playNow,
            icon: Icon(playing ? Icons.pause : Icons.play_arrow),
          ),
        ],
      ),
    );
  }
}

class _PlaylogRowTile extends StatelessWidget {
  const _PlaylogRowTile({required this.controller, required this.row});

  final PlaylogController controller;
  final PlaylogRowView row;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final greyed = row.dropPending;
    final muted = row.muted || greyed;
    final textStyle = TextStyle(
      color: muted ? theme.disabledColor : null,
      decoration: row.rejectKind == PlaylogRejectKind.none
          ? null
          : TextDecoration.lineThrough,
    );
    final offset = row.offset;
    return Opacity(
      opacity: greyed ? 0.4 : 1,
      child: ListTile(
        isThreeLine: true,
        leading: row.canDrop || row.dropPending
            ? _DropButton(
                offset: offset,
                enabled: row.canDrop,
                onDrop: () => controller.dropFromSequence(row.id),
              )
            : Text(offset >= 0 ? '+$offset' : '$offset'),
        title: Text(row.title, style: textStyle),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _StatusLine(row: row),
            AnnotateKit(
              mix: row.data,
              onRate: (stars) => controller.rate(row.id, stars),
              onTag: (tag) => controller.tag(row.id, tag),
              onReject: () => controller.reject(row.id),
              onUnreject: () => controller.unreject(row.id),
            ),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (row.isPast && row.canPlay)
              IconButton(
                tooltip: 'Play previous',
                icon: const Icon(Icons.skip_previous),
                onPressed: () => controller.playRow(row),
              ),
            if (row.playing)
              IconButton(
                tooltip: 'Pause',
                icon: const Icon(Icons.pause),
                onPressed: controller.pauseCurrent,
              )
            else if (row.canPlay && !row.isPast)
              IconButton(
                tooltip: 'Play',
                icon: const Icon(Icons.play_arrow),
                onPressed: () => controller.playRow(row),
              ),
          ],
        ),
      ),
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.row});

  final PlaylogRowView row;

  @override
  Widget build(BuildContext context) {
    final glyph = row.statusGlyph;
    if (glyph.isEmpty) {
      return const SizedBox.shrink();
    }
    final size = row.showSize ? _formatBytes(row.sizeBytes) : null;
    final text = [glyph, if (size != null) size].join(' ');
    return Tooltip(
      message: row.cacheError ?? '',
      child: Text(text, style: Theme.of(context).textTheme.bodySmall),
    );
  }

  static String? _formatBytes(int? bytes) {
    if (bytes == null) {
      return null;
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).round()} KB';
  }
}

/// Upcoming `#` with confirm-click Drop (⊖ → 💥).
class _DropButton extends StatefulWidget {
  const _DropButton({
    required this.offset,
    required this.enabled,
    required this.onDrop,
  });

  final int offset;
  final bool enabled;
  final Future<void> Function() onDrop;

  @override
  State<_DropButton> createState() => _DropButtonState();
}

class _DropButtonState extends State<_DropButton> {
  bool _armed = false;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: widget.enabled
          ? () async {
              if (!_armed) {
                setState(() => _armed = true);
                return;
              }
              setState(() => _armed = false);
              await widget.onDrop();
            }
          : null,
      child: Text(
        _armed ? '💥' : '⊖ +${widget.offset}',
        semanticsLabel:
            _armed ? 'Confirm Drop from sequence' : 'Drop from sequence',
      ),
    );
  }
}
