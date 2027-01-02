import Foundation

/// Shared bridge seam for ``TunebagCore`` / ``libtunebag_core`` (Rust).
protocol DeviceCoreHostBridge: AnyObject {
  /// ``originFetch`` is the Shell/SKU capability flag (Info.plist ``dev.tunebag.origin_fetch``).
  func bridgeStart(name: String, dataDir: String?, originFetch: Bool) throws -> [String: String]
  func bridgeStop()
  func bridgePing() -> Bool
  func bridgeInvoke(method: String, args: [String: Any]?) throws -> Any

  /// Host→Dart section-id push (ViewNoticeBus, ids only). ``onNotice`` gets the JSON
  /// ``{"section": "<id>"}`` and runs on an arbitrary host thread: it must copy and hop to
  /// the platform thread, never block. One subscriber; a new call replaces the old one.
  func subscribeNotices(_ onNotice: @escaping (String) -> Void) throws

  /// Idempotent. Safe to call before ``bridgeStop``.
  func unsubscribeNotices()
}

enum DeviceCoreBackend {
  /// Info.plist flag stamped by packaging: packaged builds require Rust.
  static let requireRustInfoKey = "dev.tunebag.require_rust_core"

  /// ``TUNEBAG_CORE_BACKEND``: only Rust is supported. ``python`` fails at start.
  static func makeBridge() -> DeviceCoreHostBridge {
    let env = ProcessInfo.processInfo.environment["TUNEBAG_CORE_BACKEND"]
    if DeviceCoreBackendSelection.rejectsPython(env: env) {
      return RejectedPythonHostBridge()
    }
    _ = DeviceCoreBackendSelection.resolve(
      env: env,
      coreLinked: { tunebag_core_ensure_initialized() },
      requireRust: packagedRequiresRust())
    return RustHostBridge()
  }

  private static func packagedRequiresRust() -> Bool {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: requireRustInfoKey) else {
      return false
    }
    if let flag = raw as? Bool { return flag }
    if let text = raw as? String { return (text as NSString).boolValue }
    return false
  }
}

/// Fail-loud stand-in when ``TUNEBAG_CORE_BACKEND=python`` is set after the sunset.
private final class RejectedPythonHostBridge: DeviceCoreHostBridge {
  private let message =
    "Python Device core removed; unset TUNEBAG_CORE_BACKEND=python (Rust is the only host)"

  func bridgeStart(name: String, dataDir: String?, originFetch: Bool) throws -> [String: String] {
    throw NSError(
      domain: "tunebag.device_core",
      code: 1,
      userInfo: [NSLocalizedDescriptionKey: message])
  }

  func bridgeStop() {}
  func bridgePing() -> Bool { false }
  func bridgeInvoke(method: String, args: [String: Any]?) throws -> Any {
    throw NSError(
      domain: "tunebag.device_core",
      code: 1,
      userInfo: [NSLocalizedDescriptionKey: message])
  }

  func subscribeNotices(_ onNotice: @escaping (String) -> Void) throws {
    throw NSError(
      domain: "tunebag.device_core",
      code: 1,
      userInfo: [NSLocalizedDescriptionKey: message])
  }

  func unsubscribeNotices() {}
}
