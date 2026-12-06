#include "include/tunebag_device_core/tunebag_device_core_plugin.h"

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

#include <cstring>
#include <memory>
#include <optional>
#include <string>

#include "../common/python_host_bridge.hpp"

#define TUNEBAG_DEVICE_CORE_PLUGIN(obj)                                     \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), tunebag_device_core_plugin_get_type(),   \
                              TunebagDeviceCorePlugin))

struct _TunebagDeviceCorePlugin {
  GObject parent_instance;
  FlMethodChannel* channel;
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

static void tunebag_device_core_plugin_handle_method_call(
    FlMethodChannel* channel,
    FlMethodCall* method_call,
    gpointer user_data) {
  TunebagDeviceCorePlugin* self = TUNEBAG_DEVICE_CORE_PLUGIN(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (strcmp(method, "start") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    std::string name = "Tunebag";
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
  } else if (strcmp(method, "stop") == 0) {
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

  g_object_unref(plugin);
}