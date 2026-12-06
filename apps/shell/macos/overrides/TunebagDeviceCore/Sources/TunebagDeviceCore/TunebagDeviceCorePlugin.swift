import FlutterMacOS
import Foundation

/// macOS MethodChannel bridge to in-process ``tunebag.device_shell_host`` (CPython embed).
public class TunebagDeviceCorePlugin: NSObject, FlutterPlugin {
  private var deviceId: String?
  private let python = PythonHostBridge()

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "dev.tunebag/device_core",
      binaryMessenger: registrar.messenger)
    let instance = TunebagDeviceCorePlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      start(call: call, result: result)
    case "stop":
      python.bridgeStop()
      deviceId = nil
      result(nil)
    case "deviceId":
      if let deviceId {
        result(deviceId)
      } else {
        result(FlutterError(code: "NOT_STARTED", message: "Device core not started", details: nil))
      }
    case "ping":
      result(python.bridgePing())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func start(call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    let name = (args?["deviceName"] as? String) ?? "Tunebag"
    do {
      let payload = try python.bridgeStart(name: name, dataDir: nil)
      deviceId = payload["deviceId"]
      result(nil)
    } catch {
      result(FlutterError(code: "START_FAILED", message: error.localizedDescription, details: nil))
    }
  }
}

/// Calls ``device_shell_host.bridge_*`` via embedded CPython (ticket 06 bundles libpython).
final class PythonHostBridge {
  enum BridgeError: LocalizedError {
    case embedNotReady

    var errorDescription: String? {
      "CPython embed not linked yet; use pytest host seam or finish ticket 06 bundling (see apps/shell/macos/README.md)"
    }
  }

  func bridgeStart(name: String, dataDir: String?) throws -> [String: String] {
    throw BridgeError.embedNotReady
  }

  func bridgeStop() {}

  func bridgePing() -> Bool {
    false
  }
}