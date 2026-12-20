import 'dart:async';

import 'package:flutter/material.dart';

import 'shell_view_hub.dart';

/// Surfaces [ShellViewHub.errors] as snackbars (failed hard pulls, etc.).
class HubErrorListener extends StatefulWidget {
  const HubErrorListener({
    super.key,
    required this.hub,
    required this.child,
  });

  final ShellViewHub hub;
  final Widget child;

  @override
  State<HubErrorListener> createState() => _HubErrorListenerState();
}

class _HubErrorListenerState extends State<HubErrorListener> {
  StreamSubscription<Object>? _sub;

  @override
  void initState() {
    super.initState();
    _listen(widget.hub);
  }

  @override
  void didUpdateWidget(covariant HubErrorListener oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.hub != widget.hub) {
      unawaited(_sub?.cancel());
      _listen(widget.hub);
    }
  }

  void _listen(ShellViewHub hub) {
    _sub = hub.errors.listen((error) {
      if (!mounted) {
        return;
      }
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger == null) {
        return;
      }
      messenger.showSnackBar(
        SnackBar(content: Text(error.toString())),
      );
    });
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
