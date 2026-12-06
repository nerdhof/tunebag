// Merge into windows/runner before `flutter run` / release build.
#include <cstdlib>
#include <filesystem>
#include <string>

namespace tunebag {

void ApplyBundledPythonEnvironment(const std::filesystem::path& install_dir) {
  const auto python_home = install_dir / L"data" / L"python";
  const auto site = python_home / L"Lib" / L"site-packages";
  const auto home_w = python_home.wstring();
  _wputenv_s(L"PYTHONHOME", home_w.c_str());
  const std::wstring path = site.wstring() + L";" + home_w;
  _wputenv_s(L"PYTHONPATH", path.c_str());
}

}  // namespace tunebag