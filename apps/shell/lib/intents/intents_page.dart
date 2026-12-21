import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../shared/action_menu.dart';
import '../shared/cover_image.dart';
import '../shared/cover_thumb.dart';
import '../shared/focus_toolbar.dart';
import '../shared/intent_cover_stack.dart';
import '../shared/list_filters.dart';
import '../shared/platform_source_link.dart';
import '../shared/release_label.dart';
import '../shared/reveal_expanded.dart';
import '../shared/swipe_actions.dart';
import '../shared/tag_editor.dart';
import '../shell_scaffold.dart' show kShellWideBreakpoint;
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'intent_chance_math.dart';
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
  final ScrollController _scroll = ScrollController();
  final GlobalKey _revealKey = GlobalKey();
  String? _deviceId;
  String? _revealedExpandedId;
  int? _revealedSequenceLen;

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
    _maybeScheduleExpandReveal();
  }

  /// Scroll so the open Sequence card + panel stay in view (accordion /
  /// async sequence load can push them off-screen).
  void _maybeScheduleExpandReveal() {
    final id = _controller.expandedSequenceId;
    if (id == null) {
      _revealedExpandedId = null;
      _revealedSequenceLen = null;
      return;
    }
    final len = _controller.sequenceEntries(id)?.length;
    final opened = id != _revealedExpandedId;
    final grew = !opened && len != null && len != _revealedSequenceLen;
    if (!opened && !grew) {
      return;
    }
    _revealedExpandedId = id;
    _revealedSequenceLen = len;
    scheduleRevealExpanded(
      key: _revealKey,
      scroll: _scroll,
      isMounted: () => mounted,
    );
  }

  @override
  void dispose() {
    _scroll.dispose();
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

  /// Cover disc: Pause while live-playing; Skip when this Intent is already
  /// Current (advance); Focused-but-not-Current still Play intent (jump in).
  Future<void> _coverTransport(String intentId) async {
    switch (_controller.coverTransport(intentId)) {
      case IntentCoverTransport.pause:
        await widget.playback.pause();
      case IntentCoverTransport.skip:
        if (_controller.playerIntentId == intentId) {
          await widget.playback.selectIntent(intentId);
          await widget.playback.skip();
        } else {
          await _playIntent(intentId);
        }
      case IntentCoverTransport.play:
        await _playIntent(intentId);
    }
  }

  bool _panelOpen(String intentId) =>
      _controller.isExpanded(intentId) ||
      _controller.hoursEditors.contains(intentId) ||
      _controller.metaEditors.contains(intentId);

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
      filters: FocusFilterStrip(
        children: [
          NameFilterField(
            fieldKey: const Key('intent-name-filter'),
            value: _controller.nameFilter,
            hintText: 'Filter name…',
            onChanged: (v) => _controller.nameFilter = v,
          ),
          TagListFilter(
            key: const Key('intent-tag-filters'),
            tags: _controller.listFilterTags,
            suggestTags: _controller.suggestTags,
            onAdd: (tag) async {
              _controller.listFilterTags = [
                ..._controller.listFilterTags,
                tag,
              ];
            },
            onRemove: (tag) async {
              _controller.listFilterTags = [
                for (final t in _controller.listFilterTags)
                  if (t != tag) t,
              ];
            },
          ),
          ArtistListFilter(
            key: const Key('intent-artist-filters'),
            artistIds: _controller.listFilterArtistIds,
            artistName: _controller.artistName,
            artists: _controller.artists,
            onAdd: (id) async {
              _controller.listFilterArtistIds = [
                ..._controller.listFilterArtistIds,
                id,
              ];
            },
            onRemove: (id) async {
              _controller.listFilterArtistIds = [
                for (final a in _controller.listFilterArtistIds)
                  if (a != id) a,
              ];
            },
          ),
          SourceFilterToggles(
            key: const Key('intent-source-filters'),
            semanticsLabel: 'Intent sources',
            selected: _controller.listFilterPlatforms,
            onChanged: (v) => _controller.listFilterPlatforms = v,
          ),
        ],
      ),
      actions: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: 'Create intent',
            child: TextButton(
              key: const Key('intents-create'),
              style: FocusToolbar.iconActionStyleOf(context),
              onPressed: () async {
                final name = await _promptName(context, 'New intent');
                final deviceId = _deviceId;
                if (name != null && name.isNotEmpty && deviceId != null) {
                  await _controller.create(name, deviceId: deviceId);
                }
              },
              child: const Text('✚', style: TextStyle(fontSize: 18, height: 1)),
            ),
          ),
          Tooltip(
            message: 'Fill all',
            child: TextButton(
              key: const Key('intents-fill-all'),
              style: FocusToolbar.iconActionStyleOf(context),
              onPressed: () async {
                await _controller.fillAll();
                if (mounted && _controller.lastError == null) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Fill all scheduled')),
                  );
                }
              },
              child: Icon(
                Icons.arrow_downward,
                size: 18,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        ],
      ),
    );

    final intents = _controller.visibleIntents;
    final list = Expanded(
      child: ListView(
        key: const Key('intents-grid'),
        controller: _scroll,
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
      coverTransport: _controller.coverTransport(id),
      onCoverTransport: () => _coverTransport(id),
      onPlayIntent: () => unawaited(_playIntent(id)),
    );
  }

  Widget _gridRow(
    List<Map<String, dynamic>> rowIntents, {
    required int columns,
  }) {
    // Stable card row (no tree swap on expand) + separate full-width sequence
    // block under the row (no nested Material/Card chrome).
    // Equal height only within the row so one tall Intent does not pad the
    // whole grid (and single-column layouts stay content-sized).
    final revealId = _controller.expandedSequenceId;
    final hostsReveal = revealId != null &&
        rowIntents.any((intent) => intent['id'] == revealId);
    return Column(
      key: hostsReveal ? _revealKey : null,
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
    final rounded =
        hours < 10 ? (hours * 2).round() / 2.0 : hours.roundToDouble();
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

/// Expanded Intent card highlight — lighter than collapsed card fill.
Color _intentExpandSurfaceColor(ThemeData theme) => theme.colorScheme.surface;

class _IntentCard extends StatelessWidget {
  const _IntentCard({
    required this.intent,
    required this.controller,
    required this.core,
    required this.deviceHours,
    required this.coverMixIds,
    required this.assignmentLabel,
    required this.highlighted,
    required this.coverTransport,
    required this.onCoverTransport,
    required this.onPlayIntent,
  });

  final Map<String, dynamic> intent;
  final IntentsController controller;
  final DeviceCoreClient core;
  final List<Map<String, dynamic>> deviceHours;
  final List<String> coverMixIds;
  final String Function(Map<String, dynamic>, Map<String, dynamic>)
      assignmentLabel;

  /// True while this Intent’s sequence/hours block is open.
  final bool highlighted;
  final IntentCoverTransport coverTransport;
  final VoidCallback onCoverTransport;

  /// Right-swipe: always Play intent (never Pause).
  final VoidCallback onPlayIntent;

  String get _id => intent['id'] as String;

  static const double _thumbSize = 48;

  /// Fold glyph under the … menu (same size as catalog artist fold).
  static const double _foldGlyphSize = 20;

  /// Matches [IntentCoverStack] outer size for [coverMixIds].
  double get _coverStackSize => intentCoverStackSize(coverMixIds.length);

  List<PopupMenuEntry<String>> _actionItems() {
    final (IconData coverIcon, String coverLabel, String coverValue) =
        switch (coverTransport) {
      IntentCoverTransport.pause => (Icons.pause, 'Pause', 'cover_pause'),
      IntentCoverTransport.skip => (Icons.skip_next, 'Skip', 'cover_skip'),
      IntentCoverTransport.play => (
          Icons.play_arrow,
          'Play intent',
          'cover_play',
        ),
    };
    return [
      actionMenuItem(
        value: coverValue,
        icon: coverIcon,
        label: coverLabel,
      ),
      if (intent['adhoc'] == true)
        actionMenuItem(
          value: 'keep',
          icon: Icons.bolt,
          label: 'Keep intent',
        ),
      actionMenuItem(
        value: 'edit_intent',
        icon: Icons.edit_outlined,
        label: 'Edit intent',
      ),
      actionMenuItem(
        value: 'edit_hours',
        icon: Icons.schedule,
        label: 'Edit hours',
      ),
      actionMenuItem(
        value: 'fill',
        icon: Icons.download,
        label: 'Fill now',
      ),
      actionMenuItem(
        value: 'regenerate',
        icon: Icons.autorenew,
        label: 'Regenerate sequence',
      ),
      actionMenuItem(
        value: 'delete',
        icon: Icons.delete_outline,
        label: 'Delete',
      ),
    ];
  }

  void _onMenuSelected(String value) {
    switch (value) {
      case 'cover_pause':
      case 'cover_skip':
      case 'cover_play':
        onCoverTransport();
      case 'keep':
        unawaited(controller.keepIntent(_id));
      case 'fill':
        unawaited(controller.fillNow(_id));
      case 'regenerate':
        unawaited(controller.regenerateSequence(_id));
      case 'delete':
        unawaited(controller.delete(_id));
      case 'edit_intent':
        controller.openEditIntent(_id);
      case 'edit_hours':
        controller.openEditHours(_id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final expanded = controller.isExpanded(_id);
    final theme = Theme.of(context);
    final coverSize = _coverStackSize;
    final menuItems = _actionItems();
    void onMenuSelected(String value) => _onMenuSelected(value);

    // Whole card toggles Sequence (catalog ExpansionTile row tap); cover ▶
    // keeps its own hit target. … / > sit in a fixed right rail so cover +
    // body layout is unaffected by overflow hit size; fold is centered in
    // the rail below the menu. Right-swipe = Play intent; SwipeActions lives
    // inside the Card so the panel (not the margin) picks up the tint.
    return Card(
      key: ValueKey(_id),
      margin: const EdgeInsets.all(2),
      clipBehavior: Clip.hardEdge,
      color: highlighted
          ? _intentExpandSurfaceColor(theme)
          : _intentCardSurfaceColor(theme),
      child: SwipeActions(
        right: SwipeAction(
          id: 'play_intent',
          icon: Icons.play_arrow,
          label: 'Play intent',
          color: SwipeActionColors.play,
          onCommit: onPlayIntent,
        ),
        child: InkWell(
          key: Key('intent-card-fold-$_id'),
          onTap: () => controller.setExpanded(_id, !expanded),
          child: Padding(
            padding: const EdgeInsets.all(8),
            // Row stretch (from grid IntrinsicHeight) + Spacers: slack stays
            // below hours, not between tags and hours.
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
                                  color: kCoverTransportDiscColor,
                                  shape: const CircleBorder(),
                                  child: Tooltip(
                                    message: switch (coverTransport) {
                                      IntentCoverTransport.pause => 'Pause',
                                      IntentCoverTransport.skip => 'Skip',
                                      IntentCoverTransport.play =>
                                        'Play intent',
                                    },
                                    child: Builder(
                                      builder: (discContext) => InkWell(
                                        key: Key(
                                          switch (coverTransport) {
                                            IntentCoverTransport.pause =>
                                              'intent-cover-pause-$_id',
                                            IntentCoverTransport.skip =>
                                              'intent-cover-skip-$_id',
                                            IntentCoverTransport.play =>
                                              'intent-cover-play-$_id',
                                          },
                                        ),
                                        customBorder: const CircleBorder(),
                                        onTap: onCoverTransport,
                                        onLongPress: () => unawaited(
                                          showActionMenu(
                                            context: discContext,
                                            items: menuItems,
                                            onSelected: onMenuSelected,
                                          ),
                                        ),
                                        child: SizedBox(
                                          width: kCoverTransportDisc,
                                          height: kCoverTransportDisc,
                                          child: Icon(
                                            switch (coverTransport) {
                                              IntentCoverTransport.pause =>
                                                Icons.pause,
                                              IntentCoverTransport.skip =>
                                                Icons.skip_next,
                                              IntentCoverTransport.play =>
                                                Icons.play_arrow,
                                            },
                                            color: kCoverTransportIconColor,
                                            size: kCoverTransportIcon,
                                          ),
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
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Tooltip(
                          message:
                              formatChancePercents(intent['distribution']),
                          child: SizedBox(
                            width: coverSize,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                formatChanceBlocks(intent['distribution']),
                                key: Key('intent-chances-$_id'),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                  height: 1,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                                maxLines: 1,
                                softWrap: false,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const Spacer(),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        intent['name'] as String? ?? '',
                        style: theme.textTheme.titleSmall,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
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
                          Text(
                            assignmentLabel(intent, dh),
                            style: theme.textTheme.bodySmall,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                      const Spacer(),
                    ],
                  ),
                ),
                SizedBox(
                  width: _OverflowMenu.columnWidth,
                  child: Column(
                    children: [
                      _OverflowMenu(
                        menuKey: Key('intent-menu-$_id'),
                        size: _OverflowMenu.intentSize,
                        iconSize: 16,
                        onSelected: onMenuSelected,
                        items: menuItems,
                      ),
                      Expanded(
                        child: Center(
                          child: Icon(
                            key: Key('intent-sequence-toggle-$_id'),
                            expanded
                                ? Icons.chevron_left
                                : Icons.chevron_right,
                            size: _foldGlyphSize,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Horizontal-dots control for the Intent card right rail.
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

  /// Square tap target (keeps the … glyph visually small via [iconSize]).
  final double size;
  final double iconSize;

  /// Right-rail width (… hit + fold column); main card body ignores this.
  static const double intentSize = 32;
  static const double columnWidth = intentSize;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: columnWidth,
      height: size,
      child: PopupMenuButton<String>(
        key: menuKey,
        padding: EdgeInsets.zero,
        splashRadius: size / 2,
        tooltip: 'Actions',
        onSelected: onSelected,
        itemBuilder: (_) => items,
        child: Center(
          child: Icon(Icons.more_horiz, size: iconSize),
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

  @override
  Widget build(BuildContext context) {
    final editingHours = controller.hoursEditors.contains(_id);
    final editingMeta = controller.metaEditors.contains(_id);
    final expanded = controller.isExpanded(_id);
    final entries =
        controller.sequenceEntries(_id) ?? const <Map<String, dynamic>>[];
    final visibleCount = entries.length > _maxVisibleSequenceEntries
        ? _maxVisibleSequenceEntries
        : entries.length;
    final overflow = entries.length - visibleCount;
    final theme = Theme.of(context);

    // Flat full-width block under the grid row — no Material/Card chrome.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (editingMeta)
          _IntentMetaEditor(
            intent: intent,
            controller: controller,
          ),
        if (editingHours)
          _HoursEditor(
            intent: intent,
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
                  _SequenceEntryRow(
                    intentId: _id,
                    index: i + 1,
                    entry: entries[i],
                    controller: controller,
                    core: core,
                    label: sequenceEntryLabel(entries[i]),
                    coverSize: _sequenceCoverSize,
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
          // End fold when unfolded (catalog artists match this).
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
    );
  }
}

/// One Shared-sequence row: left Drop, right Bring to front (+ ↑ cover).
class _SequenceEntryRow extends StatelessWidget {
  const _SequenceEntryRow({
    required this.intentId,
    required this.index,
    required this.entry,
    required this.controller,
    required this.core,
    required this.label,
    required this.coverSize,
  });

  final String intentId;
  final int index;
  final Map<String, dynamic> entry;
  final IntentsController controller;
  final DeviceCoreClient core;
  final String label;
  final double coverSize;

  String get _mixId => entry['mix_id'] as String;

  bool get _canBringToFront =>
      !controller.isLiveCurrentOnIntent(intentId, _mixId);

  @override
  Widget build(BuildContext context) {
    return SwipeActions(
      left: SwipeAction(
        id: 'drop',
        icon: Icons.remove_circle_outline,
        label: 'Drop from sequence',
        color: SwipeActionColors.drop,
        destructive: true,
        onCommit: () => unawaited(
          controller.dropFromSequence(intentId: intentId, mixId: _mixId),
        ),
      ),
      right: _canBringToFront
          ? SwipeAction(
              id: 'bring_front',
              icon: Icons.vertical_align_top,
              label: 'Bring to front',
              color: SwipeActionColors.queue,
              onCommit: () => unawaited(
                controller.bringToFront(intentId: intentId, mixId: _mixId),
              ),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Row(
          children: [
            _SequenceIndexDrop(
              index: index,
              onDrop: () => controller.dropFromSequence(
                intentId: intentId,
                mixId: _mixId,
              ),
            ),
            const SizedBox(width: 4),
            _SequenceCoverBringFront(
              core: core,
              mixId: _mixId,
              hasCover: entry['has_cover'] == true,
              size: coverSize,
              enabled: _canBringToFront,
              onBringToFront: () => unawaited(
                controller.bringToFront(intentId: intentId, mixId: _mixId),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Sequence cover with ↑ Bring to front overlay when allowed.
class _SequenceCoverBringFront extends StatelessWidget {
  const _SequenceCoverBringFront({
    required this.core,
    required this.mixId,
    required this.hasCover,
    required this.size,
    required this.enabled,
    required this.onBringToFront,
  });

  final DeviceCoreClient core;
  final String mixId;
  final bool hasCover;
  final double size;
  final bool enabled;
  final VoidCallback onBringToFront;

  @override
  Widget build(BuildContext context) {
    final thumb = CoverThumb(
      core: core,
      mixId: mixId,
      hasCover: hasCover,
      size: size,
    );
    if (!enabled) return thumb;
    // Compact ↑ on small sequence thumbs (no full transport disc).
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          thumb,
          Material(
            color: kCoverTransportDiscColor,
            child: InkWell(
              key: Key('intent-sequence-bring-front-$mixId'),
              onTap: onBringToFront,
              child: const Center(
                child: Icon(
                  Icons.vertical_align_top,
                  color: kCoverTransportIconColor,
                  size: 18,
                ),
              ),
            ),
          ),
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
            ? (_armed ? 'Confirm Drop from sequence' : 'Drop from sequence')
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
                style:
                    _showDrop ? Theme.of(context).textTheme.titleMedium : style,
                semanticsLabel: semantics,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _IntentMetaEditor extends StatefulWidget {
  const _IntentMetaEditor({
    required this.intent,
    required this.controller,
  });

  final Map<String, dynamic> intent;
  final IntentsController controller;

  @override
  State<_IntentMetaEditor> createState() => _IntentMetaEditorState();
}

class _IntentMetaEditorState extends State<_IntentMetaEditor> {
  late final TextEditingController _name;
  late List<String> _tags;
  late List<String> _artistIds;
  late Set<String> _platforms;
  late Map<String, int> _chances;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(
      text: (widget.intent['name'] as String?) ?? '',
    );
    final rawTags = normalizeIntentTags(widget.intent['tags'] as List?);
    _tags =
        rawTags.isEmpty ? <String>[untaggedTag] : List<String>.from(rawTags);
    _artistIds = [
      for (final e in (widget.intent['artist_ids'] as List? ?? const []))
        if (e != null && e.toString().isNotEmpty) e.toString(),
    ];
    final rawPlatforms = <String>{
      for (final e in (widget.intent['platforms'] as List? ?? const []))
        if (e != null && e.toString().trim().isNotEmpty) e.toString().trim(),
    };
    _platforms = rawPlatforms.isEmpty
        ? Set<String>.from(defaultIntentPlatforms)
        : {
            for (final p in defaultIntentPlatforms)
              if (rawPlatforms.contains(p)) p,
          };
    if (_platforms.isEmpty) {
      _platforms = Set<String>.from(defaultIntentPlatforms);
    }
    _chances = chancesFromDist(widget.intent['distribution']);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _addTag(String tag) async {
    final cleaned = normalizeTag(tag);
    if (cleaned.isEmpty) return;
    setState(() {
      _tags = [
        for (final t in _tags)
          if (t != untaggedTag) t,
      ];
      if (!_tags.contains(cleaned)) _tags.add(cleaned);
    });
  }

  Future<void> _removeTag(String tag) async {
    final cleaned = normalizeTag(tag);
    setState(() {
      _tags = [
        for (final t in _tags)
          if (t != cleaned) t
      ];
      if (_tags.isEmpty) _tags = [untaggedTag];
    });
  }

  Future<void> _addArtist(String artistId) async {
    if (artistId.isEmpty || _artistIds.contains(artistId)) return;
    setState(() => _artistIds = [..._artistIds, artistId]);
  }

  Future<void> _removeArtist(String artistId) async {
    setState(() {
      _artistIds = [
        for (final id in _artistIds)
          if (id != artistId) id
      ];
    });
  }

  void _togglePlatform(String platform) {
    setState(() {
      if (_platforms.contains(platform)) {
        if (_platforms.length <= 1) return;
        _platforms = {..._platforms}..remove(platform);
      } else {
        _platforms = {..._platforms, platform};
      }
    });
  }

  void _setChance(String id, int pct) {
    setState(() {
      final next = Map<String, int>.from(_chances)..[id] = pct;
      _chances = rebalanceChanceMap(next, id);
    });
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Name is required')));
      return;
    }
    if (_platforms.isEmpty) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Keep at least one source active')),
        );
      return;
    }
    if (sumChances(_chances) != 100) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Rating chances must sum to 100% (got ${sumChances(_chances)})',
            ),
          ),
        );
      return;
    }
    final tags = normalizeIntentTags(_tags);
    await widget.controller.saveIntentMeta(
      intentId: widget.intent['id'] as String,
      name: name,
      tags: tags,
      artistIds: _artistIds,
      platforms: [
        for (final p in defaultIntentPlatforms)
          if (_platforms.contains(p)) p,
      ],
      distribution: chancesToDistribution(_chances),
    );
  }

  @override
  Widget build(BuildContext context) {
    final intentId = widget.intent['id'] as String;
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: Key('intent-meta-name-$intentId'),
            controller: _name,
            decoration: const InputDecoration(
              labelText: 'Name',
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          Text('Tags', style: theme.textTheme.labelMedium),
          const SizedBox(height: 4),
          TagEditor(
            key: Key('intent-meta-tags-$intentId'),
            tags: _tags,
            onAdd: _addTag,
            onRemove: _removeTag,
            suggestTags: widget.controller.suggestTags,
            editorSection: ShellSection.intents,
          ),
          const SizedBox(height: 8),
          Text('Artists', style: theme.textTheme.labelMedium),
          const SizedBox(height: 4),
          _ArtistFilterEditor(
            key: Key('intent-meta-artists-$intentId'),
            artistIds: _artistIds,
            artistName: widget.controller.artistName,
            artists: widget.controller.artists,
            onAdd: _addArtist,
            onRemove: _removeArtist,
          ),
          const SizedBox(height: 8),
          Text('Sources', style: theme.textTheme.labelMedium),
          const SizedBox(height: 4),
          Wrap(
            key: Key('intent-meta-platforms-$intentId'),
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final platform in defaultIntentPlatforms)
                _PlatformToggle(
                  platform: platform,
                  active: _platforms.contains(platform),
                  onPressed: () => _togglePlatform(platform),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text('Chances', style: theme.textTheme.labelMedium),
          const SizedBox(height: 4),
          Wrap(
            key: Key('intent-meta-chances-$intentId'),
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final id in chanceIds)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      chanceLabels[id]!,
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(width: 4),
                    DropdownButton<int>(
                      value: _chances[id] ?? 0,
                      isDense: true,
                      items: [
                        for (var pct = 0; pct <= 100; pct += 10)
                          DropdownMenuItem(
                            value: pct,
                            child: Text('$pct'),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) _setChance(id, v);
                      },
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              TextButton(
                key: Key('intent-meta-save-$intentId'),
                onPressed: _save,
                child: const Text('Save'),
              ),
              TextButton(
                key: Key('intent-meta-cancel-$intentId'),
                onPressed: () => widget.controller.cancelIntentEditor(intentId),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PlatformToggle extends StatelessWidget {
  const _PlatformToggle({
    required this.platform,
    required this.active,
    required this.onPressed,
  });

  final String platform;
  final bool active;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = platformLabels[platform] ?? platform;
    return Tooltip(
      message: label,
      child: Material(
        color: active
            ? scheme.secondaryContainer
            : scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(
            color: active ? scheme.outline : scheme.outlineVariant,
          ),
        ),
        child: InkWell(
          key: Key('intent-meta-platform-$platform'),
          onTap: onPressed,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Opacity(
              opacity: active ? 1 : 0.45,
              child: PlatformSymbol(platform: platform, size: 16),
            ),
          ),
        ),
      ),
    );
  }
}

class _ArtistFilterEditor extends StatelessWidget {
  const _ArtistFilterEditor({
    super.key,
    required this.artistIds,
    required this.artistName,
    required this.artists,
    required this.onAdd,
    required this.onRemove,
  });

  final List<String> artistIds;
  final String Function(String artistId) artistName;
  final List<Map<String, String>> artists;
  final Future<void> Function(String artistId) onAdd;
  final Future<void> Function(String artistId) onRemove;

  Future<void> _openPicker(BuildContext context) async {
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => ArtistPickerDialog(
        owned: artistIds.toSet(),
        artists: artists,
      ),
    );
    if (chosen == null) return;
    await onAdd(chosen);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final id in artistIds)
          InputChip(
            key: Key('intent-meta-artist-$id'),
            label: Text(artistName(id)),
            onDeleted: () => unawaited(onRemove(id)),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        Tooltip(
          message: 'Add artist',
          child: Material(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
            shape:
                StadiumBorder(side: BorderSide(color: scheme.outlineVariant)),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: () => unawaited(_openPicker(context)),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                child: Icon(Icons.add, size: 11),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _HoursDraftRow {
  _HoursDraftRow({
    required this.deviceId,
    required this.hours,
    required this.expires,
  });

  String? deviceId;
  final TextEditingController hours;
  final TextEditingController expires;

  void dispose() {
    hours.dispose();
    expires.dispose();
  }
}

class _HoursEditor extends StatefulWidget {
  const _HoursEditor({
    required this.intent,
    required this.controller,
    required this.localDeviceId,
  });

  final Map<String, dynamic> intent;
  final IntentsController controller;
  final String? localDeviceId;

  @override
  State<_HoursEditor> createState() => _IntentHoursEditorState();
}

class _IntentHoursEditorState extends State<_HoursEditor> {
  late final List<_HoursDraftRow> _rows;

  @override
  void initState() {
    super.initState();
    _rows = [];
    final raw = widget.intent['device_hours'];
    if (raw is List) {
      for (final e in raw) {
        if (e is! Map) continue;
        final deviceId = e['device_id'];
        if (deviceId is! String || deviceId.isEmpty) continue;
        final budget = e['budget_seconds'];
        final budgetSeconds = budget is int
            ? budget
            : budget is num
                ? budget.toInt()
                : 3600;
        _rows.add(
          _HoursDraftRow(
            deviceId: deviceId,
            hours: TextEditingController(
              text: _hoursFromSeconds(budgetSeconds),
            ),
            expires: TextEditingController(
              text: _expiresInHours(e['expires_at'] as String?),
            ),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    for (final row in _rows) {
      row.dispose();
    }
    super.dispose();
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

  String _defaultHoursFor(String? deviceId) =>
      deviceId != null && deviceId == widget.localDeviceId ? '8' : '2';

  List<Map<String, dynamic>> get _devices => widget.controller.devices
      .where((d) => d['id'] is String && (d['id'] as String).isNotEmpty)
      .toList();

  Set<String> _chosenDeviceIds({int? exceptIndex}) {
    final chosen = <String>{};
    for (var i = 0; i < _rows.length; i++) {
      if (exceptIndex != null && i == exceptIndex) continue;
      final id = _rows[i].deviceId;
      if (id != null && id.isNotEmpty) chosen.add(id);
    }
    return chosen;
  }

  List<Map<String, dynamic>> _deviceChoices(int rowIndex) {
    final taken = _chosenDeviceIds(exceptIndex: rowIndex);
    return [
      for (final d in _devices)
        if (!taken.contains(d['id'] as String)) d,
    ];
  }

  bool get _canAddRow {
    final taken = _chosenDeviceIds();
    return _devices.any((d) => !taken.contains(d['id'] as String));
  }

  void _addRow() {
    final taken = _chosenDeviceIds();
    final available = [
      for (final d in _devices)
        if (!taken.contains(d['id'] as String)) d,
    ];
    if (available.isEmpty) return;
    final deviceId = available.first['id'] as String;
    setState(() {
      _rows.add(
        _HoursDraftRow(
          deviceId: deviceId,
          hours: TextEditingController(text: _defaultHoursFor(deviceId)),
          expires: TextEditingController(),
        ),
      );
    });
  }

  void _removeRow(int index) {
    setState(() {
      _rows.removeAt(index).dispose();
    });
  }

  Future<void> _save() async {
    final payload = <Map<String, dynamic>>[];
    for (var i = 0; i < _rows.length; i++) {
      final row = _rows[i];
      final deviceId = row.deviceId;
      if (deviceId == null || deviceId.isEmpty) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text('Each row needs a device')),
          );
        return;
      }
      final hours = double.tryParse(row.hours.text.trim());
      if (hours == null || hours <= 0) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text('Hours must be greater than 0')),
          );
        return;
      }
      final expiresRaw = row.expires.text.trim();
      String? expiresAt;
      if (expiresRaw.isNotEmpty) {
        final until = double.tryParse(expiresRaw);
        if (until == null || until < 0) {
          ScaffoldMessenger.maybeOf(context)
            ?..hideCurrentSnackBar()
            ..showSnackBar(
              const SnackBar(
                content:
                    Text('Expires in must be a non-negative number of hours'),
              ),
            );
          return;
        }
        if (until > 0) {
          expiresAt = DateTime.now()
              .toUtc()
              .add(Duration(milliseconds: (until * 3600 * 1000).round()))
              .toIso8601String();
        }
      }
      payload.add({
        'deviceId': deviceId,
        'budgetSeconds': (hours * 3600).round(),
        if (expiresAt != null) 'expiresAt': expiresAt,
      });
    }
    await widget.controller.saveHoursAssignment(
      intentId: widget.intent['id'] as String,
      rows: payload,
    );
  }

  String _deviceLabel(Map<String, dynamic> d) {
    final name = d['name'] as String?;
    if (name != null && name.isNotEmpty) return name;
    return d['id'] as String;
  }

  @override
  Widget build(BuildContext context) {
    final intentId = widget.intent['id'] as String;

    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < _rows.length; i++) ...[
            if (i > 0) const SizedBox(height: 4),
            _buildRow(i),
          ],
          Align(
            alignment: Alignment.centerRight,
            child: IconButton(
              key: Key('intent-hours-add-$intentId'),
              tooltip: 'Add device hours',
              onPressed: _canAddRow ? _addRow : null,
              icon: const Icon(Icons.add),
            ),
          ),
          Row(
            children: [
              TextButton(
                key: Key('intent-hours-save-$intentId'),
                onPressed: _save,
                child: const Text('Save'),
              ),
              TextButton(
                key: Key('intent-hours-cancel-$intentId'),
                onPressed: () => widget.controller.cancelHoursEditor(intentId),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRow(int index) {
    final row = _rows[index];
    final choices = _deviceChoices(index);
    // Keep the current device in items even if somehow missing from catalog.
    final current = row.deviceId;
    final items = <Map<String, dynamic>>[
      for (final d in choices) d,
    ];
    if (current != null &&
        current.isNotEmpty &&
        !items.any((d) => d['id'] == current)) {
      items.insert(0, {
        'id': current,
        'name': widget.controller.deviceName(current),
      });
    }
    // Never pass a value that is not in `items` (Flutter asserts and breaks paint).
    final dropdownValue = items.any((d) => d['id'] == current) ? current : null;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          flex: 3,
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              isExpanded: true,
              value: dropdownValue,
              hint: const Text('Device'),
              items: [
                for (final d in items)
                  DropdownMenuItem(
                    value: d['id'] as String,
                    child: Text(
                      _deviceLabel(d),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (v) {
                setState(() {
                  row.deviceId = v;
                  if (row.hours.text.trim().isEmpty && v != null) {
                    row.hours.text = _defaultHoursFor(v);
                  }
                });
              },
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 56,
          child: TextField(
            controller: row.hours,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'HH',
              isDense: true,
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 56,
          child: TextField(
            controller: row.expires,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'EE',
              isDense: true,
              hintText: 'opt',
            ),
          ),
        ),
        IconButton(
          key: Key(
            'intent-hours-remove-${widget.intent['id']}-$index',
          ),
          tooltip: 'Remove row',
          onPressed: () => _removeRow(index),
          icon: const Icon(Icons.delete_outline),
        ),
      ],
    );
  }
}
