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

/// ``json`` is ``{"section": "<id>"}`` (ids only). Runs on a host thread: copy,
/// hop to the platform thread, return fast.
using NoticeCallback = void (*)(const char* json, void* ctx);

}  // namespace tunebag
