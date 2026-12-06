// Legacy override path — canonical plugin lives in ``macos/TunebagDeviceCore/``.
// After ``flutter create``, use the path dependency in pubspec (no manual copy required).

import FlutterMacOS
import Foundation

public class TunebagDeviceCorePlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    fatalError(
      "Use macos/TunebagDeviceCore pod plugin — see apps/shell/macos/README.md")
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    result(FlutterMethodNotImplemented)
  }
}