#include "include/tunebag_device_core/tunebag_device_core_plugin.h"

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#include <unistd.h>

#include <cstring>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "../common/device_core_backend.hpp"
#include "../common/lan_discovery.hpp"

#define TUNEBAG_DEVICE_CORE_PLUGIN(obj)                                     \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), tunebag_device_core_plugin_get_type(),   \
                              TunebagDeviceCorePlugin))

struct _TunebagDeviceCorePlugin {
  GObject parent_instance;
  FlMethodChannel* channel;
  FlEventChannel* notices;
  gboolean notices_listening;  // main thread only
  gchar* device_id;
  tunebag::LanDiscovery* lan;  // Rust host only
};

G_DEFINE_TYPE(TunebagDeviceCorePlugin, tunebag_device_core_plugin, g_object_get_type())

static FlValue* fl_value_from_invoke_json(const std::string& json) {
  g_autoptr(FlJsonMessageCodec) codec = fl_json_message_codec_new();
  g_autoptr(GError) error = nullptr;
  g_autoptr(GBytes) bytes = g_bytes_new(json.data(), json.size());
  FlValue* value = fl_message_codec_decode_message(
      FL_MESSAGE_CODEC(codec), bytes, &error);
  if (value == nullptr) {
    return fl_value_new_null();
  }
  return value;
}

namespace {

struct NoticePost {
  TunebagDeviceCorePlugin* plugin;
  gchar* json;
};

gboolean deliver_notice_on_main(gpointer data) {
  auto* post = static_cast<NoticePost*>(data);
  TunebagDeviceCorePlugin* self = post->plugin;
  if (self->notices_listening && self->notices != nullptr) {
    g_autoptr(FlValue) event = fl_value_new_string(post->json);
    g_autoptr(GError) error = nullptr;
    fl_event_channel_send(self->notices, event, nullptr, &error);
  }
  g_free(post->json);
  g_object_unref(post->plugin);
  delete post;
  return G_SOURCE_REMOVE;
}

void on_host_notice(const char* json, void* ctx) {
  auto* post = new NoticePost{
      TUNEBAG_DEVICE_CORE_PLUGIN(g_object_ref(ctx)), g_strdup(json)};
  g_idle_add(deliver_notice_on_main, post);
}

FlMethodErrorResponse* notices_listen_cb(FlEventChannel* channel, FlValue* args,
                                         gpointer user_data) {
  TunebagDeviceCorePlugin* self = TUNEBAG_DEVICE_CORE_PLUGIN(user_data);
  std::string error;
  if (!tunebag::host_subscribe_notices(on_host_notice, self, &error)) {
    return fl_method_error_response_new("NOTICES_FAILED", error.c_str(),
                                        nullptr);
  }
  self->notices_listening = TRUE;
  return nullptr;
}

FlMethodErrorResponse* notices_cancel_cb(FlEventChannel* channel, FlValue* args,
                                         gpointer user_data) {
  TunebagDeviceCorePlugin* self = TUNEBAG_DEVICE_CORE_PLUGIN(user_data);
  self->notices_listening = FALSE;
  tunebag::host_unsubscribe_notices();
  return nullptr;
}

// `start` is already answered, so a failure is only logged.
void warm_boot() {
  auto invoked = tunebag::host_invoke("warmBoot", "{}");
  if (!invoked.ok) {
    g_warning("tunebag warmBoot failed: %s", invoked.error.c_str());
  }
}

void publish_advertisement(TunebagDeviceCorePlugin* self) {
  if (self->lan == nullptr) {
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
  self->lan->advertise(ad);
}

struct BrowseComplete {
  TunebagDeviceCorePlugin* plugin;
  FlMethodCall* method_call;
  std::vector<tunebag::LanAd> ads;
};

gboolean browse_complete_on_main(gpointer data) {
  auto* box = static_cast<BrowseComplete*>(data);
  TunebagDeviceCorePlugin* self = box->plugin;
  const std::string args_json =
      tunebag::LanDiscovery::encode_ads_json(box->ads);
  auto invoked = tunebag::host_invoke("refreshDiscovery", args_json);
  publish_advertisement(self);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (!invoked.ok) {
    response = FL_METHOD_RESPONSE(fl_method_error_response_new(
        "INVOKE_FAILED", invoked.error.c_str(), nullptr));
  } else {
    FlValue* value = fl_value_from_invoke_json(invoked.json_value);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(value));
    fl_value_unref(value);
  }
  fl_method_call_respond(box->method_call, response, nullptr);
  g_object_unref(box->method_call);
  g_object_unref(box->plugin);
  delete box;
  return G_SOURCE_REMOVE;
}

void browse_then_refresh(TunebagDeviceCorePlugin* self,
                         FlMethodCall* method_call) {
  if (self->lan == nullptr) {
    auto invoked = tunebag::host_invoke("refreshDiscovery", "{}");
    g_autoptr(FlMethodResponse) response = nullptr;
    if (!invoked.ok) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "INVOKE_FAILED", invoked.error.c_str(), nullptr));
    } else {
      FlValue* value = fl_value_from_invoke_json(invoked.json_value);
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(value));
      fl_value_unref(value);
    }
    fl_method_call_respond(method_call, response, nullptr);
    return;
  }
  g_object_ref(self);
  g_object_ref(method_call);
  self->lan->browse([self, method_call](std::vector<tunebag::LanAd> ads) {
    auto* box = new BrowseComplete{self, method_call, std::move(ads)};
    g_idle_add(browse_complete_on_main, box);
  });
}

}  // namespace

