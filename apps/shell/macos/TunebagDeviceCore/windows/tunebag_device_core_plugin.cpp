#include "tunebag_device_core_plugin.h"

#include <flutter/event_stream_handler_functions.h>
#include <flutter/standard_method_codec.h>

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <optional>
#include <sstream>
#include <string>
#include <vector>

#include "../common/device_core_backend.hpp"

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

std::string json_escape(const std::string& s) {
  std::string out;
  out.reserve(s.size() + 8);
  for (unsigned char c : s) {
    switch (c) {
      case '"':
        out += "\\\"";
        break;
      case '\\':
        out += "\\\\";
        break;
      case '\n':
        out += "\\n";
        break;
      case '\r':
        out += "\\r";
        break;
      case '\t':
        out += "\\t";
        break;
      default:
        if (c < 0x20) {
          char buf[8];
          std::snprintf(buf, sizeof(buf), "\\u%04x", c);
          out += buf;
        } else {
          out.push_back(static_cast<char>(c));
        }
    }
  }
  return out;
}

std::string encode_json_args(const EncodableValue& args);

std::string encode_json_value(const EncodableValue& value) {
  if (std::holds_alternative<std::monostate>(value)) {
    return "null";
  }
  if (const auto* b = std::get_if<bool>(&value)) {
    return *b ? "true" : "false";
  }
  if (const auto* i = std::get_if<int32_t>(&value)) {
    return std::to_string(*i);
  }
  if (const auto* i = std::get_if<int64_t>(&value)) {
    return std::to_string(*i);
  }
  if (const auto* d = std::get_if<double>(&value)) {
    std::ostringstream oss;
    oss.precision(17);
    oss << *d;
    return oss.str();
  }
  if (const auto* s = std::get_if<std::string>(&value)) {
    return "\"" + json_escape(*s) + "\"";
  }
  if (const auto* list = std::get_if<EncodableList>(&value)) {
    std::string out = "[";
    for (size_t i = 0; i < list->size(); ++i) {
      if (i > 0) {
        out += ',';
      }
      out += encode_json_value((*list)[i]);
    }
    out += ']';
    return out;
  }
  if (const auto* map = std::get_if<EncodableMap>(&value)) {
    std::string out = "{";
    bool first = true;
    for (const auto& kv : *map) {
      const auto* key = std::get_if<std::string>(&kv.first);
      if (key == nullptr) {
        continue;
      }
      if (!first) {
        out += ',';
      }
      first = false;
      out += "\"" + json_escape(*key) + "\":" + encode_json_value(kv.second);
    }
    out += '}';
    return out;
  }
  return "null";
}

std::string encode_json_args(const EncodableValue& args) {
  return encode_json_value(args);
}

// Minimal JSON → EncodableValue (objects/arrays/primitives) for host invoke replies.
struct JsonCursor {
  const std::string& s;
  size_t i = 0;
  void skip() {
    while (i < s.size() && std::isspace(static_cast<unsigned char>(s[i]))) {
      ++i;
    }
  }
};

EncodableValue parse_json_value(JsonCursor& c);

std::string parse_json_string(JsonCursor& c) {
  c.skip();
  if (c.i >= c.s.size() || c.s[c.i] != '"') {
    return {};
  }
  ++c.i;
  std::string out;
  while (c.i < c.s.size()) {
    char ch = c.s[c.i++];
    if (ch == '"') {
      break;
    }
    if (ch == '\\' && c.i < c.s.size()) {
      char e = c.s[c.i++];
      switch (e) {
        case '"':
        case '\\':
        case '/':
          out.push_back(e);
          break;
        case 'n':
          out.push_back('\n');
          break;
        case 'r':
          out.push_back('\r');
          break;
        case 't':
          out.push_back('\t');
          break;
        case 'u':
          c.i = (std::min)(c.i + 4, c.s.size());
          out.push_back('?');
          break;
        default:
          out.push_back(e);
          break;
      }
      continue;
    }
    out.push_back(ch);
  }
  return out;
}

