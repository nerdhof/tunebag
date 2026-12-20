#pragma once

#include <optional>
#include <string>

namespace tunebag {

struct BridgeStartResult {
  bool ok = false;
  std::string device_id;
  std::string error;
};

struct BridgeInvokeResult {
  bool ok = false;
  std::string json_value;
  std::string error;
};

BridgeStartResult bridge_start(const std::string& name,
                               const std::optional<std::string>& data_dir,
                               bool origin_fetch = true);

void bridge_stop();

/// ``json`` is ``{"section": "<id>"}`` (ids only). Runs on the Python thread that
/// mutated state with the GIL held: copy, hop to the platform thread, return fast.
using NoticeCallback = void (*)(const char* json, void* ctx);

/// One subscriber; replaces the previous. Returns false and sets ``error`` on failure.
bool bridge_subscribe_notices(NoticeCallback callback, void* ctx,
                              std::string* error);

/// Idempotent; after return the callback is not running and will not fire again.
void bridge_unsubscribe_notices();

bool bridge_ping();

BridgeInvokeResult bridge_invoke(const std::string& method,
                                 const std::string& args_json);

}  // namespace tunebag