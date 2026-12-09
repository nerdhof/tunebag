import Foundation

enum DeviceCoreBackendKind: Equatable {
  case rust
  case python
}

/// Pure ``TUNEBAG_CORE_BACKEND`` policy (no bridge types, so it compiles and tests standalone).
///
/// Rust is the packaged macOS default (ADR-0014, ticket 09). ``python`` is the desktop escape
/// hatch. ``rust`` forces Rust and fails loudly at start when ``libtunebag_core`` is not linked.
///
/// Unset (or unrecognised) means Rust. The one soft fallback is a **dev** build that does not
/// link the core (the weak ``RustHostStubs.c`` stubs, ``tunebag_core_ensure_initialized() ==
/// false``): it keeps working on the embedded Python. That fallback is gated: a **packaged**
/// build (``requireRust``: Info.plist ``dev.tunebag.require_rust_core``, set by
/// ``package_dmg_macos.sh``) never falls back, so an unlinked DMG fails at start with the
/// stub's error instead of silently running Python while looking like Rust.
enum DeviceCoreBackendSelection {
  static func resolve(
    env: String?,
    coreLinked: () -> Bool,
    requireRust: Bool = false
  ) -> DeviceCoreBackendKind {
    switch env?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "python":
      return .python
    case "rust":
      return .rust
    default:
      return (requireRust || coreLinked()) ? .rust : .python
    }
  }
}
