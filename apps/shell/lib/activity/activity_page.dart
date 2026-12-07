import 'package:flutter/material.dart';

import '../view_hub/shell_view_hub.dart';
import 'activity_controller.dart';

/// Activity notes from [ShellViewHub]; no poll, no pull-to-refresh.
class ActivityPage extends StatefulWidget {
  const ActivityPage({super.key, required this.hub});

  final ShellViewHub hub;

  @override
  State<ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<ActivityPage> {
  late final ActivityController _controller =
      ActivityController(hub: widget.hub);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final entries = _controller.entries;
        if (entries.isEmpty) {
          return ListView(
            children: const [
              SizedBox(height: 120),
              Center(child: Text('No activity yet')),
            ],
          );
        }
        return ListView.separated(
          itemCount: entries.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, i) {
            final e = entries[i];
            return ListTile(
              title: Text(
                e['summary'] as String? ?? e['kind'] as String? ?? '',
              ),
              subtitle: Text(e['at'] as String? ?? ''),
            );
          },
        );
      },
    );
  }
}
