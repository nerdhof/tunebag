#pragma once

#include <optional>
#include <string>

#include "python_host_bridge.hpp"

namespace tunebag {
namespace rust {

BridgeStartResult bridge_start(const std::string& name,
                               const std::optional<std::string>& data_dir,
                               bool origin_fetch);

void bridge_stop();

bool bridge_subscribe_notices(NoticeCallback callback, void* ctx,
                              std::string* error);

void bridge_unsubscribe_notices();

bool bridge_ping();

BridgeInvokeResult bridge_invoke(const std::string& method,
                                 const std::string& args_json);

/// True when the real ``libtunebag_core`` is linked and init succeeds.
bool core_linked();

}  // namespace rust
}  // namespace tunebag
