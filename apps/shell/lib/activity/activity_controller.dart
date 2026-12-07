import 'dart:async';

import 'package:flutter/foundation.dart';

import '../view_hub/shell_view_hub.dart';

/// Activity notes painted from [ShellViewHub] `activity` section applies.
///
/// No timer and no pull-to-refresh: freshness is Device section push → hub
/// pull → apply. The first mount hydrates only if the hub has no snapshot yet.
class ActivityController extends ChangeNotifier {
  ActivityController({required ShellViewHub hub}) : _hub = hub {
    _sub =
        _hub.subscribe(ShellSection.activity).listen((_) => notifyListeners());
    if (_hub.view(ShellSection.activity).snapshot == null) {
      unawaited(_hub.requestRefresh(ShellSection.activity, ApplyStrength.soft));
    }
  }

  final ShellViewHub _hub;
  late final StreamSubscription<HubViewEvent> _sub;

  List<Map<String, dynamic>> get entries {
    final raw = _hub.view(ShellSection.activity).snapshot?['entries'];
    if (raw is! List) {
      return const <Map<String, dynamic>>[];
    }
    return [
      for (final e in raw)
        if (e is Map) Map<String, dynamic>.from(e),
    ];
  }

  @override
  void dispose() {
    unawaited(_sub.cancel());
    super.dispose();
  }
}
