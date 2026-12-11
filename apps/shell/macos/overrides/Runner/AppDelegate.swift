import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationWillFinishLaunching(_ notification: Notification) {
    TunebagPythonEnvironment.apply()
    // Force the process icon from the asset catalog before Flutter/media
    // session start, so MediaRemote does not keep a stale Flutter badge.
    if let icon = NSImage(named: NSImage.Name("AppIcon")) {
      NSApp.applicationIconImage = icon
    }
    super.applicationWillFinishLaunching(notification)
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    true
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  @objc override func applicationWillTerminate(_ notification: Notification) {
    if let controller = mainFlutterWindow?.contentViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(
        name: "dev.tunebag/shell_lifecycle",
        binaryMessenger: controller.engine.binaryMessenger)
      channel.invokeMethod("onAppQuit", arguments: nil)
    }
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      mainFlutterWindow?.makeKeyAndOrderFront(nil)
    }
    return true
  }
}