static void tunebag_device_core_plugin_handle_method_call(
    FlMethodChannel* channel,
    FlMethodCall* method_call,
    gpointer user_data) {
  TunebagDeviceCorePlugin* self = TUNEBAG_DEVICE_CORE_PLUGIN(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (strcmp(method, "start") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    std::string name = "TuxBag";
    std::optional<std::string> data_dir;
    if (fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* device_name = fl_value_lookup_string(args, "deviceName");
      if (device_name != nullptr &&
          fl_value_get_type(device_name) == FL_VALUE_TYPE_STRING) {
        name = fl_value_get_string(device_name);
      }
      FlValue* dir = fl_value_lookup_string(args, "dataDir");
      if (dir != nullptr && fl_value_get_type(dir) == FL_VALUE_TYPE_STRING) {
        data_dir = fl_value_get_string(dir);
      }
    }
    const bool origin_fetch = tunebag::read_origin_fetch_capability();
    auto started = tunebag::host_start(name, data_dir, origin_fetch);
    if (!started.ok) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "START_FAILED", started.error.c_str(), nullptr));
    } else {
      g_free(self->device_id);
      self->device_id = g_strdup(started.device_id.c_str());
      if (self->lan == nullptr && tunebag::host_is_rust()) {
        self->lan = new tunebag::LanDiscovery();
      }
      publish_advertisement(self);
      // Cold-ready: answer before warm boot. Later calls wait on this thread until
      // warm boot returns.
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
      fl_method_call_respond(method_call, response, nullptr);
      warm_boot();
      if (self->lan != nullptr) {
        // Fire-and-forget first browse (macOS parity).
        self->lan->browse([self](std::vector<tunebag::LanAd> ads) {
          const std::string args_json =
              tunebag::LanDiscovery::encode_ads_json(ads);
          (void)tunebag::host_invoke("refreshDiscovery", args_json);
          publish_advertisement(self);
        });
      }
      return;
    }
  } else if (strcmp(method, "systemDeviceName") == 0) {
    std::vector<char> buf(256);
    if (gethostname(buf.data(), buf.size()) == 0) {
      buf[buf.size() - 1] = '\0';
      std::string host(buf.data());
      while (!host.empty() && (host.back() == '.' || host.back() == ' ')) {
        host.pop_back();
      }
      if (!host.empty()) {
        response = FL_METHOD_RESPONSE(
            fl_method_success_response_new(fl_value_new_string(host.c_str())));
      } else {
        response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
      }
    } else {
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    }
  } else if (strcmp(method, "stop") == 0) {
    self->notices_listening = FALSE;
    tunebag::host_stop();
    if (self->lan != nullptr) {
      self->lan->withdraw();
      delete self->lan;
      self->lan = nullptr;
    }
    g_free(self->device_id);
    self->device_id = nullptr;
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "deviceId") == 0) {
    if (self->device_id == nullptr) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "NOT_STARTED", "Device core not started", nullptr));
    } else {
      response = FL_METHOD_RESPONSE(
          fl_method_success_response_new(fl_value_new_string(self->device_id)));
    }
  } else if (strcmp(method, "ping") == 0) {
    response = FL_METHOD_RESPONSE(
        fl_method_success_response_new(fl_value_new_bool(tunebag::host_ping())));
  } else if (strcmp(method, "invoke") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    const char* bridge_method = nullptr;
    if (fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* method_val = fl_value_lookup_string(args, "method");
      if (method_val != nullptr &&
          fl_value_get_type(method_val) == FL_VALUE_TYPE_STRING) {
        bridge_method = fl_value_get_string(method_val);
      }
    }
    if (bridge_method == nullptr) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "BAD_ARGS", "invoke requires method", nullptr));
    } else if (strcmp(bridge_method, "refreshDiscovery") == 0 &&
               self->lan != nullptr) {
      browse_then_refresh(self, method_call);
      return;
    } else {
      std::string payload = "{}";
      FlValue* invoke_args = fl_value_lookup_string(args, "args");
      if (invoke_args != nullptr) {
        g_autoptr(GError) error = nullptr;
        g_autoptr(FlJsonMessageCodec) codec = fl_json_message_codec_new();
        g_autoptr(GBytes) encoded = fl_message_codec_encode_message(
            FL_MESSAGE_CODEC(codec), invoke_args, &error);
        if (encoded != nullptr) {
          gsize encoded_len = 0;
          const gchar* data =
              static_cast<const gchar*>(g_bytes_get_data(encoded, &encoded_len));
          if (data != nullptr && encoded_len > 0) {
            payload.assign(data, encoded_len);
          }
        }
      }
      auto invoked = tunebag::host_invoke(bridge_method, payload);
      if (!invoked.ok) {
        response = FL_METHOD_RESPONSE(fl_method_error_response_new(
            "INVOKE_FAILED", invoked.error.c_str(), nullptr));
      } else {
        if (std::strncmp(bridge_method, "pairSession", 11) == 0) {
          publish_advertisement(self);
        }
        FlValue* value = fl_value_from_invoke_json(invoked.json_value);
        response = FL_METHOD_RESPONSE(fl_method_success_response_new(value));
        fl_value_unref(value);
      }
    }
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  fl_method_call_respond(method_call, response, nullptr);
}

