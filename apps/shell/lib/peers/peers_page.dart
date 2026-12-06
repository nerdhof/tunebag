import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../device_core/device_core_peers_cache.dart';

class PeersPage extends StatefulWidget {
  const PeersPage({super.key, required this.core});

  final DevicePeersCacheApi core;

  @override
  State<PeersPage> createState() => _PeersPageState();
}

class _PeersPageState extends State<PeersPage> {
  CoreJson? _snapshot;
  CoreJson? _session;
  String? _error;
  final _pinController = TextEditingController();
  final _urlController = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _pinController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _reload() async {
    await _run(() async {
      final snap = await widget.core.peersSnapshot();
      final session = await widget.core.pairingSessionStatus(includePin: true);
      setState(() {
        _snapshot = snap;
        _session = session;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final peers = (_snapshot?['peers'] as List?)?.cast<CoreJson>() ?? [];
    final candidates =
        (_snapshot?['candidates'] as List?)?.cast<CoreJson>() ?? [];
    final session = _session;
    final active = session?['active'] == true;
    final state = session?['state'] as String?;
    final pin = session?['pin'] as String?;
    final offer = session?['offer'];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_error != null)
          Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        Row(
          children: [
            FilledButton(
              onPressed: _busy ? null : _reload,
              child: const Text('Refresh'),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                        final started = await widget.core.startPairingSession();
                        setState(() => _session = started);
                        await _reload();
                      }),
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
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                        await widget.core.unpair(peer['id'] as String);
                        await _reload();
                      }),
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
            onPressed: _busy
                ? null
                : () => _run(() async {
                      final result = await widget.core.confirmPairingSession();
                      if (result['waiting'] == true) {
                        await Future<void>.delayed(const Duration(seconds: 1));
                        await widget.core.refreshPairingSessionTrust();
                      }
                      await _reload();
                    }),
            child: const Text('Confirm pairing'),
          ),
        ],
        TextField(
          controller: _urlController,
          decoration: const InputDecoration(labelText: 'Peer locator (https://…)'),
        ),
        TextField(
          controller: _pinController,
          decoration: const InputDecoration(labelText: 'PIN'),
        ),
        FilledButton(
          onPressed: _busy
              ? null
              : () => _run(() async {
                    await widget.core.joinPairingSession(
                      pin: _pinController.text.trim(),
                      peerUrl: _urlController.text.trim().isEmpty
                          ? null
                          : _urlController.text.trim(),
                    );
                    await _reload();
                  }),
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
          onPressed: _busy
              ? null
              : () => _run(() async {
                    await widget.core.syncCatalog();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Catalog sync started')),
                      );
                    }
                  }),
          child: const Text('Sync catalog with peers'),
        ),
      ],
    );
  }
}