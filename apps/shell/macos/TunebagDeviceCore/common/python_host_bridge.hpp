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
                               const std::optional<std::string>& data_dir);

void bridge_stop();

bool bridge_ping();

BridgeInvokeResult bridge_invoke(const std::string& method,
                                 const std::string& args_json);

}  // namespace tunebag