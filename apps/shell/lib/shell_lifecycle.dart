/// Window-close vs app-quit policy for the Shell (no widget dependencies).

typedef StopHostCallback = Future<void> Function();
typedef HideWindowCallback = void Function();

class ShellLifecycleController {
  ShellLifecycleController({
    required StopHostCallback stopHost,
    HideWindowCallback? hideWindow,
  })  : _stopHost = stopHost,
        _hideWindow = hideWindow;

  final StopHostCallback _stopHost;
  final HideWindowCallback? _hideWindow;
  var _quitInProgress = false;

  /// Red window button: hide UI; keep in-process Device core running.
  Future<void> onWindowCloseRequested() async {
    _hideWindow?.call();
  }

  /// ⌘Q / dock Quit / process terminate: stop core then allow exit.
  Future<void> onAppQuit() async {
    if (_quitInProgress) {
      return;
    }
    _quitInProgress = true;
    await _stopHost();
  }
}