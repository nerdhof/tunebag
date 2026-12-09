import Foundation

/// Swift façade over ``PythonEmbed`` → ``tunebag.device_shell_host.bridge_*``.
final class PythonHostBridge: DeviceCoreHostBridge {
  private final class NoticeBox {
    let handler: (String) -> Void
    init(_ handler: @escaping (String) -> Void) { self.handler = handler }
  }

  private var noticeBox: Unmanaged<NoticeBox>?

  enum BridgeError: LocalizedError {
    case initFailed(String)
    case python(String)

    var errorDescription: String? {
      switch self {
      case .initFailed(let reason):
        return "CPython init failed: \(reason)"
      case .python(let details):
        return details
      }
    }
  }

  func bridgeStart(name: String, dataDir: String?, originFetch: Bool) throws -> [String: String] {
    if !tunebag_python_ensure_initialized() {
      throw BridgeError.initFailed(String(cString: tunebag_python_last_error()))
    }
    guard let jsonCString = tunebag_python_bridge_start(name, dataDir, originFetch) else {
      throw BridgeError.python(String(cString: tunebag_python_last_error()))
    }
    defer { tunebag_python_free_string(jsonCString) }
    return try decodeStringMap(json: String(cString: jsonCString))
  }

  func bridgeStop() {
    unsubscribeNotices()
    tunebag_python_bridge_stop()
  }

  func subscribeNotices(_ onNotice: @escaping (String) -> Void) throws {
    unsubscribeNotices()
    let box = Unmanaged.passRetained(NoticeBox(onNotice))
    let ok = tunebag_python_bridge_subscribe_notices(
      { json, ctx in
        // Python mutating thread, GIL held: copy and return (handler hops threads).
        guard let json, let ctx else { return }
        Unmanaged<NoticeBox>.fromOpaque(ctx).takeUnretainedValue()
          .handler(String(cString: json))
      },
      box.toOpaque())
    guard ok else {
      box.release()
      throw BridgeError.python(String(cString: tunebag_python_last_error()))
    }
    noticeBox = box
  }

  func unsubscribeNotices() {
    // After this returns the callback is not running and will not fire again (GIL-serialized).
    tunebag_python_bridge_unsubscribe_notices()
    noticeBox?.release()
    noticeBox = nil
  }

  func bridgePing() -> Bool {
    tunebag_python_bridge_ping()
  }

  func bridgeInvoke(method: String, args: [String: Any]?) throws -> Any {
    let argsJson: String
    if let args {
      let data = try JSONSerialization.data(withJSONObject: args, options: [])
      guard let encoded = String(data: data, encoding: .utf8) else {
        throw BridgeError.python("Failed to encode invoke args as UTF-8")
      }
      argsJson = encoded
    } else {
      argsJson = "{}"
    }

    guard let jsonCString = tunebag_python_bridge_invoke_json(method, argsJson) else {
      throw BridgeError.python(String(cString: tunebag_python_last_error()))
    }
    defer { tunebag_python_free_string(jsonCString) }
    let json = String(cString: jsonCString)
    return try JSONSerialization.jsonObject(with: Data(json.utf8), options: [])
  }

  private func decodeStringMap(json: String) throws -> [String: String] {
    let object = try JSONSerialization.jsonObject(with: Data(json.utf8), options: [])
    guard let dict = object as? [String: Any] else {
      throw BridgeError.python("bridge_start did not return a JSON object")
    }
    var out: [String: String] = [:]
    for (key, value) in dict {
      if let string = value as? String {
        out[key] = string
      } else {
        out[key] = String(describing: value)
      }
    }
    return out
  }
}