import Foundation

/// Shared bridge seam for embedded Python or ``libtunebag_core`` (Rust).
protocol DeviceCoreHostBridge: AnyObject {
  /// ``originFetch`` is the Shell/SKU capability flag (Info.plist ``dev.tunebag.origin_fetch``).
  /// Rust honours it; the Python embed ABI has no argument for it yet (always origin-on).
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
  /// ``TUNEBAG_CORE_BACKEND``: unset = Rust (the packaged default), ``python`` = escape hatch,
  /// ``rust`` = force Rust. See ``DeviceCoreBackendSelection``.
  static func makeBridge() -> DeviceCoreHostBridge {
    let env = ProcessInfo.processInfo.environment["TUNEBAG_CORE_BACKEND"]
    let kind = DeviceCoreBackendSelection.resolve(env: env) {
      tunebag_core_ensure_initialized()
    }
    switch kind {
    case .rust:
      return RustHostBridge()
    case .python:
      if env?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "python" {
        NSLog("tunebag: libtunebag_core not linked; falling back to the embedded Python core")
      }
      return PythonHostBridge()
    }
  }
}