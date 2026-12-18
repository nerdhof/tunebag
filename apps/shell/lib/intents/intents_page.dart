import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../shared/cover_image.dart';
import '../shared/cover_thumb.dart';
import '../shared/focus_toolbar.dart';
import '../shared/intent_cover_stack.dart';
import '../shared/release_label.dart';
import '../shell_scaffold.dart' show kShellWideBreakpoint;
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'intent_filter_display.dart';
import 'intents_controller.dart';

/// Column count for the Intents grid (1–5 by width).
///
/// High thresholds so each card stays wide (cover + name/hours + menus).
/// Very narrow clients stay on a single column to avoid cramped wraps.
int intentsGridColumnCount(double width) {
  if (width < 520) return 1;
  if (width < 900) return 2;
  if (width < 1300) return 3;
  if (width < 1700) return 4;
  return 5;
}

/// Cover-stack outer size for up to three thumbs (matches [_IntentCard]).
double intentCoverStackSize(int coverCount) {
  const thumb = 48.0;
  final count = coverCount.clamp(0, 3);
  return thumb + (count <= 1 ? 0.0 : (count == 2 ? 8.0 : 16.0));
}

class IntentsPage extends StatefulWidget {
  const IntentsPage({
    super.key,
    required this.core,
    required this.playback,
    this.hub,
  });

  final DeviceCoreClient core;
  final ShellPlaybackController playback;

  /// Test override; in the app tree the hub comes from [ShellViewHubScope].
  final ShellViewHub? hub;

  @override
  State<IntentsPage> createState() => _IntentsPageState();
}

class _IntentsPageState extends State<IntentsPage> {
  late final IntentsController _controller = IntentsController(
    core: widget.core,
    hub: widget.hub ?? ShellViewHubScope.of(context),
  )..addListener(_onChanged);
  String? _deviceId;

  @override
  void initState() {
    super.initState();
    unawaited(_boot());
  }

  Future<void> _boot() async {
    final id = await widget.core.deviceId();
    if (mounted) setState(() => _deviceId = id);
  }

  void _onChanged() {
    final error = _controller.lastError;
    if (error != null) {
      _controller.clearError();
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onChanged)
      ..dispose();
    super.dispose();
  }

  /// Play intent: Focus + Sequence head becomes Current (peers yield). Never
  /// just a Pause, even when another Intent is playing.
  Future<void> _playIntent(String intentId) async {
    await widget.playback.selectIntent(intentId);
    final message = await widget.playback.playIntent(intentId: intentId);
    if (message != null && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  bool _panelOpen(String intentId) =>
      _controller.isExpanded(intentId) ||
      _controller.hoursEditors.containsKey(intentId);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => _body(context),
    );
  }

