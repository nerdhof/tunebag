import Foundation

/// Shared bridge seam for embedded Python or ``libtunebag_core`` (Rust).
protocol DeviceCoreHostBridge: AnyObject {
  func bridgeStart(name: String, dataDir: String?) throws -> [String: String]
  func bridgeStop()
  func bridgePing() -> Bool
  func bridgeInvoke(method: String, args: [String: Any]?) throws -> Any
}

enum DeviceCoreBackend {
  /// ``TUNEBAG_CORE_BACKEND``: ``python`` (default) or ``rust``.
  static func makeBridge() -> DeviceCoreHostBridge {
    let env = ProcessInfo.processInfo.environment["TUNEBAG_CORE_BACKEND"]?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    if env == "rust" {
      return RustHostBridge()
    }
    return PythonHostBridge()
  }
}