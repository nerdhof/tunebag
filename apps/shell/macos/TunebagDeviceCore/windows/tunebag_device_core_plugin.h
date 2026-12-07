#ifndef TUNEBAG_DEVICE_CORE_PLUGIN_H_
#define TUNEBAG_DEVICE_CORE_PLUGIN_H_

#include <flutter/event_channel.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>

#include <windows.h>

#include <deque>
#include <memory>
#include <mutex>
#include <optional>
#include <string>

class TunebagDeviceCorePlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);

  explicit TunebagDeviceCorePlugin(flutter::PluginRegistrarWindows* registrar);
  ~TunebagDeviceCorePlugin() override;

  /// Python mutating thread (GIL held): queue + PostMessage to the platform thread.
  void EnqueueNotice(const char* json);

 private:
  std::unique_ptr<flutter::StreamHandlerError<flutter::EncodableValue>>
  OnNoticesListen(std::unique_ptr<flutter::EventSink<flutter::EncodableValue>>&&
                      events);
  void OnNoticesCancel();
  std::optional<LRESULT> HandleWindowProc(HWND hwnd, UINT message,
                                          WPARAM wparam, LPARAM lparam);
  void DrainNotices();

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  std::optional<std::string> device_id_;

  flutter::PluginRegistrarWindows* registrar_;
  int window_proc_id_ = -1;
  HWND notice_hwnd_ = nullptr;  // top-level window; set while listening
  std::mutex notice_mutex_;
  std::deque<std::string> notice_queue_;  // guarded by notice_mutex_
  // Platform thread only.
  std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> notice_sink_;
};

#endif  // TUNEBAG_DEVICE_CORE_PLUGIN_H_