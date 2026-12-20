#!/usr/bin/env bash
# Prepare the gitignored Windows Runner tree for packaging / CI:
# flutter create (if needed) → merge windows/overrides into windows/runner.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHELL_DIR="${ROOT}/apps/shell"
WIN_DIR="${SHELL_DIR}/windows"
OVERRIDES="${WIN_DIR}/overrides"

if ! command -v flutter >/dev/null 2>&1; then
  echo "flutter not in PATH — install Flutter SDK and re-run." >&2
  exit 1
fi

if [[ ! -d "${OVERRIDES}" ]]; then
  echo "missing overrides: ${OVERRIDES}" >&2
  exit 1
fi

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
if [[ ! -f windows/CMakeLists.txt ]]; then
  echo "Generating Windows platform tree…"
  flutter create --platforms=windows --project-name tunebag_shell .
fi
popd >/dev/null

if [[ ! -f "${WIN_DIR}/CMakeLists.txt" ]]; then
  echo "windows/CMakeLists.txt missing after flutter create" >&2
  exit 1
fi

echo "Merging windows/overrides → windows/runner…"
mkdir -p "${WIN_DIR}/runner"
if [[ -f "${OVERRIDES}/tunebag_python_environment.cpp" ]]; then
  cp -a "${OVERRIDES}/tunebag_python_environment.cpp" "${WIN_DIR}/runner/"
fi

MAIN="${WIN_DIR}/runner/main.cpp"
ENV_CC="${WIN_DIR}/runner/tunebag_python_environment.cpp"
if [[ -f "${MAIN}" ]] && [[ -f "${ENV_CC}" ]]; then
  if ! grep -q "ApplyBundledPythonEnvironment" "${MAIN}"; then
    python3 - "${MAIN}" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
text = path.read_text()
if "ApplyBundledPythonEnvironment" in text:
    raise SystemExit(0)
decl = (
    "#include <filesystem>\n"
    "namespace tunebag {\n"
    "void ApplyBundledPythonEnvironment(const std::filesystem::path& install_dir);\n"
    "}\n"
)
# Insert after includes.
if "#include <flutter/dart_project.h>" in text:
    text = text.replace(
        "#include <flutter/dart_project.h>",
        "#include <flutter/dart_project.h>\n" + decl,
        1,
    )
else:
    text = decl + text
# Call before Flutter window run — after DartProject constructed is fine.
needle = "FlutterWindow window(project);"
if needle in text and "ApplyBundledPythonEnvironment" not in text.split(needle)[0][-200:]:
    insert = (
        "  {\n"
        "    wchar_t module_path[MAX_PATH];\n"
        "    if (GetModuleFileNameW(nullptr, module_path, MAX_PATH) != 0) {\n"
        "      std::filesystem::path install =\n"
        "          std::filesystem::path(module_path).parent_path();\n"
        "      tunebag::ApplyBundledPythonEnvironment(install);\n"
        "    }\n"
        "  }\n  "
    )
    text = text.replace(needle, insert + needle, 1)
path.write_text(text)
print("wired ApplyBundledPythonEnvironment into runner/main.cpp")
PY
  fi
fi

RUNNER_CMAKE="${WIN_DIR}/runner/CMakeLists.txt"
if [[ -f "${RUNNER_CMAKE}" ]] && [[ -f "${ENV_CC}" ]]; then
  if ! grep -q "tunebag_python_environment.cpp" "${RUNNER_CMAKE}"; then
    python3 - "${RUNNER_CMAKE}" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
text = path.read_text()
if "tunebag_python_environment.cpp" in text:
    raise SystemExit(0)
if '"main.cpp"' in text:
    text = text.replace('"main.cpp"', '"main.cpp"\n  "tunebag_python_environment.cpp"', 1)
elif "main.cpp" in text:
    text = text.replace("main.cpp", "main.cpp\n  tunebag_python_environment.cpp", 1)
else:
    raise SystemExit("runner/CMakeLists.txt: cannot find main.cpp")
path.write_text(text)
print("added tunebag_python_environment.cpp to runner/CMakeLists.txt")
PY
  fi
fi

echo "Windows shell tree ready."
