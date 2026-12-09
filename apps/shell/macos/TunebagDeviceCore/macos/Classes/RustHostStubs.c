#include "TunebagCoreEmbed.h"

#include <stdlib.h>
#include <string.h>

/* Weak stubs so Python-default builds link without libtunebag_core.
 * Linking TUNEBAG_CORE_LIB provides strong definitions that override these. */

static const char *k_stub_error =
    "tunebag-core not linked; set TUNEBAG_CORE_BACKEND=python or build "
    "./scripts/build_tunebag_core.sh and export TUNEBAG_CORE_LIB";

__attribute__((weak)) bool tunebag_core_ensure_initialized(void) {
  return false;
}

__attribute__((weak)) char *tunebag_core_bridge_start(const char *name,
                                                      const char *data_dir,
                                                      bool origin_fetch) {
  (void)name;
  (void)data_dir;
  (void)origin_fetch;
  return NULL;
}

__attribute__((weak)) void tunebag_core_bridge_stop(void) {}

__attribute__((weak)) bool tunebag_core_bridge_ping(void) { return false; }

__attribute__((weak)) char *tunebag_core_bridge_invoke_json(
    const char *method, const char *arguments_json) {
  (void)method;
  (void)arguments_json;
  return NULL;
}

__attribute__((weak)) bool tunebag_core_bridge_subscribe_notices(
    tunebag_core_notice_cb cb, void *ctx) {
  (void)cb;
  (void)ctx;
  return false;
}

__attribute__((weak)) void tunebag_core_bridge_unsubscribe_notices(void) {}

__attribute__((weak)) const char *tunebag_core_last_error(void) {
  return k_stub_error;
}

__attribute__((weak)) void tunebag_core_free_string(char *value) {
  if (value != NULL) {
    free(value);
  }
}
