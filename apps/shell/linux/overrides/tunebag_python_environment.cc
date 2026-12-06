// Merge into linux/runner before `flutter run` / release build.
#include <cstdlib>
#include <filesystem>
#include <string>

namespace tunebag {

/// Set bundled CPython env relative to the Flutter linux bundle directory.
void ApplyBundledPythonEnvironment(const std::filesystem::path& bundle_dir) {
  const auto python_home = bundle_dir / "data" / "tunebag" / "python";
  const auto site =
      python_home / "lib" / "python3.12" / "site-packages";
  const auto stdlib = python_home / "lib" / "python3.12";
  setenv("PYTHONHOME", python_home.string().c_str(), 1);
  const std::string path = site.string() + ":" + stdlib.string();
  setenv("PYTHONPATH", path.c_str(), 1);
}

}  // namespace tunebag