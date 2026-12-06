#include "tunebag_device_core_plugin.h"

#include <flutter/json_message_codec.h>
#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

#include "../common/python_host_bridge.hpp"

namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;

std::string encode_json_args(const EncodableValue& args) {
  const auto* codec = flutter::JsonMessageCodec::GetInstance();
  auto bytes = codec->EncodeMessage(args);
  return std::string(bytes.begin(), bytes.end());
}

EncodableValue decode_json_value(const std::string& json) {
  const auto* codec = flutter::JsonMessageCodec::GetInstance();
  std::vector<uint8_t> bytes(json.begin(), json.end());
  auto decoded = codec->DecodeMessage(bytes);
  if (decoded.has_value()) {
    return decoded.value();
  }
  return EncodableValue(json);
}

}  // namespace

TunebagDeviceCorePlugin::TunebagDeviceCorePlugin() = default;
TunebagDeviceCorePlugin::~TunebagDeviceCorePlugin() = default;

void TunebagDeviceCorePlugin::HandleMethodCall(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  const std::string& method = call.method_name();

  if (method == "start") {
    std::string name = "Tunebag";
    std::optional<std::string> data_dir;
    const auto* args = std::get_if<EncodableMap>(call.arguments());
    if (args != nullptr) {
      auto device_it = args->find(EncodableValue("deviceName"));
      if (device_it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&device_it->second)) {
          name = *s;
        }
      }
      auto dir_it = args->find(EncodableValue("dataDir"));
      if (dir_it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&dir_it->second)) {
          data_dir = *s;
        }
      }
    }
    auto started = tunebag::bridge_start(name, data_dir);
    if (!started.ok) {
      result->Error("START_FAILED", started.error);
      return;
    }
    device_id_ = started.device_id;
    result->Success();
    return;
  }

  if (method == "stop") {
    tunebag::bridge_stop();
    device_id_.reset();
    result->Success();
    return;
  }

  if (method == "deviceId") {
    if (!device_id_.has_value()) {
      result->Error("NOT_STARTED", "Device core not started");
      return;
    }
    result->Success(EncodableValue(*device_id_));
    return;
  }

  if (method == "ping") {
    result->Success(EncodableValue(tunebag::bridge_ping()));
    return;
  }

  if (method == "invoke") {
    const auto* args = std::get_if<EncodableMap>(call.arguments());
    if (args == nullptr) {
      result->Error("BAD_ARGS", "invoke requires method");
      return;
    }
    auto method_it = args->find(EncodableValue("method"));
    if (method_it == args->end()) {
      result->Error("BAD_ARGS", "invoke requires method");
      return;
    }
    const auto* bridge_method = std::get_if<std::string>(&method_it->second);
    if (bridge_method == nullptr) {
      result->Error("BAD_ARGS", "invoke requires method");
      return;
    }
    std::string args_json = "{}";
    auto payload_it = args->find(EncodableValue("args"));
    if (payload_it != args->end()) {
      args_json = encode_json_args(payload_it->second);
    }
    auto invoked = tunebag::bridge_invoke(*bridge_method, args_json);
    if (!invoked.ok) {
      result->Error("INVOKE_FAILED", invoked.error);
      return;
    }
    result->Success(decode_json_value(invoked.json_value));
    return;
  }

  result->NotImplemented();
}

void TunebagDeviceCorePlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar) {
  auto channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      registrar->messenger(), "dev.tunebag/device_core",
      &flutter::StandardMethodCodec::GetInstance());

  auto plugin = std::make_unique<TunebagDeviceCorePlugin>();

  channel->SetMethodCallHandler(
      [plugin_pointer = plugin.get()](const auto& call, auto result) {
        plugin_pointer->HandleMethodCall(call, std::move(result));
      });

  registrar->AddPlugin(std::move(plugin));
}