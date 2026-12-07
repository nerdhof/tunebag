/* Drives the CPython embed notice seam used by the packaged Shell hosts.
 *
 * Build/run by tests/test_python_embed_notice_push.py. Proves a ViewNoticeBus
 * section id crosses bridge_subscribe_notices -> C trampoline -> host callback
 * as JSON ids only, and that unsubscribe stops delivery.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "PythonEmbed.h"

static int g_count = 0;
static char g_got[16][128];

static void on_notice(const char *json, void *ctx) {
  (void)ctx;
  if (g_count < 16) {
    strncpy(g_got[g_count], json, 127);
    g_got[g_count][127] = '\0';
  }
  g_count++;
}

int main(int argc, char **argv) {
  if (argc < 2) {
    return 64;
  }
  setenv("TUNEBAG_SHELL_SKIP_BACKGROUND", "1", 1);

  if (tunebag_python_bridge_subscribe_notices(on_notice, NULL)) {
    printf("FAIL subscribe before start must fail\n");
    return 1;
  }

  char *started = tunebag_python_bridge_start("embed-harness", argv[1]);
  if (started == NULL) {
    printf("FAIL start: %s\n", tunebag_python_last_error());
    return 2;
  }
  tunebag_python_free_string(started);

  if (!tunebag_python_bridge_subscribe_notices(on_notice, NULL)) {
    printf("FAIL subscribe: %s\n", tunebag_python_last_error());
    return 3;
  }

  char *created =
      tunebag_python_bridge_invoke_json("intentCreate", "{\"name\":\"Embed\"}");
  if (created == NULL) {
    printf("FAIL intentCreate: %s\n", tunebag_python_last_error());
    return 4;
  }
  tunebag_python_free_string(created);

  for (int i = 0; i < g_count && i < 16; i++) {
    printf("NOTICE %s\n", g_got[i]);
  }

  tunebag_python_bridge_unsubscribe_notices();
  int before = g_count;
  created =
      tunebag_python_bridge_invoke_json("intentCreate", "{\"name\":\"After\"}");
  tunebag_python_free_string(created);
  printf("AFTER_UNSUBSCRIBE %d\n", g_count - before);

  tunebag_python_bridge_stop();
  return 0;
}
