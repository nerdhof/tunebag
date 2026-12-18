import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../cache/tunebag_online_coordinator.dart';
import '../device_core/device_core_client.dart';
import '../device_core/device_core_peers_cache.dart';
import '../shared/focus_toolbar.dart';
import '../shell_scaffold.dart' show kShellWideBreakpoint;
import '../view_hub/shell_core_session.dart';
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'peers_controller.dart';

class PeersPage extends StatefulWidget {
  const PeersPage({
    super.key,
    required this.core,
    this.hub,
    this.syncTransfer,
    this.coreSession,
    this.deviceName,
  });

  final DeviceCoreClient core;

  /// Test override; in the app tree the hub comes from [ShellViewHubScope].
  final ShellViewHub? hub;

  /// Android peer-online FGS sync notif bracket (ticket 13); tests omit.
  final TunebagOnlineCoordinator? syncTransfer;

  /// When set, rename can stop/relocate bag/restart core (ADR-0013 path).
  final ShellCoreSession? coreSession;

  /// Launch bag / display name used for folder relocate after rename.
  final String? deviceName;

  @override
  State<PeersPage> createState() => _PeersPageState();
}

class _PeersPageState extends State<PeersPage> {
  PeersController? _controller;
  final _pinController = TextEditingController();
  final _urlController = TextEditingController();
  String? _locatorPeerId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller != null) {
      return;
    }
    _controller = PeersController(
      core: widget.core,
      hub: widget.hub ?? ShellViewHubScope.of(context),
      syncTransfer: widget.syncTransfer ?? TunebagOnlineScope.maybeOf(context),
      coreSession: widget.coreSession,
      deviceName: widget.deviceName,
    );
  }

  @override
  void dispose() {
    _controller?.dispose();
    _pinController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => _body(context, controller),
    );
  }

  Widget _body(BuildContext context, PeersController c) {
    final busy = c.busy;
    final peers = c.peers;
    final candidates = c.candidates;
    final session = c.session;
    final active = session?['active'] == true;
    final state = session?['state'] as String?;
    final pin = session?['pin'] as String?;
    final offer = asCoreJson(session?['offer']);
    final wide =
        MediaQuery.sizeOf(context).width >= kShellWideBreakpoint;
    final toolbar = FocusToolbar(
      filters: const SizedBox.shrink(),
      actions: FilledButton.tonal(
        key: const Key('peers-sync-catalog'),
        style: FocusToolbar.tonalActionStyleOf(context),
        onPressed: busy
            ? null
            : () async {
                await c.syncCatalog();
                if (context.mounted && c.error == null) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(c.lastSyncSummary ?? 'Catalog synced'),
                    ),
                  );
                }
              },
        child: const Text('Sync catalog with peers'),
      ),
    );
    final list = Expanded(
      child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (c.error != null)
                Text(c.error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              Row(
                children: [
                  FilledButton(
                    onPressed: busy ? null : c.startPairing,
                    child: const Text('Offer to pair'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    onPressed: busy ? null : c.refreshDiscovery,
                    child: const Text('Refresh LAN'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text('This device',
                  style: Theme.of(context).textTheme.titleMedium),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(c.localDeviceName),
          subtitle: Text(
            c.canRenameLocalDevice
                ? 'Display name shared with peers'
                : 'TUNEBAG_DEVICE_NAME overrides rename',
          ),
          trailing: c.canRenameLocalDevice
              ? IconButton(
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: busy ? null : () => _promptRename(context, c),
                )
              : null,
        ),
        const SizedBox(height: 8),
        Text('Trusted peers (${peers.length})',
            style: Theme.of(context).textTheme.titleMedium),
        ...peers.map(
          (peer) {
            final id = peer['id'] as String? ?? '';
            final locator = peer['locator'] as String? ?? '';
            final status = peer['status'] as String? ?? 'no_locator';
            final statusLabel = switch (status) {
              'online' => 'Online',
              'offline' => 'Offline',
              _ => 'No locator',
            };
            final lines = <String>[
              statusLabel,
              if (locator.isNotEmpty) locator,
              id,
            ];
            return ListTile(
              selected: _locatorPeerId == id,
              leading: _PeerStatusDot(status: status),
              title: Text(peer['name'] as String? ?? 'Peer'),
              subtitle: Text(lines.join('\n')),
              onTap: () {
                setState(() {
                  _locatorPeerId = id.isEmpty ? null : id;
                  _urlController.text = locator;
                });
              },
              trailing: IconButton(
                icon: const Icon(Icons.link_off),
                onPressed: busy ? null : () => c.unpair(id),
              ),
            );
          },
        ),
        const Divider(),
        Text('Pair', style: Theme.of(context).textTheme.titleMedium),
        if (active && pin != null) ...[
          SelectableText('PIN: $pin'),
          if (offer != null) ...[
            if (offer['url'] is String && (offer['url'] as String).isNotEmpty) ...[
              const SizedBox(height: 8),
              SelectableText(
                'Locator: ${offer['url']}',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
            const SizedBox(height: 8),
            QrImageView(
              data: jsonEncode(offer),
              size: 180,
            ),
          ],
        ],
        if (state == 'pending_confirm') ...[
          SelectableText('Confirm SAS: ${session?['sas']}'),
          FilledButton(
            onPressed: busy ? null : c.confirm,
            child: const Text('Confirm pairing'),
          ),
        ],
        TextField(
          controller: _urlController,
          decoration: const InputDecoration(
            labelText: 'Peer locator (https://…)',
            helperText: 'Tap a peer above to edit its locator',
          ),
        ),
        if (_locatorPeerId != null)
          FilledButton.tonal(
            onPressed: busy
                ? null
                : () => c.rememberPeerLocator(
                      deviceId: _locatorPeerId!,
                      url: _urlController.text.trim(),
                    ),
            child: const Text('Save locator'),
          ),
        TextField(
          controller: _pinController,
          decoration: const InputDecoration(labelText: 'PIN'),
        ),
        FilledButton(
          onPressed: busy
              ? null
              : () => c.join(
                    pin: _pinController.text.trim(),
                    peerUrl: _urlController.text.trim().isEmpty
                        ? null
                        : _urlController.text.trim(),
                  ),
          child: const Text('Join session'),
        ),
              if (candidates.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text('LAN candidates',
                    style: Theme.of(context).textTheme.titleSmall),
                ...candidates.map(
                  (cand) => ListTile(
                    title: Text(cand['name'] as String? ?? 'Device'),
                    subtitle: Text(cand['locator'] as String? ?? ''),
                    onTap: () {
                      final locator = cand['locator'] as String?;
                      if (locator != null) {
                        _urlController.text = locator;
                        HapticFeedback.selectionClick();
                      }
                    },
                  ),
                ),
              ],
            ],
          ),
    );
    // Wide: toolbar above; narrow: below (above Player / bottom nav).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: wide ? [toolbar, list] : [list, toolbar],
    );
  }

  Future<void> _promptRename(BuildContext context, PeersController c) async {
    final controller = TextEditingController(text: c.localDeviceName);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename this device'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Display name',
            helperText: 'Peers see this label; id and keys stay the same',
          ),
          onSubmitted: (value) => Navigator.of(ctx).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Rename'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || !context.mounted) {
      return;
    }
    await c.renameLocalDevice(name);
    if (context.mounted && c.error == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Renamed to ${c.localDeviceName}')),
      );
    }
  }
}

/// Color-coded reachability dot for a trusted Peer row.
class _PeerStatusDot extends StatelessWidget {
  const _PeerStatusDot({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (status) {
      'online' => Colors.green.shade600,
      'offline' => scheme.outline,
      _ => Colors.amber.shade700,
    };
    return Tooltip(
      message: switch (status) {
        'online' => 'Online',
        'offline' => 'Offline',
        _ => 'No locator',
      },
      child: Icon(Icons.circle, size: 12, color: color),
    );
  }
}
