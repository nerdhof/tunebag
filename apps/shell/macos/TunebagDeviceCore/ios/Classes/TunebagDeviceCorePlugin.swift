import Flutter
import UIKit

/// iOS MethodChannel bridge to in-process Device core (``tunebag-core`` xcframework when ready).
public class TunebagDeviceCorePlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  private var deviceId: String?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "dev.tunebag/device_core",
      binaryMessenger: registrar.messenger()
    )
    let instance = TunebagDeviceCorePlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)

    let notices = FlutterEventChannel(
      name: "dev.tunebag/device_core/notices",
      binaryMessenger: registrar.messenger()
    )
    notices.setStreamHandler(instance)
  }

  /// Section-id push needs the iOS core host (ticket 12); report it instead of MissingPlugin.
  public func onListen(
    withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    FlutterError(
      code: "NOTICES_FAILED",
      message: "iOS Device core host not bundled yet (ticket 12); no section-id push",
      details: nil
    )
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    nil
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      start(call: call, result: result)
    case "systemDeviceName":
      let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
      result(name.isEmpty ? nil : name)
    case "stop":
      StubHostBridge.bridgeStop()
      deviceId = nil
      result(nil)
    case "deviceId":
      if let deviceId {
        result(deviceId)
      } else {
        result(FlutterError(code: "NOT_STARTED", message: "Device core not started", details: nil))
      }
    case "ping":
      result(StubHostBridge.bridgePing())
    case "invoke":
      invokeBridge(call: call, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func invokeBridge(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any],
          let method = args["method"] as? String
    else {
      result(FlutterError(code: "BAD_ARGS", message: "invoke requires method", details: nil))
      return
    }
    let payload = args["args"] as? [String: Any]
    do {
      let value = try StubHostBridge.bridgeInvoke(method: method, args: payload)
      result(value)
    } catch {
      result(FlutterError(code: "INVOKE_FAILED", message: error.localizedDescription, details: nil))
    }
  }

  private func start(call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    let name = (args?["deviceName"] as? String) ?? "AppleBag"
    let dataDir = args?["dataDir"] as? String
    let originFetch = Self.readOriginFetchCapability()
    do {
      let payload = try StubHostBridge.bridgeStart(name: name, dataDir: dataDir, originFetch: originFetch)
      deviceId = payload["deviceId"] as? String
      result(nil)
    } catch {
      result(FlutterError(code: "START_FAILED", message: error.localizedDescription, details: nil))
    }
  }

  /// Restricted App Store SKU sets ``dev.tunebag.origin_fetch`` false in Info.plist (ticket 08 / 14).
  static func readOriginFetchCapability() -> Bool {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: "dev.tunebag.origin_fetch") else {
      return true
    }
    if let flag = raw as? Bool {
      return flag
    }
    if let text = raw as? String {
      return (text as NSString).boolValue
    }
    return true
  }
}