  Widget _body(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= kShellWideBreakpoint;
    final columns = intentsGridColumnCount(width);
    final toolbar = FocusToolbar(
      filters: const SizedBox.shrink(),
      actions: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton(
            key: const Key('intents-create'),
            style: FocusToolbar.actionStyle,
            onPressed: () async {
              final name = await _promptName(context, 'New intent');
              final deviceId = _deviceId;
              if (name != null && name.isNotEmpty && deviceId != null) {
                await _controller.create(name, deviceId: deviceId);
              }
            },
            child: const Text('Create intent'),
          ),
          TextButton(
            key: const Key('intents-fill-all'),
            style: FocusToolbar.actionStyle,
            onPressed: () async {
              await _controller.fillAll();
              if (mounted && _controller.lastError == null) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Fill all scheduled')),
                );
              }
            },
            child: const Text('Fill all'),
          ),
        ],
      ),
    );

    final intents = _controller.intents;
    final list = Expanded(
      child: ListView(
        key: const Key('intents-grid'),
        padding: const EdgeInsets.all(8),
        children: [
          for (var i = 0; i < intents.length; i += columns)
            _gridRow(
              intents.sublist(i, math.min(i + columns, intents.length)),
              columns: columns,
            ),
        ],
      ),
    );

    // Wide: toolbar above; narrow: below (above Player / bottom nav).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: wide ? [toolbar, list] : [list, toolbar],
    );
  }

  Widget _intentCardAt(Map<String, dynamic> intent) {
    final id = intent['id'] as String;
    return _IntentCard(
      intent: intent,
      controller: _controller,
      core: widget.core,
      deviceHours: _deviceHours(intent),
      coverMixIds: _controller.coverMixIds(id),
      assignmentLabel: _assignmentLabel,
      highlighted: _panelOpen(id),
      onPlay: () => _playIntent(id),
    );
  }

  Widget _gridRow(
    List<Map<String, dynamic>> rowIntents, {
    required int columns,
  }) {
    // Stable card row (no tree swap on expand) + separate full-width panel.
    // Equal height only within the row so one tall Intent does not pad the
    // whole grid (and single-column layouts stay content-sized).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var c = 0; c < columns; c++)
                Expanded(
                  child: c < rowIntents.length
                      ? Padding(
                          padding: const EdgeInsets.all(4),
                          child: _intentCardAt(rowIntents[c]),
                        )
                      : const SizedBox.shrink(),
                ),
            ],
          ),
        ),
        for (final intent in rowIntents)
          if (_panelOpen(intent['id'] as String))
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
              child: _IntentExpandPanel(
                key: Key('intent-panel-${intent['id']}'),
                intent: intent,
                controller: _controller,
                core: widget.core,
                localDeviceId: _deviceId,
                sequenceEntryLabel: _sequenceEntryLabel,
              ),
            ),
      ],
    );
  }

  List<Map<String, dynamic>> _deviceHours(Map<String, dynamic> intent) {
    final raw = intent['device_hours'];
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (e is Map) Map<String, dynamic>.from(e),
    ];
  }

  String _assignmentLabel(
    Map<String, dynamic> intent,
    Map<String, dynamic> dh,
  ) {
    final deviceId = dh['device_id'] as String? ?? '';
    final name = _controller.deviceName(deviceId);
    final budget = dh['budget_seconds'];
    final budgetSeconds = budget is int
        ? budget
        : budget is num
            ? budget.toInt()
            : 0;
    final buf = StringBuffer('$name: ${_formatDuration(budgetSeconds)}');
    final cov = _controller.coverageFor(intent, deviceId);
    if (cov != null) {
      final count = cov['mix_count'];
      final assigned = cov['assigned_seconds'];
      final mixCount = count is int
          ? count
          : count is num
              ? count.toInt()
              : 0;
      final assignedSeconds = assigned is int
          ? assigned
          : assigned is num
              ? assigned.toInt()
              : 0;
      buf.write(' ($mixCount→${_formatDuration(assignedSeconds)})');
    }
    final expiry = _expirySuffix(dh['expires_at'] as String?);
    if (expiry != null) buf.write(expiry);
    return buf.toString();
  }

  String? _expirySuffix(String? expiresAt) {
    if (expiresAt == null || expiresAt.isEmpty) return null;
    final until = DateTime.tryParse(expiresAt);
    if (until == null) return null;
    final hours =
        until.toUtc().difference(DateTime.now().toUtc()).inMinutes / 60.0;
    if (hours <= 0) return ' · expired';
    final rounded = hours < 10
        ? (hours * 2).round() / 2.0
        : hours.roundToDouble();
    final label = rounded == rounded.roundToDouble()
        ? '${rounded.toInt()}'
        : rounded.toStringAsFixed(1);
    return ' · expires in ${label}h';
  }

  String _formatDuration(int seconds) {
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    return '$h:${m.toString().padLeft(2, '0')}';
  }

  String _sequenceEntryLabel(Map<String, dynamic> entry) {
    final title = entry['title'] as String?;
    final artist = entry['artist'] as String?;
    if ((title == null || title.isEmpty) &&
        (artist == null || artist.isEmpty)) {
      return entry['mix_id']?.toString() ?? 'Missing release';
    }
    return formatReleaseLabelFromMap(entry);
  }

  Future<String?> _promptName(BuildContext context, String title) async {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}

