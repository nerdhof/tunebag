#pragma once

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Initialize embedded CPython once (idempotent). Reads PYTHONHOME / PYTHONPATH from environ.
bool tunebag_python_ensure_initialized(void);

/// UTF-8 JSON object `{"deviceId","dataDir"}` on success; caller frees with ``tunebag_python_free_string``.
/// On failure returns NULL; see ``tunebag_python_last_error``.
char *tunebag_python_bridge_start(const char *name, const char *data_dir);

void tunebag_python_bridge_stop(void);

bool tunebag_python_bridge_ping(void);

/// ``bridge_invoke_json`` return string (JSON value). Caller frees with ``tunebag_python_free_string``.
char *tunebag_python_bridge_invoke_json(const char *method, const char *arguments_json);

const char *tunebag_python_last_error(void);

void tunebag_python_free_string(char *value);

#ifdef __cplusplus
}
#endif