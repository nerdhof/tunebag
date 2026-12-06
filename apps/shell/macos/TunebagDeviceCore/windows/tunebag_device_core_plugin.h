#ifndef TUNEBAG_DEVICE_CORE_PLUGIN_H_
#define TUNEBAG_DEVICE_CORE_PLUGIN_H_

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>

#include <memory>
#include <optional>
#include <string>

class TunebagDeviceCorePlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);

  TunebagDeviceCorePlugin();
  ~TunebagDeviceCorePlugin() override;

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  std::optional<std::string> device_id_;
};

#endif  // TUNEBAG_DEVICE_CORE_PLUGIN_H_