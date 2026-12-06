# 03: macOS Flutter Shell host + bag + lifecycle

**What to build:** A Flutter macOS Shell process that starts the Device core host in-process against `~/.tunebag/<name>/` (one primary Device name by default), with no product Shell HTTP/SSE. Closing the window leaves core alive; quitting the app tears core down cleanly.

**Blocked by:** 02 (Device core API façade)

**Status:** resolved

- [x] Shell launches and Device core is alive against the existing bag layout without opening a browser
- [x] Shell does not use the UI listener for product control
- [x] Window close keeps core running; app quit stops core
- [x] Default install uses one Device identity (multi-instance remains a `serve`/dev concern)

## Answer

Flutter macOS shell (`apps/shell/`) starts `DeviceShellHost` in-process via macOS MethodChannel (`TunebagDeviceCorePlugin`); default bag `~/.tunebag/<name>/`. Lifecycle: hide window on close, stop core on `applicationShouldTerminate`. CLI delegates shell-host helpers to `device_shell_host.py`. Tests: `apps/shell/test/shell_lifecycle_test.dart`, `tests/test_device_shell_host.py`.

- Ticket: `ticket/native-client-03-macos-flutter-shell-host` @ `fd0a135`
- Integrated on: `integrate/native-client` @ `b79e41a` (merge commit)