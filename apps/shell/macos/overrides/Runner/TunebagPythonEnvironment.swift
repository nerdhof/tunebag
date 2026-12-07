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

    if ProcessInfo.processInfo.environment["PYTHONHOME"] == nil,
       let home = devPythonHome() {
      setenv("PYTHONHOME", home, 1)
    }

    let pathEntries = devPythonPathEntries()
    if !pathEntries.isEmpty {
      if let src = pathEntries.first(where: { $0.hasSuffix("/src") || $0.hasSuffix("/src/") }) {
        setenv("TUNEBAG_SRC", src, 0)
      }
      let existing = ProcessInfo.processInfo.environment["PYTHONPATH"]?
        .split(separator: ":")
        .map(String.init) ?? []
      var merged: [String] = []
      for entry in pathEntries + existing where !entry.isEmpty && !merged.contains(entry) {
        merged.append(entry)
      }
      setenv("PYTHONPATH", merged.joined(separator: ":"), 1)
    }

    // Background mDNS/peer default off in device_shell_host (embed GIL).
    // Opt in: TUNEBAG_SHELL_ENABLE_BACKGROUND=1
  }

  private static func devPythonHome() -> String? {
    if let env = ProcessInfo.processInfo.environment["TUNEBAG_PYTHON_PREFIX"],
       !env.isEmpty,
       FileManager.default.fileExists(atPath: env) {
      return env
    }
    let candidates = [
      "\(NSHomeDirectory())/.pyenv/versions/3.12.10",
      "\(NSHomeDirectory())/.pyenv/versions/3.12.8",
      "\(NSHomeDirectory())/.pyenv/versions/3.12.7",
      "\(NSHomeDirectory())/.local/share/uv/python/cpython-3.12.12-macos-aarch64-none",
      "/opt/homebrew/opt/python@3.12/Frameworks/Python.framework/Versions/3.12",
      "/usr/local/opt/python@3.12/Frameworks/Python.framework/Versions/3.12",
    ]
    return candidates.first {
      FileManager.default.fileExists(atPath: $0 + "/lib")
    }
  }

  /// Repo ``src`` plus ``.venv`` site-packages when present.
  private static func devPythonPathEntries() -> [String] {
    var entries: [String] = []
    if let src = ProcessInfo.processInfo.environment["TUNEBAG_SRC"], !src.isEmpty {
      entries.append(src)
      let repo = URL(fileURLWithPath: src).deletingLastPathComponent()
      appendVenvSitePackages(repo: repo, into: &entries)
      return entries
    }

    var url = Bundle.main.bundleURL
    for _ in 0..<12 {
      url.deleteLastPathComponent()
      let src = url.appendingPathComponent("src", isDirectory: true)
      let host = src.appendingPathComponent("tunebag/device_shell_host.py")
      if FileManager.default.fileExists(atPath: host.path) {
        entries.append(src.path)
        appendVenvSitePackages(repo: url, into: &entries)
        return entries
      }
    }
    return entries
  }

  private static func appendVenvSitePackages(repo: URL, into entries: inout [String]) {
    let site = repo.appendingPathComponent(".venv/lib/python3.12/site-packages")
    if FileManager.default.fileExists(atPath: site.path) {
      entries.append(site.path)
    }
  }
}
