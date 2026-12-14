#include "tunebag_device_core_plugin.h"

#include <flutter/event_stream_handler_functions.h>
#include <flutter/json_message_codec.h>
#include <flutter/standard_method_codec.h>

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include <optional>
#include <string>
#include <vector>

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

// Posted to the top-level window from the Python mutating thread.
constexpr UINT kNoticeMessage = WM_APP + 0x0B01;

void OnPythonNotice(const char* json, void* ctx) {
  static_cast<TunebagDeviceCorePlugin*>(ctx)->EnqueueNotice(json);
}

}  // namespace

TunebagDeviceCorePlugin::TunebagDeviceCorePlugin(
    flutter::PluginRegistrarWindows* registrar)
    : registrar_(registrar) {
  window_proc_id_ = registrar_->RegisterTopLevelWindowProcDelegate(
      [this](HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
        return HandleWindowProc(hwnd, message, wparam, lparam);
      });
}

TunebagDeviceCorePlugin::~TunebagDeviceCorePlugin() {
  // After this the Python callback is not running and will not fire again.
  tunebag::bridge_unsubscribe_notices();
  registrar_->UnregisterTopLevelWindowProcDelegate(window_proc_id_);
}

void TunebagDeviceCorePlugin::EnqueueNotice(const char* json) {
  HWND hwnd = nullptr;
  {
    std::lock_guard<std::mutex> lock(notice_mutex_);
    notice_queue_.emplace_back(json);
    hwnd = notice_hwnd_;
  }
  if (hwnd != nullptr) {
    ::PostMessage(hwnd, kNoticeMessage, 0, 0);
  }
}

std::optional<LRESULT> TunebagDeviceCorePlugin::HandleWindowProc(
    HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
  if (message == kNoticeMessage) {
    DrainNotices();
    return 0;
  }
  return std::nullopt;
}

void TunebagDeviceCorePlugin::DrainNotices() {
  std::deque<std::string> batch;
  {
    std::lock_guard<std::mutex> lock(notice_mutex_);
    batch.swap(notice_queue_);
  }
  if (notice_sink_ == nullptr) {
    return;
  }
  for (const auto& json : batch) {
    notice_sink_->Success(EncodableValue(json));
  }
}

std::unique_ptr<flutter::StreamHandlerError<EncodableValue>>
TunebagDeviceCorePlugin::OnNoticesListen(
    std::unique_ptr<flutter::EventSink<EncodableValue>>&& events) {
  flutter::FlutterView* view = registrar_->GetView();
  HWND top = view != nullptr ? ::GetAncestor(view->GetNativeWindow(), GA_ROOT)
                             : nullptr;
  if (top == nullptr) {
    return std::make_unique<flutter::StreamHandlerError<EncodableValue>>(
        "NOTICES_FAILED", "no top-level window to marshal notices onto",
        nullptr);
  }
  std::string error;
  if (!tunebag::bridge_subscribe_notices(OnPythonNotice, this, &error)) {
    return std::make_unique<flutter::StreamHandlerError<EncodableValue>>(
        "NOTICES_FAILED", error, nullptr);
  }
  notice_sink_ = std::move(events);
  {
    std::lock_guard<std::mutex> lock(notice_mutex_);
    notice_hwnd_ = top;
  }
  return nullptr;
}

void TunebagDeviceCorePlugin::OnNoticesCancel() {
  tunebag::bridge_unsubscribe_notices();
  {
    std::lock_guard<std::mutex> lock(notice_mutex_);
    notice_hwnd_ = nullptr;
    notice_queue_.clear();
  }
  notice_sink_.reset();
}

void TunebagDeviceCorePlugin::HandleMethodCall(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  const std::string& method = call.method_name();

  if (method == "start") {
    std::string name = "WinBag";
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

  if (method == "systemDeviceName") {
    DWORD size = 0;
    GetComputerNameExA(ComputerNameDnsHostname, nullptr, &size);
    if (size == 0) {
      result->Success();
      return;
    }
    std::vector<char> buf(size);
    if (!GetComputerNameExA(ComputerNameDnsHostname, buf.data(), &size) ||
        size == 0) {
      result->Success();
      return;
    }
    result->Success(EncodableValue(std::string(buf.data(), size)));
    return;
  }

  if (method == "stop") {
    // Ends the host subscription; Dart re-attaches after the next start.
    OnNoticesCancel();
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

  auto plugin = std::make_unique<TunebagDeviceCorePlugin>(registrar);

  channel->SetMethodCallHandler(
      [plugin_pointer = plugin.get()](const auto& call, auto result) {
        plugin_pointer->HandleMethodCall(call, std::move(result));
      });

  // Host→Dart section-id push (ids only; Dart pulls snapshots with ``invoke``).
  auto notices = std::make_unique<flutter::EventChannel<EncodableValue>>(
      registrar->messenger(), "dev.tunebag/device_core/notices",
      &flutter::StandardMethodCodec::GetInstance());
  notices->SetStreamHandler(
      std::make_unique<flutter::StreamHandlerFunctions<EncodableValue>>(
          [plugin_pointer = plugin.get()](
              const EncodableValue* arguments,
              std::unique_ptr<flutter::EventSink<EncodableValue>>&& events) {
            return plugin_pointer->OnNoticesListen(std::move(events));
          },
          [plugin_pointer = plugin.get()](const EncodableValue* arguments)
              -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
            plugin_pointer->OnNoticesCancel();
            return nullptr;
          }));

  registrar->AddPlugin(std::move(plugin));
}