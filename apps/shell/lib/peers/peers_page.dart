import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../device_core/device_core_client.dart';
import '../device_core/device_core_peers_cache.dart';
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'peers_controller.dart';

class PeersPage extends StatefulWidget {
  const PeersPage({super.key, required this.core, this.hub});

  final DeviceCoreClient core;

  /// Test override; in the app tree the hub comes from [ShellViewHubScope].
  final ShellViewHub? hub;

  @override
  State<PeersPage> createState() => _PeersPageState();
}

class _PeersPageState extends State<PeersPage> {
  late final PeersController _controller = PeersController(
      core: widget.core, hub: widget.hub ?? ShellViewHubScope.of(context));
  final _pinController = TextEditingController();
  final _urlController = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    _pinController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => _body(context),
    );
  }

  Widget _body(BuildContext context) {
    final c = _controller;
    final busy = c.busy;
    final peers = c.peers;
    final candidates = c.candidates;
    final session = c.session;
    final active = session?['active'] == true;
    final state = session?['state'] as String?;
    final pin = session?['pin'] as String?;
    final offer = asCoreJson(session?['offer']);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (c.error != null)
          Text(c.error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
        Row(
          children: [
            FilledButton(
              onPressed: busy ? null : c.startPairing,
              child: const Text('Offer to pair'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text('Trusted peers (${peers.length})',
            style: Theme.of(context).textTheme.titleMedium),
        ...peers.map(
          (peer) => ListTile(
            title: Text(peer['name'] as String? ?? 'Peer'),
            subtitle: Text(peer['id'] as String? ?? ''),
            trailing: IconButton(
              icon: const Icon(Icons.link_off),
              onPressed: busy ? null : () => c.unpair(peer['id'] as String),
            ),
          ),
        ),
        const Divider(),
        Text('Pair', style: Theme.of(context).textTheme.titleMedium),
        if (active && pin != null) ...[
          SelectableText('PIN: $pin'),
          if (offer != null) ...[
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
          decoration:
              const InputDecoration(labelText: 'Peer locator (https://…)'),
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
          Text('LAN candidates', style: Theme.of(context).textTheme.titleSmall),
          ...candidates.map(
            (c) => ListTile(
              title: Text(c['name'] as String? ?? 'Device'),
              subtitle: Text(c['locator'] as String? ?? ''),
              onTap: () {
                final locator = c['locator'] as String?;
                if (locator != null) {
                  _urlController.text = locator;
                  HapticFeedback.selectionClick();
                }
              },
            ),
          ),
        ],
        const SizedBox(height: 12),
        FilledButton.tonal(
          onPressed: busy
              ? null
              : () async {
                  await c.syncCatalog();
                  if (context.mounted && c.error == null) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Catalog sync started')),
                    );
                  }
                },
          child: const Text('Sync catalog with peers'),
        ),
      ],
    );
  }
}
