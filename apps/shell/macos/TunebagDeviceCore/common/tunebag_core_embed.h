#pragma once

/// C ABI for ``libtunebag_core`` (mirrors ``crates/tunebag-core/include/tunebag_core.h``).
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

bool tunebag_core_ensure_initialized(void);

char *tunebag_core_bridge_start(const char *name, const char *data_dir,
                                bool origin_fetch);

void tunebag_core_bridge_stop(void);

bool tunebag_core_bridge_ping(void);

char *tunebag_core_bridge_invoke_json(const char *method,
                                      const char *arguments_json);

typedef void (*tunebag_core_notice_cb)(const char *json, void *ctx);

bool tunebag_core_bridge_subscribe_notices(tunebag_core_notice_cb cb,
                                           void *ctx);

void tunebag_core_bridge_unsubscribe_notices(void);

const char *tunebag_core_last_error(void);

void tunebag_core_free_string(char *value);

#ifdef __cplusplus
}
#endif
