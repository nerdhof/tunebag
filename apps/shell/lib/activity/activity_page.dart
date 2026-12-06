import 'dart:async';

import 'package:flutter/material.dart';

import '../device_core/device_core_catalog_intents.dart';

class ActivityPage extends StatefulWidget {
  const ActivityPage({super.key, required this.core});

  final DeviceCatalogIntentsApi core;

  @override
  State<ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<ActivityPage> {
  List<Map<String, dynamic>> _entries = [];
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 8), (_) => _refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final snap = await widget.core.activitySnapshot();
      final raw = snap['entries'] as List? ?? [];
      if (!mounted) return;
      setState(() {
        _entries = raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _refresh,
      child: _entries.isEmpty
          ? ListView(
              children: const [
                SizedBox(height: 120),
                Center(child: Text('No activity yet')),
              ],
            )
          : ListView.separated(
              itemCount: _entries.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final e = _entries[i];
                return ListTile(
                  title: Text(e['summary'] as String? ?? e['kind'] as String? ?? ''),
                  subtitle: Text(e['at'] as String? ?? ''),
                );
              },
            ),
    );
  }
}