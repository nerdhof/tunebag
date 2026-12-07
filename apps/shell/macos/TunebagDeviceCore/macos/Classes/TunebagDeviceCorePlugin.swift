import FlutterMacOS
import Foundation

/// macOS MethodChannel bridge to in-process Device core (Python embed or ``libtunebag_core``).
public class TunebagDeviceCorePlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  private var deviceId: String?
  private let hostBridge: DeviceCoreHostBridge = DeviceCoreBackend.makeBridge()
  /// Serial queue for CPython GIL work so long invokes cannot stall first paint.
  private let hostQueue = DispatchQueue(label: "dev.tunebag.device_core.host")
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
    // Unsubscribe on the host queue so it cannot race an in-flight invoke/start.
    hostQueue.async { [weak self] in
      self?.hostBridge.unsubscribeNotices()
    }
    return nil
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      start(call: call, result: result)
    case "stop":
      hostQueue.async { [weak self] in
        guard let self else {
          DispatchQueue.main.async { result(nil) }
          return
        }
        // Ends the host subscription; Dart re-attaches after the next ``start``.
        self.hostBridge.bridgeStop()
        DispatchQueue.main.async {
          self.deviceId = nil
          result(nil)
        }
      }
    case "deviceId":
      if let deviceId {
        result(deviceId)
      } else {
        result(FlutterError(code: "NOT_STARTED", message: "Device core not started", details: nil))
      }
    case "ping":
      hostQueue.async { [weak self] in
        let alive = self?.hostBridge.bridgePing() ?? false
        DispatchQueue.main.async { result(alive) }
      }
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
    hostQueue.async { [weak self] in
      guard let self else {
        DispatchQueue.main.async {
          result(FlutterError(code: "GONE", message: "plugin released", details: nil))
        }
        return
      }
      do {
        let value = try self.hostBridge.bridgeInvoke(method: method, args: payload)
        DispatchQueue.main.async { result(value) }
      } catch {
        DispatchQueue.main.async {
          result(
            FlutterError(
              code: "INVOKE_FAILED",
              message: error.localizedDescription,
              details: nil))
        }
      }
    }
  }

  private func start(call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    let name = (args?["deviceName"] as? String) ?? "Tunebag"
    let dataDir = args?["dataDir"] as? String
    hostQueue.async { [weak self] in
      guard let self else {
        DispatchQueue.main.async {
          result(FlutterError(code: "GONE", message: "plugin released", details: nil))
        }
        return
      }
      do {
        let payload = try self.hostBridge.bridgeStart(name: name, dataDir: dataDir)
        DispatchQueue.main.async {
          self.deviceId = payload["deviceId"]
          result(nil)
        }
      } catch {
        DispatchQueue.main.async {
          result(
            FlutterError(
              code: "START_FAILED",
              message: error.localizedDescription,
              details: nil))
        }
      }
    }
  }
}
