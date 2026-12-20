#!/usr/bin/env bash
# Prepare the gitignored Linux Runner tree for packaging / CI:
# flutter create (if needed) → merge linux/overrides into linux/runner + my_application.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHELL_DIR="${ROOT}/apps/shell"
LINUX_DIR="${SHELL_DIR}/linux"
OVERRIDES="${LINUX_DIR}/overrides"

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
if [[ ! -f linux/CMakeLists.txt ]]; then
  echo "Generating Linux platform tree…"
  flutter create --platforms=linux --project-name tunebag_shell .
fi
popd >/dev/null

if [[ ! -f "${LINUX_DIR}/CMakeLists.txt" ]]; then
  echo "linux/CMakeLists.txt missing after flutter create" >&2
  exit 1
fi

echo "Merging linux/overrides → linux/…"
# Python env helper lives beside runner sources.
if [[ -f "${OVERRIDES}/tunebag_python_environment.cc" ]]; then
  cp -a "${OVERRIDES}/tunebag_python_environment.cc" "${LINUX_DIR}/"
fi

# Optional full-file overrides (e.g. my_application.cc) when present.
if [[ -f "${OVERRIDES}/my_application.cc" ]]; then
  cp -a "${OVERRIDES}/my_application.cc" "${LINUX_DIR}/"
fi

# Wire ApplyBundledPythonEnvironment into my_application.cc if not already.
MY_APP="${LINUX_DIR}/my_application.cc"
if [[ -f "${MY_APP}" ]] && [[ -f "${LINUX_DIR}/tunebag_python_environment.cc" ]]; then
  if ! grep -q "ApplyBundledPythonEnvironment" "${MY_APP}"; then
    python3 - "${MY_APP}" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
text = path.read_text()
include = '#include "tunebag_python_environment.cc"\n'
# Prefer a header-style call: declare + invoke near g_application startup.
decl = (
    "namespace tunebag {\n"
    "void ApplyBundledPythonEnvironment(const std::filesystem::path& bundle_dir);\n"
    "}\n"
)
if "ApplyBundledPythonEnvironment" in text:
    raise SystemExit(0)
if "#include <filesystem>" not in text:
    text = text.replace("#include <flutter_linux/flutter_linux.h>",
                        "#include <flutter_linux/flutter_linux.h>\n#include <filesystem>", 1)
if "namespace tunebag" not in text:
    # Insert declaration after includes block — before first G_DEFINE / typedef.
    needle = "G_DEFINE_TYPE"
    idx = text.find(needle)
    if idx < 0:
        raise SystemExit("my_application.cc: cannot find G_DEFINE_TYPE")
    text = text[:idx] + decl + "\n" + text[idx:]
# Call early in my_application_new or activate — after fl_register_plugins is too late
# for PYTHONHOME; call at the top of my_application_activate if present.
activate = "static void my_application_activate"
idx = text.find(activate)
if idx >= 0:
    brace = text.find("{", idx)
    if brace >= 0 and "ApplyBundledPythonEnvironment" not in text[brace:brace+400]:
        insert = (
            "\n  {\n"
            "    g_autofree gchar* exe = g_file_read_link(\"/proc/self/exe\", nullptr);\n"
            "    if (exe != nullptr) {\n"
            "      std::filesystem::path bundle = std::filesystem::path(exe).parent_path();\n"
            "      tunebag::ApplyBundledPythonEnvironment(bundle);\n"
            "    }\n"
            "  }\n"
        )
        text = text[: brace + 1] + insert + text[brace + 1 :]
path.write_text(text)
print("wired ApplyBundledPythonEnvironment into my_application.cc")
PY
  fi
fi

# Ensure tunebag_python_environment.cc is listed in linux/CMakeLists.txt sources.
CMAKE="${LINUX_DIR}/CMakeLists.txt"
if [[ -f "${CMAKE}" ]] && [[ -f "${LINUX_DIR}/tunebag_python_environment.cc" ]]; then
  if ! grep -q "tunebag_python_environment.cc" "${CMAKE}"; then
    python3 - "${CMAKE}" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
text = path.read_text()
needle = '"main.cc"'
if needle not in text:
    needle = "main.cc"
if "tunebag_python_environment.cc" in text:
    raise SystemExit(0)
# Insert after main.cc in add_executable list when present.
if '"main.cc"' in text:
    text = text.replace('"main.cc"', '"main.cc"\n  "tunebag_python_environment.cc"', 1)
elif "main.cc" in text:
    text = text.replace("main.cc", "main.cc\n  tunebag_python_environment.cc", 1)
else:
    raise SystemExit("linux/CMakeLists.txt: cannot find main.cc to add python env source")
path.write_text(text)
print("added tunebag_python_environment.cc to linux/CMakeLists.txt")
PY
  fi
fi

echo "Linux shell tree ready."
