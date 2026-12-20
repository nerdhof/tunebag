#!/usr/bin/env bash
# Prepare the gitignored Linux Runner tree for packaging / CI:
# flutter create (if needed) → merge linux/overrides into linux/runner.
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

# Flutter 3.16+ places app sources under linux/runner/; older trees used linux/.
RUNNER_DIR="${LINUX_DIR}/runner"
if [[ ! -d "${RUNNER_DIR}" ]]; then
  RUNNER_DIR="${LINUX_DIR}"
fi

echo "Merging linux/overrides → ${RUNNER_DIR#$SHELL_DIR/}…"
if [[ -f "${OVERRIDES}/tunebag_python_environment.cc" ]]; then
  cp -a "${OVERRIDES}/tunebag_python_environment.cc" "${RUNNER_DIR}/"
fi
if [[ -f "${OVERRIDES}/my_application.cc" ]]; then
  cp -a "${OVERRIDES}/my_application.cc" "${RUNNER_DIR}/"
fi

MY_APP="${RUNNER_DIR}/my_application.cc"
ENV_CC="${RUNNER_DIR}/tunebag_python_environment.cc"
if [[ -f "${MY_APP}" ]] && [[ -f "${ENV_CC}" ]]; then
  if ! grep -q "ApplyBundledPythonEnvironment" "${MY_APP}"; then
    python3 - "${MY_APP}" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
text = path.read_text()
decl = (
    "namespace tunebag {\n"
    "void ApplyBundledPythonEnvironment(const std::filesystem::path& bundle_dir);\n"
    "}\n"
)
if "ApplyBundledPythonEnvironment" in text:
    raise SystemExit(0)
if "#include <filesystem>" not in text:
    text = text.replace(
        "#include <flutter_linux/flutter_linux.h>",
        "#include <flutter_linux/flutter_linux.h>\n#include <filesystem>",
        1,
    )
if "namespace tunebag" not in text:
    needle = "G_DEFINE_TYPE"
    idx = text.find(needle)
    if idx < 0:
        raise SystemExit("my_application.cc: cannot find G_DEFINE_TYPE")
    text = text[:idx] + decl + "\n" + text[idx:]
activate = "static void my_application_activate"
idx = text.find(activate)
if idx >= 0:
    brace = text.find("{", idx)
    if brace >= 0 and "ApplyBundledPythonEnvironment" not in text[brace:brace + 400]:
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

# Prefer runner/CMakeLists.txt (Flutter 3.50+), else top-level linux/CMakeLists.txt.
CMAKE="${RUNNER_DIR}/CMakeLists.txt"
if [[ ! -f "${CMAKE}" ]]; then
  CMAKE="${LINUX_DIR}/CMakeLists.txt"
fi
if [[ -f "${CMAKE}" ]] && [[ -f "${ENV_CC}" ]]; then
  if ! grep -q "tunebag_python_environment.cc" "${CMAKE}"; then
    python3 - "${CMAKE}" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
text = path.read_text()
if "tunebag_python_environment.cc" in text:
    raise SystemExit(0)
for needle in ('"main.cc"', '"my_application.cc"', "main.cc", "my_application.cc"):
    if needle in text:
        text = text.replace(needle, f'{needle}\n  "tunebag_python_environment.cc"', 1)
        path.write_text(text)
        print(f"added tunebag_python_environment.cc after {needle}")
        raise SystemExit(0)
raise SystemExit(f"{path}: cannot find main.cc/my_application.cc to add python env source")
PY
  fi
fi

echo "Linux shell tree ready."
