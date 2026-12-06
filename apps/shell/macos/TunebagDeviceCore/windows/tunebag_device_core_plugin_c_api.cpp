#include "include/tunebag_device_core/tunebag_device_core_plugin_c_api.h"

#include <flutter/plugin_registrar_windows.h>

#include "tunebag_device_core_plugin.h"

void TunebagDeviceCorePluginRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  TunebagDeviceCorePlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}