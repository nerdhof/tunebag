import FlutterMacOS
import Foundation

/// macOS MethodChannel bridge to in-process Device core (Python embed or ``libtunebag_core``).
public class TunebagDeviceCorePlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  private var deviceId: String?
  private let hostBridge: DeviceCoreHostBridge = DeviceCoreBackend.makeBridge()
  /// Only touched on the main (platform) thread.
  private var noticeSink: FlutterEventSink?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "dev.tunebag/device_core",
      binaryMessenger: registrar.messenger)
    let instance = TunebagDeviceCorePlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)

    // Host→Dart section-id push (ids only; Dart pulls snapshots with ``invoke``).
    let notices = FlutterEventChannel(
      name: "dev.tunebag/device_core/notices",
      binaryMessenger: registrar.messenger)
    notices.setStreamHandler(instance)
  }

  public func onListen(
    withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    noticeSink = events
    do {
      try hostBridge.subscribeNotices { [weak self] json in
        // Python callback thread → platform thread (FlutterEventSink is main-thread only).
        DispatchQueue.main.async { self?.noticeSink?(json) }
      }
      return nil
    } catch {
      noticeSink = nil
      return FlutterError(
        code: "NOTICES_FAILED", message: error.localizedDescription, details: nil)
    }
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    noticeSink = nil
    hostBridge.unsubscribeNotices()
    return nil
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      start(call: call, result: result)
    case "stop":
      // Ends the host subscription; Dart re-attaches after the next ``start``.
      hostBridge.bridgeStop()
      deviceId = nil
      result(nil)
    case "deviceId":
      if let deviceId {
        result(deviceId)
      } else {
        result(FlutterError(code: "NOT_STARTED", message: "Device core not started", details: nil))
      }
    case "ping":
      result(hostBridge.bridgePing())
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
      let value = try hostBridge.bridgeInvoke(method: method, args: payload)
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
      let payload = try hostBridge.bridgeStart(name: name, dataDir: dataDir)
      deviceId = payload["deviceId"]
      result(nil)
    } catch {
      result(FlutterError(code: "START_FAILED", message: error.localizedDescription, details: nil))
    }
  }
}