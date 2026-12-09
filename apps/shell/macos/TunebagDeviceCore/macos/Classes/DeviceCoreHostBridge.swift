import Foundation

/// Shared bridge seam for embedded Python or ``libtunebag_core`` (Rust).
protocol DeviceCoreHostBridge: AnyObject {
  /// ``originFetch`` is the Shell/SKU capability flag (Info.plist ``dev.tunebag.origin_fetch``).
  /// Both backends honour it (Rust start argument, Python ``bridge_start(origin_fetch=)``).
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
  /// Info.plist flag stamped by ``package_dmg_macos.sh``: this is a packaged build, so an
  /// unlinked Rust core is a hard start failure, never a silent Python fallback.
  static let requireRustInfoKey = "dev.tunebag.require_rust_core"

  /// ``TUNEBAG_CORE_BACKEND``: unset = Rust (the packaged default), ``python`` = escape hatch,
  /// ``rust`` = force Rust. See ``DeviceCoreBackendSelection``.
  static func makeBridge() -> DeviceCoreHostBridge {
    let env = ProcessInfo.processInfo.environment["TUNEBAG_CORE_BACKEND"]
    let kind = DeviceCoreBackendSelection.resolve(
      env: env,
      coreLinked: { tunebag_core_ensure_initialized() },
      requireRust: packagedRequiresRust())
    switch kind {
    case .rust:
      return RustHostBridge()
    case .python:
      if env?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "python" {
        // Only reachable in an unpackaged dev build without TUNEBAG_CORE_LIB.
        NSLog("tunebag: DEV FALLBACK: libtunebag_core not linked; running the embedded Python core")
      }
      return PythonHostBridge()
    }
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
