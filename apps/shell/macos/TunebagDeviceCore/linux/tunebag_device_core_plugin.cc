#include "include/tunebag_device_core/tunebag_device_core_plugin.h"

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#include <unistd.h>

#include <cstring>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "../common/python_host_bridge.hpp"

#define TUNEBAG_DEVICE_CORE_PLUGIN(obj)                                     \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), tunebag_device_core_plugin_get_type(),   \
                              TunebagDeviceCorePlugin))

struct _TunebagDeviceCorePlugin {
  GObject parent_instance;
  FlMethodChannel* channel;
  FlEventChannel* notices;
  gboolean notices_listening;  // main thread only
  gchar* device_id;
};

G_DEFINE_TYPE(TunebagDeviceCorePlugin, tunebag_device_core_plugin, g_object_get_type())

static FlValue* fl_value_from_invoke_json(const std::string& json) {
  g_autoptr(FlJsonMethodCodec) codec = fl_json_method_codec_new();
  g_autoptr(GError) error = nullptr;
  FlValue* value = fl_json_method_codec_decode(codec, json.c_str(), &error);
  if (value == nullptr) {
    return fl_value_new_null();
  }
  return value;
}

// --- Host→Dart section-id push (EventChannel dev.tunebag/device_core/notices) ---

namespace {

struct NoticePost {
  TunebagDeviceCorePlugin* plugin;  // owned ref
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

// Python mutating thread (GIL held): copy and hop to the GTK main loop.
void on_python_notice(const char* json, void* ctx) {
  auto* post = new NoticePost{
      TUNEBAG_DEVICE_CORE_PLUGIN(g_object_ref(ctx)), g_strdup(json)};
  g_idle_add(deliver_notice_on_main, post);
}

FlMethodErrorResponse* notices_listen_cb(FlEventChannel* channel, FlValue* args,
                                         gpointer user_data) {
  TunebagDeviceCorePlugin* self = TUNEBAG_DEVICE_CORE_PLUGIN(user_data);
  std::string error;
  if (!tunebag::bridge_subscribe_notices(on_python_notice, self, &error)) {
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
  tunebag::bridge_unsubscribe_notices();
  return nullptr;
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
      if (device_name != nullptr && fl_value_get_type(device_name) == FL_VALUE_TYPE_STRING) {
        name = fl_value_get_string(device_name);
      }
      FlValue* dir = fl_value_lookup_string(args, "dataDir");
      if (dir != nullptr && fl_value_get_type(dir) == FL_VALUE_TYPE_STRING) {
        data_dir = fl_value_get_string(dir);
      }
    }
    auto started = tunebag::bridge_start(name, data_dir);
    if (!started.ok) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "START_FAILED", started.error.c_str(), nullptr));
    } else {
      g_free(self->device_id);
      self->device_id = g_strdup(started.device_id.c_str());
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    }
  } else if (strcmp(method, "systemDeviceName") == 0) {
    std::vector<char> buf(256);
    if (gethostname(buf.data(), buf.size()) == 0) {
      buf[buf.size() - 1] = '\0';
      std::string host(buf.data());
      // Trim trailing dots common on some hosts.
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
    // Ends the host subscription; Dart re-attaches after the next start.
    self->notices_listening = FALSE;
    tunebag::bridge_stop();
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
        fl_method_success_response_new(fl_value_new_bool(tunebag::bridge_ping())));
  } else if (strcmp(method, "invoke") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    const char* bridge_method = nullptr;
    if (fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* method_val = fl_value_lookup_string(args, "method");
      if (method_val != nullptr && fl_value_get_type(method_val) == FL_VALUE_TYPE_STRING) {
        bridge_method = fl_value_get_string(method_val);
      }
    }
    if (bridge_method == nullptr) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "BAD_ARGS", "invoke requires method", nullptr));
    } else {
      gchar* args_json = nullptr;
      FlValue* invoke_args = fl_value_lookup_string(args, "args");
      if (invoke_args != nullptr) {
        g_autoptr(GError) error = nullptr;
        args_json = fl_json_method_codec_encode(fl_json_method_codec_new(),
                                                invoke_args, &error);
      }
      std::string payload = args_json != nullptr ? args_json : "{}";
      g_free(args_json);
      auto invoked = tunebag::bridge_invoke(bridge_method, payload);
      if (!invoked.ok) {
        response = FL_METHOD_RESPONSE(fl_method_error_response_new(
            "INVOKE_FAILED", invoked.error.c_str(), nullptr));
      } else {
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
  tunebag::bridge_unsubscribe_notices();
  g_clear_object(&self->notices);
  g_clear_object(&self->channel);
  g_free(self->device_id);
  self->device_id = nullptr;
  G_OBJECT_CLASS(tunebag_device_core_plugin_parent_class)->dispose(object);
}

static void tunebag_device_core_plugin_class_init(TunebagDeviceCorePluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = tunebag_device_core_plugin_dispose;
}

static void tunebag_device_core_plugin_init(TunebagDeviceCorePlugin* self) {
  self->device_id = nullptr;
  self->notices = nullptr;
  self->notices_listening = FALSE;
}

void tunebag_device_core_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  TunebagDeviceCorePlugin* plugin = TUNEBAG_DEVICE_CORE_PLUGIN(
      g_object_new(tunebag_device_core_plugin_get_type(), nullptr));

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