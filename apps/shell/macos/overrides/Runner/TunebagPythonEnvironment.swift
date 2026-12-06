import Foundation

enum TunebagPythonEnvironment {
  /// Bundled full-SKU layout (see ``scripts/bundle_python_macos.sh``) or dev overrides.
  static func apply() {
    let bundlePython = Bundle.main.resourceURL?
      .appendingPathComponent("python", isDirectory: true)
    if let bundlePython,
       FileManager.default.fileExists(atPath: bundlePython.path) {
      setenv("PYTHONHOME", bundlePython.path, 1)
      let site = bundlePython
        .appendingPathComponent("lib/python3.12/site-packages").path
      let stdlib = bundlePython
        .appendingPathComponent("lib/python3.12").path
      setenv("PYTHONPATH", "\(site):\(stdlib)", 1)
      return
    }

    if ProcessInfo.processInfo.environment["PYTHONPATH"] == nil,
       let src = devRepoSrcPath() {
      setenv("PYTHONPATH", src, 1)
    }
  }

  private static func devRepoSrcPath() -> String? {
    let env = ProcessInfo.processInfo.environment["TUNEBAG_SRC"]
    if let env, !env.isEmpty {
      return env
    }
    var url = Bundle.main.bundleURL
    for _ in 0..<6 {
      url.deleteLastPathComponent()
      let candidate = url.appendingPathComponent("src", isDirectory: true)
      if FileManager.default.fileExists(atPath: candidate.path) {
        return candidate.path
      }
    }
    return nil
  }
}