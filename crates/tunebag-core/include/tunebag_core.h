#pragma once

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// One-time library init (idempotent). No embedded CPython.
bool tunebag_core_ensure_initialized(void);

/// UTF-8 JSON object `{"deviceId","dataDir"}` on success; free with ``tunebag_core_free_string``.
char *tunebag_core_bridge_start(const char *name, const char *data_dir);

void tunebag_core_bridge_stop(void);

bool tunebag_core_bridge_ping(void);

/// JSON value out; arguments_json may be NULL (treated as `{}`).
char *tunebag_core_bridge_invoke_json(const char *method, const char *arguments_json);

const char *tunebag_core_last_error(void);

void tunebag_core_free_string(char *value);

#ifdef __cplusplus
}
#endif