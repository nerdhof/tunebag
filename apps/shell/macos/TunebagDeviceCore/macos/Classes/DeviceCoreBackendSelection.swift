import Foundation

enum DeviceCoreBackendKind: Equatable {
  case rust
}

/// Pure ``TUNEBAG_CORE_BACKEND`` policy (no bridge types, so it compiles and tests standalone).
///
/// Rust is the only Device core host. ``python`` is rejected at start with a clear error.
enum DeviceCoreBackendSelection {
  static func resolve(
    env: String?,
    coreLinked: () -> Bool,
    requireRust: Bool = false
  ) -> DeviceCoreBackendKind {
    _ = coreLinked
    _ = requireRust
    _ = env
    return .rust
  }

  /// True when the operator asked for the removed Python host.
  static func rejectsPython(env: String?) -> Bool {
    env?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "python"
  }
}
