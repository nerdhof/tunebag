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
    case "invoke":
      invokeBridge(call: call, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func invokeBridge(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any],
          let method = args["method"] as? String else {
      result(FlutterError(code: "BAD_ARGS", message: "invoke requires method", details: nil))
      return
    }
    let payload = args["args"] as? [String: Any]
    do {
      let value = try python.bridgeInvoke(method: method, args: payload)
      result(value)
    } catch {
      result(FlutterError(code: "INVOKE_FAILED", message: error.localizedDescription, details: nil))
    }
  }

  private func start(call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    let name = (args?["deviceName"] as? String) ?? "Tunebag"
    let dataDir = args?["dataDir"] as? String
    do {
      let payload = try python.bridgeStart(name: name, dataDir: dataDir)
      deviceId = payload["deviceId"]
      result(nil)
    } catch {
      result(FlutterError(code: "START_FAILED", message: error.localizedDescription, details: nil))
    }
  }
}