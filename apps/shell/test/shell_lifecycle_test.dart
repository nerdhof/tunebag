import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/shell_lifecycle.dart';

void main() {
  test('onWindowCloseRequested hides window without stopping host', () async {
    var stopCalls = 0;
    var hideCalls = 0;
    final lifecycle = ShellLifecycleController(
      stopHost: () async {
        stopCalls++;
      },
      hideWindow: () {
        hideCalls++;
      },
    );

    await lifecycle.onWindowCloseRequested();

    expect(hideCalls, 1);
    expect(stopCalls, 0);
  });

  test('onAppQuit stops host exactly once', () async {
    var stopCalls = 0;
    final lifecycle = ShellLifecycleController(
      stopHost: () async {
        stopCalls++;
      },
    );

    await lifecycle.onAppQuit();
    await lifecycle.onAppQuit();

    expect(stopCalls, 1);
  });
}