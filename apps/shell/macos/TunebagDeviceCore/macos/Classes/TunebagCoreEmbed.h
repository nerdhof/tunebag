#pragma once

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

bool tunebag_core_ensure_initialized(void);
char *tunebag_core_bridge_start(const char *name, const char *data_dir, bool origin_fetch);
void tunebag_core_bridge_stop(void);
bool tunebag_core_bridge_ping(void);
char *tunebag_core_bridge_invoke_json(const char *method, const char *arguments_json);
const char *tunebag_core_last_error(void);
void tunebag_core_free_string(char *value);

#ifdef __cplusplus
}
#endif