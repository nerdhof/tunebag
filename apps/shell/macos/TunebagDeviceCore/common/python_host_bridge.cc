#include "python_host_bridge.hpp"

#include <cstring>

#include "PythonEmbed.h"

namespace tunebag {
namespace {

std::string extract_json_string_field(const char* json, const char* field) {
  if (json == nullptr) {
    return {};
  }
  std::string needle = std::string("\"") + field + "\"";
  const char* pos = std::strstr(json, needle.c_str());
  if (pos == nullptr) {
    return {};
  }
  pos = std::strchr(pos + needle.size(), '"');
  if (pos == nullptr) {
    return {};
  }
  pos++;
  const char* end = std::strchr(pos, '"');
  if (end == nullptr) {
    return {};
  }
  return std::string(pos, static_cast<size_t>(end - pos));
}

}  // namespace

BridgeStartResult bridge_start(const std::string& name,
                               const std::optional<std::string>& data_dir,
                               bool origin_fetch) {
  BridgeStartResult result;
  if (!tunebag_python_ensure_initialized()) {
    result.error = tunebag_python_last_error();
    return result;
  }
  const char* dir = data_dir.has_value() ? data_dir->c_str() : nullptr;
  char* json = tunebag_python_bridge_start(name.c_str(), dir, origin_fetch);
  if (json == nullptr) {
    result.error = tunebag_python_last_error();
    return result;
  }
  result.device_id = extract_json_string_field(json, "deviceId");
  tunebag_python_free_string(json);
  if (result.device_id.empty()) {
    result.error = "bridge_start missing deviceId";
    return result;
  }
  result.ok = true;
  return result;
}

void bridge_stop() {
  tunebag_python_bridge_unsubscribe_notices();
  tunebag_python_bridge_stop();
}

bool bridge_subscribe_notices(NoticeCallback callback, void* ctx,
                              std::string* error) {
  if (tunebag_python_bridge_subscribe_notices(callback, ctx)) {
    return true;
  }
  if (error != nullptr) {
    *error = tunebag_python_last_error();
  }
  return false;
}

void bridge_unsubscribe_notices() {
  tunebag_python_bridge_unsubscribe_notices();
}

bool bridge_ping() { return tunebag_python_bridge_ping(); }

BridgeInvokeResult bridge_invoke(const std::string& method,
                                 const std::string& args_json) {
  BridgeInvokeResult result;
  if (!tunebag_python_ensure_initialized()) {
    result.error = tunebag_python_last_error();
    return result;
  }
  char* json = tunebag_python_bridge_invoke_json(method.c_str(), args_json.c_str());
  if (json == nullptr) {
    result.error = tunebag_python_last_error();
    return result;
  }
  result.json_value.assign(json);
  tunebag_python_free_string(json);
  result.ok = true;
  return result;
}

}  // namespace tunebag