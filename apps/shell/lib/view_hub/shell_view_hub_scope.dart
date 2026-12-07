import 'package:flutter/widgets.dart';

import 'shell_view_hub.dart';

/// The one way a Shell surface finds the app's [ShellViewHub]:
/// `ShellViewHubScope.of(context)`. Provided once at the app root (`main.dart`);
/// surfaces never construct or attach a hub themselves.
class ShellViewHubScope extends InheritedWidget {
  const ShellViewHubScope({
    super.key,
    required this.hub,
    required super.child,
  });

  final ShellViewHub hub;

  static ShellViewHub of(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<ShellViewHubScope>();
    assert(scope != null, 'No ShellViewHubScope above this context');
    return scope!.hub;
  }

  static ShellViewHub? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ShellViewHubScope>()?.hub;

  @override
  bool updateShouldNotify(ShellViewHubScope oldWidget) => hub != oldWidget.hub;
}