/// Collapsed Intent cards — muted grey so the expand surface stands out.
Color _intentCardSurfaceColor(ThemeData theme) =>
    theme.colorScheme.surfaceContainerHighest;

/// Expanded Intent card + sequence panel — lighter shared surface.
Color _intentExpandSurfaceColor(ThemeData theme) =>
    theme.colorScheme.surface;

class _IntentCard extends StatelessWidget {
  const _IntentCard({
    required this.intent,
    required this.controller,
    required this.core,
    required this.deviceHours,
    required this.coverMixIds,
    required this.assignmentLabel,
    required this.highlighted,
    required this.onPlay,
  });

  final Map<String, dynamic> intent;
  final IntentsController controller;
  final DeviceCoreClient core;
  final List<Map<String, dynamic>> deviceHours;
  final List<String> coverMixIds;
  final String Function(Map<String, dynamic>, Map<String, dynamic>)
      assignmentLabel;

  /// True while this Intent’s sequence/hours panel is open — match panel fill.
  final bool highlighted;
  final VoidCallback onPlay;

  String get _id => intent['id'] as String;

  bool get _canAddHours {
    if (controller.hoursEditors.containsKey(_id)) return false;
    final assigned = <String>{
      for (final dh in deviceHours)
        if (dh['device_id'] is String) dh['device_id'] as String,
    };
    return controller.devices.any(
      (d) => d['id'] is String && !assigned.contains(d['id']),
    );
  }

  static const double _thumbSize = 48;

  /// Matches [IntentCoverStack] outer size for [coverMixIds].
  double get _coverStackSize => intentCoverStackSize(coverMixIds.length);

