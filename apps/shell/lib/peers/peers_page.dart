import 'dart:convert';
import 'dart:io' show Platform;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../peer_online/peer_online.dart';
import '../device_core/device_core_client.dart';
import '../device_core/device_core_peers_cache.dart';
import '../device_library_prefs.dart';
import '../device_music_dir.dart';
import '../shared/focus_toolbar.dart';
import '../shell_scaffold.dart' show kShellWideBreakpoint;
import '../view_hub/shell_core_session.dart';
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'pair_offer.dart';
import 'pair_scan_page.dart';
import 'pair_scan_support.dart';
import 'peers_controller.dart';

enum _MusicDirChoice { defaultBag, sharedMedia }

/// Blocking indeterminate chrome while Cache relocates audio into a new root.
///
/// Core `setMusicDir` moves files synchronously with no progress events.
Future<T> runPeersMusicDirMigrate<T>(
  BuildContext context,
  Future<T> Function() action,
) async {
  final nav = Navigator.of(context, rootNavigator: true);
  // Do not await: the future completes when the route is popped below.
  final dialog = showDialog<void>(
    context: context,
    barrierDismissible: false,
    useRootNavigator: true,
    builder: (ctx) => PopScope(
      canPop: false,
      child: Center(
        child: Card(
          key: const Key('peers-music-migrate-overlay'),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                Text(
                  'Moving music…',
                  style: Theme.of(ctx).textTheme.titleMedium,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  try {
    return await action();
  } finally {
    if (nav.canPop()) {
      nav.pop();
    }
    await dialog;
  }
}

class PeersPage extends StatefulWidget {
  const PeersPage({
    super.key,
    required this.core,
    this.hub,
    this.peerOnline,
    this.coreSession,
    this.deviceName,
  });

  final DeviceCoreClient core;

  /// Test override; in the app tree the hub comes from [ShellViewHubScope].
  final ShellViewHub? hub;

  /// Android peer-online FGS sync notif bracket (ticket 13); tests omit.
  final PeerOnline? peerOnline;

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
  void initState() {
    super.initState();
    // Keep the LAN dropdown selection in sync when the locator field changes.
    _urlController.addListener(() {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller != null) {
      return;
    }
    _controller = PeersController(
      core: widget.core,
      hub: widget.hub ?? ShellViewHubScope.of(context),
      peerOnline: widget.peerOnline ?? PeerOnlineScope.maybeOf(context),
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
              Text('This device',
                  style: Theme.of(context).textTheme.titleMedium),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(c.localDeviceName),
                subtitle: Text(
                  [
                    c.canRenameLocalDevice
                        ? 'Display name shared with peers'
                        : 'TUNEBAG_DEVICE_NAME overrides rename',
                    if (c.localDeviceSeq != null)
                      'Event log seq: ${c.localDeviceSeq}',
                  ].join('\n'),
                ),
                trailing: c.canRenameLocalDevice
                    ? IconButton(
                        icon: const Icon(Icons.edit_outlined),
                        onPressed:
                            busy ? null : () => _promptRename(context, c),
                      )
                    : null,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Music folder'),
                subtitle: Text(
                  c.musicDir.isEmpty ? 'Default (bag/music)' : c.musicDir,
                ),
                trailing: IconButton(
                  key: const Key('peers-pick-music-dir'),
                  icon: const Icon(Icons.folder_outlined),
                  onPressed: busy ? null : () => _pickMusicDir(context, c),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Origin cookies'),
                subtitle: Text(c.cookiesSummary),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_supportsBrowserCookies)
                      IconButton(
                        key: const Key('peers-pick-cookies-browser'),
                        tooltip: 'From browser',
                        icon: const Icon(Icons.language_outlined),
                        onPressed: busy
                            ? null
                            : () => _pickCookiesBrowser(context, c),
                      ),
                    IconButton(
                      key: const Key('peers-pick-cookies-file'),
                      tooltip: 'Cookie file',
                      icon: const Icon(Icons.upload_file_outlined),
                      onPressed:
                          busy ? null : () => _pickCookiesFile(context, c),
                    ),
                    if (c.cookiesFile != null || c.cookiesFromBrowser != null)
                      IconButton(
                        key: const Key('peers-clear-cookies'),
                        tooltip: 'Clear',
                        icon: const Icon(Icons.clear),
                        onPressed: busy
                            ? null
                            : () async {
                                await c.clearCookies();
                                if (context.mounted && c.error == null) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('Cookies cleared'),
                                    ),
                                  );
                                }
                              },
                      ),
                  ],
                ),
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
                  final receivedSeq = peer['receivedSeq'];
                  final tipSeq = peer['tipSeq'];
                  final seqLine = receivedSeq is num
                      ? (tipSeq is num
                          ? 'Seq received $receivedSeq / tip $tipSeq'
                          : 'Seq received $receivedSeq')
                      : null;
                  final lines = <String>[
                    statusLabel,
                    if (seqLine != null) seqLine,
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
              const SizedBox(height: 12),
              Row(
                children: [
                  FilledButton(
                    onPressed: busy ? null : c.startPairing,
                    child: const Text('Offer to pair'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    onPressed: (busy || c.discovering)
                        ? null
                        : c.refreshDiscovery,
                    child: Text(
                      c.discovering ? 'Scanning LAN…' : 'Refresh LAN',
                    ),
                  ),
                ],
              ),
              const Divider(),
              Text('Pair', style: Theme.of(context).textTheme.titleMedium),
              if (active && pin != null) ...[
                SelectableText('PIN: $pin'),
                if (offer != null) ...[
                  if (offer['url'] is String &&
                      (offer['url'] as String).isNotEmpty) ...[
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
              DropdownButtonFormField<String>(
                key: const Key('peers-lan-join-dropdown'),
                value: _selectedLanLocator(candidates),
                decoration: const InputDecoration(
                  labelText: 'LAN peer',
                  helperText: 'Discovered devices to join',
                ),
                hint: Text(
                  candidates.isEmpty ? 'No LAN peers — Refresh LAN' : 'Select',
                ),
                items: [
                  for (final cand in candidates)
                    if ((cand['locator'] as String?)?.isNotEmpty == true)
                      DropdownMenuItem(
                        value: cand['locator'] as String,
                        child: Text(
                          _lanPeerLabel(cand),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                ],
                onChanged: candidates.isEmpty
                    ? null
                    : (locator) {
                        if (locator == null) {
                          return;
                        }
                        setState(() {
                          _locatorPeerId = null;
                          _urlController.text = locator;
                        });
                        HapticFeedback.selectionClick();
                      },
              ),
              TextField(
                controller: _urlController,
                decoration: const InputDecoration(
                  labelText: 'Peer locator (https://…)',
                  helperText: 'Paste, pick LAN peer, or tap a trusted peer',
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
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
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
                  ),
                  if (supportsPairQrScan) ...[
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      key: const Key('peers-scan-qr'),
                      onPressed:
                          busy ? null : () => _scanPairQr(context, c),
                      child: const Text('Scan QR'),
                    ),
                  ],
                ],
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

  Future<void> _scanPairQr(BuildContext context, PeersController c) async {
    final offer = await Navigator.of(context).push<EphemeralPairOffer>(
      MaterialPageRoute(builder: (_) => const PairScanPage()),
    );
    if (offer == null || !context.mounted) {
      return;
    }
    setState(() {
      _locatorPeerId = null;
      _urlController.text = offer.url;
      _pinController.text = offer.pin;
    });
    await c.join(
      pin: offer.pin,
      peerUrl: offer.url,
      sessionId: offer.sessionId,
    );
    if (context.mounted && c.error == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Joined pairing session')),
      );
    }
  }

  bool get _supportsBrowserCookies {
    if (kIsWeb) {
      return false;
    }
    return Platform.isMacOS ||
        Platform.isLinux ||
        Platform.isWindows;
  }

  /// Locator currently in the join field, if it matches a LAN candidate.
  String? _selectedLanLocator(List<CoreJson> candidates) {
    final url = _urlController.text.trim();
    if (url.isEmpty) {
      return null;
    }
    for (final cand in candidates) {
      if (cand['locator'] == url) {
        return url;
      }
    }
    return null;
  }

  String _lanPeerLabel(CoreJson cand) {
    final name = (cand['name'] as String?)?.trim();
    final locator = cand['locator'] as String? ?? '';
    if (name != null && name.isNotEmpty) {
      return name;
    }
    return locator.isEmpty ? 'Device' : locator;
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

  Future<void> _pickMusicDir(BuildContext context, PeersController c) async {
    // Mobile SAF / security-scoped picks are not POSIX-writable for Rust Cache.
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      await _pickMusicDirMobile(context, c);
      return;
    }
    final path = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'Choose music folder',
    );
    if (path == null || !context.mounted) {
      return;
    }
    await runPeersMusicDirMigrate(context, () => c.setMusicDir(path));
    if (context.mounted && c.error == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Music folder: ${c.musicDir}')),
      );
    } else if (context.mounted && c.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(c.error!)),
      );
    }
  }

  Future<void> _pickMusicDirMobile(
    BuildContext context,
    PeersController c,
  ) async {
    final android = !kIsWeb && Platform.isAndroid;
    final choice = await showDialog<_MusicDirChoice>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Music folder'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(_MusicDirChoice.defaultBag),
            child: const Text('Default (bag/music)'),
          ),
          if (android)
            SimpleDialogOption(
              onPressed: () =>
                  Navigator.of(ctx).pop(_MusicDirChoice.sharedMedia),
              child: const Text('Shared app media'),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (choice == null || !context.mounted) {
      return;
    }
    switch (choice) {
      case _MusicDirChoice.defaultBag:
        await runPeersMusicDirMigrate(
          context,
          c.clearMusicDirToDefault,
        );
      case _MusicDirChoice.sharedMedia:
        try {
          final path = await resolveAndroidSharedMediaMusicDir();
          if (!context.mounted) {
            return;
          }
          await runPeersMusicDirMigrate(
            context,
            () => c.setMusicDir(path),
          );
        } on PlatformException catch (e) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(e.message ?? e.toString())),
            );
          }
          return;
        } catch (e) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(e.toString())),
            );
          }
          return;
        }
    }
    if (context.mounted && c.error == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Music folder: ${c.musicDir}')),
      );
    } else if (context.mounted && c.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(c.error!)),
      );
    }
  }

  Future<void> _pickCookiesFile(BuildContext context, PeersController c) async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: 'Choose Netscape cookie file',
      type: FileType.any,
      allowMultiple: false,
    );
    final path = result?.files.single.path;
    if (path == null || !context.mounted) {
      return;
    }
    await c.setCookiesFile(path);
    if (context.mounted && c.error == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cookie file set')),
      );
    }
  }

  Future<void> _pickCookiesBrowser(
    BuildContext context,
    PeersController c,
  ) async {
    final browser = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Cookies from browser'),
        children: [
          for (final choice in kBrowserCookieChoices)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(choice),
              child: Text(choice),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (browser == null || !context.mounted) {
      return;
    }
    await c.setCookiesFromBrowser(browser);
    if (context.mounted && c.error == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Cookies from $browser')),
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