EncodableValue parse_json_value(JsonCursor& c) {
  c.skip();
  if (c.i >= c.s.size()) {
    return EncodableValue();
  }
  const char ch = c.s[c.i];
  if (ch == 'n') {
    c.i += 4;
    return EncodableValue();
  }
  if (ch == 't') {
    c.i += 4;
    return EncodableValue(true);
  }
  if (ch == 'f') {
    c.i += 5;
    return EncodableValue(false);
  }
  if (ch == '"') {
    return EncodableValue(parse_json_string(c));
  }
  if (ch == '[') {
    ++c.i;
    EncodableList list;
    c.skip();
    if (c.i < c.s.size() && c.s[c.i] == ']') {
      ++c.i;
      return EncodableValue(list);
    }
    while (c.i < c.s.size()) {
      list.push_back(parse_json_value(c));
      c.skip();
      if (c.i < c.s.size() && c.s[c.i] == ',') {
        ++c.i;
        continue;
      }
      if (c.i < c.s.size() && c.s[c.i] == ']') {
        ++c.i;
      }
      break;
    }
    return EncodableValue(list);
  }
  if (ch == '{') {
    ++c.i;
    EncodableMap map;
    c.skip();
    if (c.i < c.s.size() && c.s[c.i] == '}') {
      ++c.i;
      return EncodableValue(map);
    }
    while (c.i < c.s.size()) {
      std::string key = parse_json_string(c);
      c.skip();
      if (c.i < c.s.size() && c.s[c.i] == ':') {
        ++c.i;
      }
      map[EncodableValue(key)] = parse_json_value(c);
      c.skip();
      if (c.i < c.s.size() && c.s[c.i] == ',') {
        ++c.i;
        continue;
      }
      if (c.i < c.s.size() && c.s[c.i] == '}') {
        ++c.i;
      }
      break;
    }
    return EncodableValue(map);
  }
  // number
  size_t start = c.i;
  if (c.s[c.i] == '-') {
    ++c.i;
  }
  while (c.i < c.s.size() &&
         (std::isdigit(static_cast<unsigned char>(c.s[c.i])) || c.s[c.i] == '.' ||
          c.s[c.i] == 'e' || c.s[c.i] == 'E' || c.s[c.i] == '+' ||
          c.s[c.i] == '-')) {
    ++c.i;
  }
  const std::string num = c.s.substr(start, c.i - start);
  if (num.find('.') != std::string::npos || num.find('e') != std::string::npos ||
      num.find('E') != std::string::npos) {
    return EncodableValue(std::stod(num));
  }
  try {
    long long v = std::stoll(num);
    if (v >= INT32_MIN && v <= INT32_MAX) {
      return EncodableValue(static_cast<int32_t>(v));
    }
    return EncodableValue(static_cast<int64_t>(v));
  } catch (...) {
    return EncodableValue(num);
  }
}

EncodableValue decode_json_value(const std::string& json) {
  JsonCursor c{json, 0};
  return parse_json_value(c);
}

constexpr UINT kNoticeMessage = WM_APP + 0x0B01;
constexpr UINT kBrowseDoneMessage = WM_APP + 0x0B02;

void OnHostNotice(const char* json, void* ctx) {
  static_cast<TunebagDeviceCorePlugin*>(ctx)->EnqueueNotice(json);
}

struct BrowseDonePayload {
  TunebagDeviceCorePlugin* plugin;
  std::vector<tunebag::LanAd> ads;
  // shared_ptr: LanBrowseDone is std::function (must be copyable).
  std::shared_ptr<flutter::MethodResult<EncodableValue>> result;
};

// `start` is already answered, so a failure is only logged.
void WarmBoot() {
  auto invoked = tunebag::host_invoke("warmBoot", "{}");
  if (!invoked.ok) {
    ::OutputDebugStringA(
        ("tunebag warmBoot failed: " + invoked.error + "\n").c_str());
  }
}

}  // namespace

TunebagDeviceCorePlugin::TunebagDeviceCorePlugin(
    flutter::PluginRegistrarWindows* registrar)
    : registrar_(registrar) {
  if (tunebag::host_is_rust()) {
    lan_ = std::make_unique<tunebag::LanDiscovery>();
  }
  window_proc_id_ = registrar_->RegisterTopLevelWindowProcDelegate(
      [this](HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
        return HandleWindowProc(hwnd, message, wparam, lparam);
      });
}

