import 'package:flutter/material.dart';

import 'playlog_controller.dart';

class PlaylogScreen extends StatefulWidget {
  const PlaylogScreen({super.key, required this.controller});

  final PlaylogController controller;

  @override
  State<PlaylogScreen> createState() => _PlaylogScreenState();
}

class _PlaylogScreenState extends State<PlaylogScreen> {
  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    await widget.controller.refresh();
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = widget.controller.rows;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              const Text('Playlog', style: TextStyle(fontSize: 18)),
              const Spacer(),
              IconButton(
                tooltip: 'Refresh',
                onPressed: _reload,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
              final offset = row['offset'] as int? ?? 0;
              final title = row['title'] as String? ?? 'Unknown';
              final playable = row['playable'] == true;
              final playing = row['playing'] == true;
              return ListTile(
                leading: Text(offset >= 0 ? '+$offset' : '$offset'),
                title: Text(title),
                subtitle: playable
                    ? null
                    : Text(row['cache_status'] as String? ?? 'Not playable'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (offset < 0 && playable)
                      IconButton(
                        tooltip: 'Play previous',
                        icon: const Icon(Icons.skip_previous),
                        onPressed: () async {
                          await widget.controller.playRow(row);
                          await _reload();
                        },
                      ),
                    if (playing)
                      IconButton(
                        tooltip: 'Pause',
                        icon: const Icon(Icons.pause),
                        onPressed: () async {
                          await widget.controller.pauseCurrent();
                          await _reload();
                        },
                      )
                    else if (playable && offset >= 0)
                      IconButton(
                        tooltip: 'Play',
                        icon: const Icon(Icons.play_arrow),
                        onPressed: () async {
                          await widget.controller.playRow(row);
                          await _reload();
                        },
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}