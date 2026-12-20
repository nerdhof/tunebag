#pragma once

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Initialize embedded CPython once (idempotent). Reads PYTHONHOME / PYTHONPATH from environ.
bool tunebag_python_ensure_initialized(void);

/// UTF-8 JSON object `{"deviceId","dataDir"}` on success; caller frees with ``tunebag_python_free_string``.
/// On failure returns NULL; see ``tunebag_python_last_error``.
/// ``origin_fetch`` is the Shell/SKU capability flag (ADR-0013).
char *tunebag_python_bridge_start(const char *name, const char *data_dir,
                                  bool origin_fetch);

void tunebag_python_bridge_stop(void);

bool tunebag_python_bridge_ping(void);

/// ``bridge_invoke_json`` return string (JSON value). Caller frees with ``tunebag_python_free_string``.
char *tunebag_python_bridge_invoke_json(const char *method, const char *arguments_json);

/// Host→Dart push seam. ``on_notice`` receives the UTF-8 JSON ``{"section": "<id>"}``
/// (ids only) from ``bridge_subscribe_notices``.
///
/// THREADING: ``on_notice`` runs on whichever Python thread mutated state, with
/// the GIL held. It must copy the string, hop to the platform/UI thread, and
/// return immediately (never block on Python or the platform thread).
typedef void (*tunebag_python_notice_cb)(const char *json, void *ctx);

/// Register one subscriber (replaces any previous one). Requires a started bridge.
/// Returns false on failure; see ``tunebag_python_last_error``.
bool tunebag_python_bridge_subscribe_notices(tunebag_python_notice_cb on_notice, void *ctx);

/// Idempotent. After this returns, ``on_notice`` is not running and never fires again
/// (serialized by the GIL), so the caller may free ``ctx``.
void tunebag_python_bridge_unsubscribe_notices(void);

const char *tunebag_python_last_error(void);

void tunebag_python_free_string(char *value);

#ifdef __cplusplus
}
#endif