  @override
  Widget build(BuildContext context) {
    final expanded = controller.isExpanded(_id);
    final theme = Theme.of(context);
    final coverSize = _coverStackSize;

    return Card(
      key: ValueKey(_id),
      margin: const EdgeInsets.all(2),
      clipBehavior: Clip.hardEdge,
      color: highlighted
          ? _intentExpandSurfaceColor(theme)
          : _intentCardSurfaceColor(theme),
      child: Padding(
        padding: const EdgeInsets.all(8),
        // Row stretch (from grid IntrinsicHeight) + Spacers: expand sits on
        // the bottom edge; slack stays below hours, not between tags and hours.
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: coverSize,
              child: Column(
                children: [
                  SizedBox(
                    width: coverSize,
                    height: coverSize,
                    child: Stack(
                      children: [
                        IntentCoverStack(
                          key: Key('intent-cover-stack-$_id'),
                          core: core,
                          mixIds: coverMixIds,
                          thumbSize: _thumbSize,
                        ),
                        // Center on the front cover (top-left thumb), not the fan.
                        Positioned(
                          left: 0,
                          top: 0,
                          width: _thumbSize,
                          height: _thumbSize,
                          child: Center(
                            child: Material(
                              color: const Color(0x8C000000),
                              shape: const CircleBorder(),
                              child: Tooltip(
                                message: 'Play intent',
                                child: InkWell(
                                  key: Key('intent-cover-play-$_id'),
                                  customBorder: const CircleBorder(),
                                  onTap: onPlay,
                                  child: const SizedBox(
                                    width: 28,
                                    height: 28,
                                    child: Icon(
                                      Icons.play_arrow,
                                      color: Colors.white,
                                      size: 18,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  SizedBox(
                    width: coverSize,
                    child: IconButton(
                      key: Key('intent-sequence-toggle-$_id'),
                      tooltip: expanded ? 'Hide sequence' : 'Show sequence',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: BoxConstraints(
                        minWidth: coverSize,
                        minHeight: 28,
                      ),
                      iconSize: 20,
                      onPressed: () =>
                          controller.setExpanded(_id, !expanded),
                      icon: Icon(
                        expanded ? Icons.expand_less : Icons.expand_more,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          intent['name'] as String? ?? '',
                          style: theme.textTheme.titleSmall,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      _OverflowMenu(
                        menuKey: Key('intent-menu-$_id'),
                        size: _OverflowMenu.intentSize,
                        iconSize: 16,
                        onSelected: (value) {
                          switch (value) {
                            case 'fill':
                              unawaited(controller.fillNow(_id));
                            case 'regenerate':
                              unawaited(
                                controller.regenerateSequence(_id),
                              );
                            case 'delete':
                              unawaited(controller.delete(_id));
                            case 'add_hours':
                              controller.openAddHours(_id);
                          }
                        },
                        items: [
                          const PopupMenuItem(
                            value: 'fill',
                            child: Text('Fill now'),
                          ),
                          const PopupMenuItem(
                            value: 'regenerate',
                            child: Text('Regenerate sequence'),
                          ),
                          const PopupMenuItem(
                            value: 'delete',
                            child: Text('Delete'),
                          ),
                          if (_canAddHours)
                            const PopupMenuItem(
                              value: 'add_hours',
                              child: Text('Add hours'),
                            ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  IntentFilterCriteria(
                    intent: intent,
                    artistName: controller.artistName,
                  ),
                  const SizedBox(height: 8),
                  if (deviceHours.isEmpty)
                    Text(
                      'No device hours',
                      style: theme.textTheme.bodySmall,
                    )
                  else
                    for (final dh in deviceHours)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              assignmentLabel(intent, dh),
                              style: theme.textTheme.bodySmall,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          _OverflowMenu(
                            menuKey: Key(
                              'intent-hours-menu-$_id-${dh['device_id']}',
                            ),
                            size: _OverflowMenu.hoursSize,
                            iconSize: 16,
                            onSelected: (value) {
                              final deviceId = dh['device_id'] as String;
                              switch (value) {
                                case 'edit':
                                  controller.openEditHours(_id, deviceId);
                                case 'remove':
                                  unawaited(
                                    controller.removeHours(
                                      intentId: _id,
                                      deviceId: deviceId,
                                    ),
                                  );
                              }
                            },
                            items: const [
                              PopupMenuItem(
                                value: 'edit',
                                child: Text('Edit hours'),
                              ),
                              PopupMenuItem(
                                value: 'remove',
                                child: Text('Remove hours'),
                              ),
                            ],
                          ),
                        ],
                      ),
                  const Spacer(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Horizontal-dots menu in a shared [columnWidth] so glyph left edges line up.
class _OverflowMenu extends StatelessWidget {
  const _OverflowMenu({
    required this.menuKey,
    required this.onSelected,
    required this.items,
    required this.size,
    required this.iconSize,
  });

  final Key menuKey;
  final void Function(String value) onSelected;
  final List<PopupMenuEntry<String>> items;
  final double size;
  final double iconSize;

  /// Match title line height so the name row does not pad above the filter tags.
  static const double intentSize = 20;
  static const double hoursSize = 18;
  static const double columnWidth = intentSize;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: columnWidth,
      height: size,
      child: Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: size,
          height: size,
          child: PopupMenuButton<String>(
            key: menuKey,
            padding: EdgeInsets.zero,
            splashRadius: size / 2,
            tooltip: 'Actions',
            onSelected: onSelected,
            itemBuilder: (_) => items,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Icon(Icons.more_horiz, size: iconSize),
            ),
          ),
        ),
      ),
    );
  }
}

class _IntentExpandPanel extends StatelessWidget {
  const _IntentExpandPanel({
    super.key,
    required this.intent,
    required this.controller,
    required this.core,
    required this.localDeviceId,
    required this.sequenceEntryLabel,
  });

  final Map<String, dynamic> intent;
  final IntentsController controller;
  final DeviceCoreClient core;
  final String? localDeviceId;
  final String Function(Map<String, dynamic>) sequenceEntryLabel;

  static const double _sequenceCoverSize = 28;
  /// Cap before `+100` — three digits overflow the fixed index column.
  static const int _maxVisibleSequenceEntries = 99;
  static const double _sequenceIndexWidth = 36;

  String get _id => intent['id'] as String;

  bool get _canAddHours {
    if (controller.hoursEditors.containsKey(_id)) return false;
    final assigned = <String>{};
    final raw = intent['device_hours'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map && e['device_id'] is String) {
          assigned.add(e['device_id'] as String);
        }
      }
    }
    return controller.devices.any(
      (d) => d['id'] is String && !assigned.contains(d['id']),
    );
  }

  @override
  Widget build(BuildContext context) {
    final editor = controller.hoursEditors[_id];
    final expanded = controller.isExpanded(_id);
    final entries =
        controller.sequenceEntries(_id) ?? const <Map<String, dynamic>>[];
    final visibleCount = entries.length > _maxVisibleSequenceEntries
        ? _maxVisibleSequenceEntries
        : entries.length;
    final overflow = entries.length - visibleCount;
    final theme = Theme.of(context);

    return Material(
      color: _intentExpandSurfaceColor(theme),
      elevation: theme.cardTheme.elevation ?? 1,
      shadowColor: theme.shadowColor,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_canAddHours)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: Key('intent-panel-add-hours-$_id'),
                onPressed: () => controller.openAddHours(_id),
                child: const Text('Add hours'),
              ),
            ),
          if (editor != null)
            _HoursEditor(
              intent: intent,
              editor: editor,
              controller: controller,
              localDeviceId: localDeviceId,
            ),
          if (expanded) ...[
            Column(
              children: [
                if (entries.isEmpty)
                  const ListTile(
                    dense: true,
                    title: Text('No sequence entries'),
                  )
                else ...[
                  for (var i = 0; i < visibleCount; i++)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      child: Row(
                        children: [
                          _SequenceIndexDrop(
                            index: i + 1,
                            onDrop: () => controller.dropFromSequence(
                              intentId: _id,
                              mixId: entries[i]['mix_id'] as String,
                            ),
                          ),
                          const SizedBox(width: 4),
                          CoverThumb(
                            core: core,
                            mixId: entries[i]['mix_id'] as String,
                            hasCover: entries[i]['has_cover'] == true,
                            size: _sequenceCoverSize,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              sequenceEntryLabel(entries[i]),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (overflow > 0)
                    Padding(
                      key: Key('intent-sequence-overflow-$_id'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: _sequenceIndexWidth,
                            height: 28,
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: Text(
                                '…',
                                textAlign: TextAlign.right,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          const CoverMissing(
                            width: _sequenceCoverSize,
                            height: _sequenceCoverSize,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '$overflow more '
                              '${overflow == 1 ? 'release' : 'releases'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
            // Same compact chevron as under the cover stack.
            Center(
              child: SizedBox(
                width: 48,
                child: IconButton(
                  key: Key('intent-sequence-collapse-$_id'),
                  tooltip: 'Hide sequence',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 28,
                  ),
                  iconSize: 20,
                  onPressed: () => controller.setExpanded(_id, false),
                  icon: const Icon(Icons.expand_less),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Sequence `#`: `+N` until hover / tap reveals Drop (⊖ → 💥), same as Playlog.
class _SequenceIndexDrop extends StatefulWidget {
  const _SequenceIndexDrop({
    required this.index,
    required this.onDrop,
  });

  final int index;
  final Future<void> Function() onDrop;

  @override
  State<_SequenceIndexDrop> createState() => _SequenceIndexDropState();
}

class _SequenceIndexDropState extends State<_SequenceIndexDrop> {
  bool _hovered = false;
  bool _revealed = false;
  bool _armed = false;
  Timer? _armTimer;

  static const _armTimeout = Duration(seconds: 4);

  bool get _showDrop => _hovered || _revealed || _armed;

  String get _indexText => '+${widget.index}';

  @override
  void dispose() {
    _armTimer?.cancel();
    super.dispose();
  }

  void _clearArm() {
    _armTimer?.cancel();
    _armTimer = null;
    _armed = false;
  }

  void _arm() {
    _armTimer?.cancel();
    setState(() => _armed = true);
    _armTimer = Timer(_armTimeout, () {
      if (!mounted) return;
      setState(() {
        _clearArm();
        if (!_hovered) {
          _revealed = false;
        }
      });
    });
  }

  void _onExit() {
    setState(() {
      _hovered = false;
      if (!_armed) {
        _revealed = false;
      }
    });
  }

  Future<void> _onTap() async {
    if (!_showDrop) {
      setState(() => _revealed = true);
      return;
    }
    if (!_armed) {
      _arm();
      return;
    }
    setState(() {
      _clearArm();
      _revealed = false;
    });
    await widget.onDrop();
  }

  @override
  Widget build(BuildContext context) {
    final label = _armed
        ? '💥'
        : _showDrop
            ? '⊖'
            : _indexText;
    final semantics = _armed
        ? 'Confirm Drop from sequence'
        : _showDrop
            ? 'Drop from sequence'
            : 'Sequence $_indexText';
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
        );
    return MouseRegion(
      onEnter: (_) {
        if (!_hovered) {
          setState(() => _hovered = true);
        }
      },
      onExit: (_) => _onExit(),
      child: Tooltip(
        message: _showDrop
            ? (_armed
                ? 'Confirm Drop from sequence'
                : 'Drop from sequence')
            : '',
        child: InkWell(
          onTap: _onTap,
          borderRadius: BorderRadius.circular(4),
          child: SizedBox(
            width: 36,
            height: 28,
            child: Align(
              alignment: Alignment.centerRight,
              child: Text(
                label,
                textAlign: TextAlign.right,
                style: _showDrop
                    ? Theme.of(context).textTheme.titleMedium
                    : style,
                semanticsLabel: semantics,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HoursEditor extends StatefulWidget {
  const _HoursEditor({
    required this.intent,
    required this.editor,
    required this.controller,
    required this.localDeviceId,
  });

  final Map<String, dynamic> intent;
  final HoursEditorState editor;
  final IntentsController controller;
  final String? localDeviceId;

  @override
  State<_HoursEditor> createState() => _IntentHoursEditorState();
}

class _IntentHoursEditorState extends State<_HoursEditor> {
  late String? _deviceId;
  late final TextEditingController _hours;
  late final TextEditingController _expires;

  @override
  void initState() {
    super.initState();
    final assigned = <String>{};
    final raw = widget.intent['device_hours'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map && e['device_id'] is String) {
          assigned.add(e['device_id'] as String);
        }
      }
    }

    if (widget.editor.mode == HoursEditorMode.edit) {
      _deviceId = widget.editor.deviceId;
      final existing = _existingHours(_deviceId);
      final budget = existing?['budget_seconds'];
      final budgetSeconds = budget is int
          ? budget
          : budget is num
              ? budget.toInt()
              : 3600;
      _hours = TextEditingController(
        text: _hoursFromSeconds(budgetSeconds),
      );
      _expires = TextEditingController(
        text: _expiresInHours(existing?['expires_at'] as String?),
      );
    } else {
      final available = widget.controller.devices
          .where((d) => d['id'] is String && !assigned.contains(d['id']))
          .toList();
      _deviceId = available.isNotEmpty
          ? available.first['id'] as String
          : widget.localDeviceId;
      final defaultHours =
          _deviceId != null && _deviceId == widget.localDeviceId ? '8' : '2';
      _hours = TextEditingController(text: defaultHours);
      _expires = TextEditingController();
    }
  }

  @override
  void dispose() {
    _hours.dispose();
    _expires.dispose();
    super.dispose();
  }

  Map<String, dynamic>? _existingHours(String? deviceId) {
    if (deviceId == null) return null;
    final raw = widget.intent['device_hours'];
    if (raw is! List) return null;
    for (final e in raw) {
      if (e is Map && e['device_id'] == deviceId) {
        return Map<String, dynamic>.from(e);
      }
    }
    return null;
  }

  String _hoursFromSeconds(int seconds) {
    final h = seconds / 3600.0;
    if (h == h.roundToDouble()) return '${h.toInt()}';
    return h.toStringAsFixed(1);
  }

  String _expiresInHours(String? expiresAt) {
    if (expiresAt == null || expiresAt.isEmpty) return '';
    final until = DateTime.tryParse(expiresAt);
    if (until == null) return '';
    final hours =
        until.toUtc().difference(DateTime.now().toUtc()).inMinutes / 60.0;
    if (hours <= 0) return '0';
    if (hours == hours.roundToDouble()) return '${hours.toInt()}';
    return hours.toStringAsFixed(1);
  }

  Future<void> _save() async {
    final deviceId = _deviceId;
    if (deviceId == null) return;
    final hours = double.tryParse(_hours.text.trim());
    if (hours == null || hours <= 0) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Hours must be greater than 0')),
        );
      return;
    }
    final budgetSeconds = (hours * 3600).round();
    final expiresRaw = _expires.text.trim();
    String? expiresAt;
    var clearExpiresAt = false;
    if (widget.editor.mode == HoursEditorMode.edit && expiresRaw.isEmpty) {
      clearExpiresAt = true;
    } else if (expiresRaw.isNotEmpty) {
      final until = double.tryParse(expiresRaw);
      if (until == null || until < 0) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Expires in must be a non-negative number of hours'),
            ),
          );
        return;
      }
      if (until > 0) {
        expiresAt = DateTime.now()
            .toUtc()
            .add(Duration(milliseconds: (until * 3600 * 1000).round()))
            .toIso8601String();
      } else {
        clearExpiresAt = true;
      }
    }
    await widget.controller.setHours(
      intentId: widget.intent['id'] as String,
      deviceId: deviceId,
      budgetSeconds: budgetSeconds,
      expiresAt: expiresAt,
      clearExpiresAt: clearExpiresAt,
    );
  }

  @override
  Widget build(BuildContext context) {
    final assigned = <String>{};
    final raw = widget.intent['device_hours'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map && e['device_id'] is String) {
          assigned.add(e['device_id'] as String);
        }
      }
    }
    final available = widget.controller.devices
        .where((d) => d['id'] is String && !assigned.contains(d['id']))
        .toList();

    if (widget.editor.mode == HoursEditorMode.add &&
        _deviceId != null &&
        assigned.contains(_deviceId)) {
      // Soft/hard apply assigned the selected device while this editor is still
      // mounted — close instead of rebuilding a Dropdown whose value is gone
      // from `items` (that assertion strands the Intent card).
      final intentId = widget.intent['id'] as String;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.controller.cancelHoursEditor(intentId);
      });
      return const SizedBox.shrink();
    }

    if (widget.editor.mode == HoursEditorMode.add &&
        available.isEmpty &&
        _deviceId == null) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            const Expanded(
              child: Text('All known devices already have hours'),
            ),
            TextButton(
              onPressed: () => widget.controller
                  .cancelHoursEditor(widget.intent['id'] as String),
              child: const Text('Cancel'),
            ),
          ],
        ),
      );
    }

    // Never pass a value that is not in `items` (Flutter asserts and breaks paint).
    final dropdownValue =
        available.any((d) => d['id'] == _deviceId) ? _deviceId : null;

    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.editor.mode == HoursEditorMode.add)
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Device'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: dropdownValue,
                  items: [
                    for (final d in available)
                      DropdownMenuItem(
                        value: d['id'] as String,
                        child: Text(
                          (d['name'] as String?)?.isNotEmpty == true
                              ? d['name'] as String
                              : d['id'] as String,
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    setState(() {
                      _deviceId = v;
                      if (v != null && v == widget.localDeviceId) {
                        _hours.text = '8';
                      } else if (v != null) {
                        _hours.text = '2';
                      }
                    });
                  },
                ),
              ),
            )
          else
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Device'),
              child: Text(widget.controller.deviceName(_deviceId ?? '')),
            ),
          TextField(
            controller: _hours,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Hours'),
          ),
          TextField(
            controller: _expires,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Expires in (hours)',
              hintText: 'optional',
            ),
          ),
          Row(
            children: [
              TextButton(
                onPressed: _save,
                child: Text(
                  widget.editor.mode == HoursEditorMode.edit
                      ? 'Save hours'
                      : 'Add hours',
                ),
              ),
              TextButton(
                onPressed: () => widget.controller
                    .cancelHoursEditor(widget.intent['id'] as String),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
