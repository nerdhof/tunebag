import Foundation

/// Placeholder until ``tunebag-core`` ships as an iOS xcframework (ticket 12).
enum StubHostBridge {
  enum BridgeError: LocalizedError {
    case hostUnavailable(String)

    var errorDescription: String? {
      switch self {
      case .hostUnavailable(let message):
        return message
      }
    }
  }

  static func bridgeStart(name: String, dataDir: String?, originFetch: Bool) throws -> [String: Any] {
    let detail = dataDir ?? "(default)"
    throw BridgeError.hostUnavailable(
      "iOS Device core host not bundled yet (ticket 12: tunebag-core xcframework). "
        + "deviceName=\(name) dataDir=\(detail) origin_fetch=\(originFetch)"
    )
  }

  static func bridgeStop() {}

  static func bridgePing() -> Bool {
    false
  }

  static func bridgeInvoke(method: String, args: [String: Any]?) throws -> Any? {
    throw BridgeError.hostUnavailable("invoke(\(method)) unavailable before iOS core host lands")
  }
}