#pragma once

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// One-time library init (idempotent). No embedded CPython.
bool tunebag_core_ensure_initialized(void);

/// UTF-8 JSON object `{"deviceId","dataDir"}` on success; free with ``tunebag_core_free_string``.
/// Creates Device identity + an empty Event bag when `data_dir` has no bag yet.
/// `origin_fetch` is the Shell/SKU capability flag (restricted = false); it is not read from env
/// and not persisted in the bag.
char *tunebag_core_bridge_start(const char *name, const char *data_dir, bool origin_fetch);

void tunebag_core_bridge_stop(void);

bool tunebag_core_bridge_ping(void);

/// JSON value out; arguments_json may be NULL (treated as `{}`).
char *tunebag_core_bridge_invoke_json(const char *method, const char *arguments_json);

/// Section-notice callback: `json` is `{"section":"<id>"}` (ids only, same shape as the Python embed).
/// Runs on whichever thread mutated the core, never while the core's session lock is held.
/// Copy `json` and hop threads; do not block, and do not call (un)subscribe from inside it.
typedef void (*tunebag_core_notice_cb)(const char *json, void *ctx);

/// Subscribe (single subscriber; a second call replaces the first). Returns false with
/// ``tunebag_core_last_error`` set when no session is started.
bool tunebag_core_bridge_subscribe_notices(tunebag_core_notice_cb cb, void *ctx);

/// Idempotent. When it returns no callback is running and none will fire again, so `ctx` may be
/// freed. ``tunebag_core_bridge_stop`` also unsubscribes.
void tunebag_core_bridge_unsubscribe_notices(void);

const char *tunebag_core_last_error(void);

void tunebag_core_free_string(char *value);

#ifdef __cplusplus
}
#endif