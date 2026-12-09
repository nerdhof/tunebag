import Foundation

enum DeviceCoreBackendKind: Equatable {
  case rust
  case python
}

/// Pure ``TUNEBAG_CORE_BACKEND`` policy (no bridge types, so it compiles and tests standalone).
///
/// Rust is the packaged macOS default (ADR-0014, ticket 09). ``python`` is the desktop escape
/// hatch. ``rust`` forces Rust and fails loudly at start when ``libtunebag_core`` is not linked.
/// Unset (or unrecognised) means Rust, except that a dev build without ``TUNEBAG_CORE_LIB``
/// (the weak ``RustHostStubs.c`` stubs, ``tunebag_core_ensure_initialized() == false``) keeps
/// working on the embedded Python. The packaging script links and verifies the dylib, so a DMG
/// never takes that fallback.
enum DeviceCoreBackendSelection {
  static func resolve(env: String?, coreLinked: () -> Bool) -> DeviceCoreBackendKind {
    switch env?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "python":
      return .python
    case "rust":
      return .rust
    default:
      return coreLinked() ? .rust : .python
    }
  }
}
