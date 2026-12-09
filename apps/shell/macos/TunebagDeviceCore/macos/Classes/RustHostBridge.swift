import Foundation

/// Swift façade over ``libtunebag_core`` → ``tunebag_core_*`` (see ``TunebagCoreEmbed.h``).
final class RustHostBridge: DeviceCoreHostBridge {
  private final class NoticeBox {
    let handler: (String) -> Void
    init(_ handler: @escaping (String) -> Void) { self.handler = handler }
  }

  private var noticeBox: Unmanaged<NoticeBox>?

  enum BridgeError: LocalizedError {
    case initFailed(String)
    case core(String)

    var errorDescription: String? {
      switch self {
      case .initFailed(let reason):
        return "tunebag-core init failed: \(reason)"
      case .core(let details):
        return details
      }
    }
  }

  func bridgeStart(name: String, dataDir: String?, originFetch: Bool) throws -> [String: String] {
    if !tunebag_core_ensure_initialized() {
      throw BridgeError.initFailed(String(cString: tunebag_core_last_error()))
    }
    guard let jsonCString = tunebag_core_bridge_start(name, dataDir, originFetch) else {
      throw BridgeError.core(String(cString: tunebag_core_last_error()))
    }
    defer { tunebag_core_free_string(jsonCString) }
    return try decodeStringMap(json: String(cString: jsonCString))
  }

  func bridgeStop() {
    unsubscribeNotices()
    tunebag_core_bridge_stop()
  }

  func subscribeNotices(_ onNotice: @escaping (String) -> Void) throws {
    unsubscribeNotices()
    let box = Unmanaged.passRetained(NoticeBox(onNotice))
    let ok = tunebag_core_bridge_subscribe_notices(
      { json, ctx in
        // Core mutating thread (session lock not held): copy and return (handler hops threads).
        guard let json, let ctx else { return }
        Unmanaged<NoticeBox>.fromOpaque(ctx).takeUnretainedValue()
          .handler(String(cString: json))
      },
      box.toOpaque())
    guard ok else {
      box.release()
      throw BridgeError.core(String(cString: tunebag_core_last_error()))
    }
    noticeBox = box
  }

  func unsubscribeNotices() {
    // When this returns no callback is running and none will fire again, so the box can go.
    tunebag_core_bridge_unsubscribe_notices()
    noticeBox?.release()
    noticeBox = nil
  }

  func bridgePing() -> Bool {
    tunebag_core_bridge_ping()
  }

  func bridgeInvoke(method: String, args: [String: Any]?) throws -> Any {
    let argsJson: String
    if let args {
      let data = try JSONSerialization.data(withJSONObject: args, options: [])
      guard let encoded = String(data: data, encoding: .utf8) else {
        throw BridgeError.core("Failed to encode invoke args as UTF-8")
      }
      argsJson = encoded
    } else {
      argsJson = "{}"
    }

    guard let jsonCString = tunebag_core_bridge_invoke_json(method, argsJson) else {
      throw BridgeError.core(String(cString: tunebag_core_last_error()))
    }
    defer { tunebag_core_free_string(jsonCString) }
    let json = String(cString: jsonCString)
    return try JSONSerialization.jsonObject(with: Data(json.utf8), options: [])
  }

  private func decodeStringMap(json: String) throws -> [String: String] {
    let object = try JSONSerialization.jsonObject(with: Data(json.utf8), options: [])
    guard let dict = object as? [String: Any] else {
      throw BridgeError.core("bridge_start did not return a JSON object")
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