static void tunebag_device_core_plugin_dispose(GObject* object) {
  TunebagDeviceCorePlugin* self = TUNEBAG_DEVICE_CORE_PLUGIN(object);
  self->notices_listening = FALSE;
  tunebag::host_unsubscribe_notices();
  if (self->lan != nullptr) {
    self->lan->withdraw();
    delete self->lan;
    self->lan = nullptr;
  }
  g_clear_object(&self->notices);
  g_clear_object(&self->channel);
  g_free(self->device_id);
  self->device_id = nullptr;
  G_OBJECT_CLASS(tunebag_device_core_plugin_parent_class)->dispose(object);
}

static void tunebag_device_core_plugin_class_init(
    TunebagDeviceCorePluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = tunebag_device_core_plugin_dispose;
}

static void tunebag_device_core_plugin_init(TunebagDeviceCorePlugin* self) {
  self->device_id = nullptr;
  self->notices = nullptr;
  self->notices_listening = FALSE;
  self->lan = nullptr;
}

void tunebag_device_core_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  TunebagDeviceCorePlugin* plugin = TUNEBAG_DEVICE_CORE_PLUGIN(
      g_object_new(tunebag_device_core_plugin_get_type(), nullptr));

  if (tunebag::host_is_rust()) {
    plugin->lan = new tunebag::LanDiscovery();
  }

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  plugin->channel = fl_method_channel_new(
      fl_plugin_registrar_get_messenger(registrar),
      "dev.tunebag/device_core",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      plugin->channel,
      tunebag_device_core_plugin_handle_method_call,
      g_object_ref(plugin),
      g_object_unref);

  g_autoptr(FlStandardMethodCodec) notice_codec = fl_standard_method_codec_new();
  plugin->notices = fl_event_channel_new(
      fl_plugin_registrar_get_messenger(registrar),
      "dev.tunebag/device_core/notices",
      FL_METHOD_CODEC(notice_codec));
  fl_event_channel_set_stream_handlers(
      plugin->notices, notices_listen_cb, notices_cancel_cb,
      g_object_ref(plugin), g_object_unref);

  g_object_unref(plugin);
}
