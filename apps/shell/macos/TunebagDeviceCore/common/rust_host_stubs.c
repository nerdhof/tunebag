#include "tunebag_core_embed.h"

#include <stdlib.h>

/* Stubs when TUNEBAG_CORE_LIB is unset (dev flutter run without a built core).
 * Packaged builds link the real cdylib and omit this file. */

static const char *k_stub_error =
    "tunebag-core not linked; set TUNEBAG_CORE_BACKEND=python or build "
    "./scripts/build_tunebag_core.sh and export TUNEBAG_CORE_LIB";

bool tunebag_core_ensure_initialized(void) { return false; }

char *tunebag_core_bridge_start(const char *name, const char *data_dir,
                                bool origin_fetch) {
  (void)name;
  (void)data_dir;
  (void)origin_fetch;
  return NULL;
}

void tunebag_core_bridge_stop(void) {}

bool tunebag_core_bridge_ping(void) { return false; }

char *tunebag_core_bridge_invoke_json(const char *method,
                                      const char *arguments_json) {
  (void)method;
  (void)arguments_json;
  return NULL;
}

bool tunebag_core_bridge_subscribe_notices(tunebag_core_notice_cb cb,
                                           void *ctx) {
  (void)cb;
  (void)ctx;
  return false;
}

void tunebag_core_bridge_unsubscribe_notices(void) {}

const char *tunebag_core_last_error(void) { return k_stub_error; }

void tunebag_core_free_string(char *value) {
  if (value != NULL) {
    free(value);
  }
}