TunebagDeviceCorePlugin::~TunebagDeviceCorePlugin() {
  tunebag::host_unsubscribe_notices();
  if (lan_) {
    lan_->withdraw();
  }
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
  if (message == kBrowseDoneMessage) {
    std::unique_ptr<BrowseDonePayload> payload(
        reinterpret_cast<BrowseDonePayload*>(lparam));
    const std::string args_json =
        tunebag::LanDiscovery::encode_ads_json(payload->ads);
    auto invoked = tunebag::host_invoke("refreshDiscovery", args_json);
    PublishAdvertisement();
    if (!invoked.ok) {
      payload->result->Error("INVOKE_FAILED", invoked.error);
    } else {
      payload->result->Success(decode_json_value(invoked.json_value));
    }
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
  if (!tunebag::host_subscribe_notices(OnHostNotice, this, &error)) {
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
  tunebag::host_unsubscribe_notices();
  {
    std::lock_guard<std::mutex> lock(notice_mutex_);
    notice_hwnd_ = nullptr;
    notice_queue_.clear();
  }
  notice_sink_.reset();
}

void TunebagDeviceCorePlugin::PublishAdvertisement() {
  if (!lan_) {
    return;
  }
  auto invoked = tunebag::host_invoke("discoveryAdvertisement", "{}");
  if (!invoked.ok) {
    return;
  }
  tunebag::LanAd ad;
  if (!tunebag::LanDiscovery::parse_ad_json(invoked.json_value, &ad)) {
    return;
  }
  lan_->advertise(ad);
}

void TunebagDeviceCorePlugin::BrowseThenRefresh(
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  if (!lan_) {
    auto invoked = tunebag::host_invoke("refreshDiscovery", "{}");
    if (!invoked.ok) {
      result->Error("INVOKE_FAILED", invoked.error);
      return;
    }
    result->Success(decode_json_value(invoked.json_value));
    return;
  }
  flutter::FlutterView* view = registrar_->GetView();
  HWND top = view != nullptr ? ::GetAncestor(view->GetNativeWindow(), GA_ROOT)
                             : nullptr;
  auto shared_result =
      std::shared_ptr<flutter::MethodResult<EncodableValue>>(std::move(result));
  lan_->browse([this, top, shared_result](std::vector<tunebag::LanAd> ads) {
    auto* payload =
        new BrowseDonePayload{this, std::move(ads), shared_result};
    if (top != nullptr) {
      ::PostMessage(top, kBrowseDoneMessage, 0,
                    reinterpret_cast<LPARAM>(payload));
    } else {
      std::unique_ptr<BrowseDonePayload> owned(payload);
      const std::string args_json =
          tunebag::LanDiscovery::encode_ads_json(owned->ads);
      auto invoked = tunebag::host_invoke("refreshDiscovery", args_json);
      PublishAdvertisement();
      if (!invoked.ok) {
        owned->result->Error("INVOKE_FAILED", invoked.error);
      } else {
        owned->result->Success(decode_json_value(invoked.json_value));
      }
    }
  });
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
    const bool origin_fetch = tunebag::read_origin_fetch_capability();
    auto started = tunebag::host_start(name, data_dir, origin_fetch);
    if (!started.ok) {
      result->Error("START_FAILED", started.error);
      return;
    }
    device_id_ = started.device_id;
    if (!lan_ && tunebag::host_is_rust()) {
      lan_ = std::make_unique<tunebag::LanDiscovery>();
    }
    PublishAdvertisement();
    // Cold-ready: answer before warm boot. Later calls wait on this thread until
    // warm boot returns.
    result->Success();
    WarmBoot();
    if (lan_) {
      lan_->browse([this](std::vector<tunebag::LanAd> ads) {
        const std::string args_json =
            tunebag::LanDiscovery::encode_ads_json(ads);
        (void)tunebag::host_invoke("refreshDiscovery", args_json);
        PublishAdvertisement();
      });
    }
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
    OnNoticesCancel();
    tunebag::host_stop();
    if (lan_) {
      lan_->withdraw();
      lan_.reset();
    }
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
    result->Success(EncodableValue(tunebag::host_ping()));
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
    if (*bridge_method == "refreshDiscovery" && lan_) {
      BrowseThenRefresh(std::move(result));
      return;
    }
    std::string args_json = "{}";
    auto payload_it = args->find(EncodableValue("args"));
    if (payload_it != args->end()) {
      args_json = encode_json_args(payload_it->second);
    }
    auto invoked = tunebag::host_invoke(*bridge_method, args_json);
    if (!invoked.ok) {
      result->Error("INVOKE_FAILED", invoked.error);
      return;
    }
    if (bridge_method->rfind("pairSession", 0) == 0) {
      PublishAdvertisement();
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
