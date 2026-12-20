#pragma once

#include <optional>
#include <string>

#include "python_host_bridge.hpp"

namespace tunebag {

enum class BackendKind { Rust, Python };

/// Resolve ``TUNEBAG_CORE_BACKEND`` like macOS ``DeviceCoreBackendSelection``.
/// Unset → Rust when core is linked or ``require_rust``; else Python (dev fallback).
BackendKind resolve_backend(const char* env, bool core_linked,
                            bool require_rust);

/// ``TUNEBAG_REQUIRE_RUST_CORE=1`` (packaging stamps this) or a marker file.
bool packaged_requires_rust();

/// True when the active host is Rust (platform NSD should run).
bool host_is_rust();

/// Select backend once (first call); subsequent calls return the same kind.
BackendKind active_backend();

BridgeStartResult host_start(const std::string& name,
                             const std::optional<std::string>& data_dir,
                             bool origin_fetch);

void host_stop();

bool host_subscribe_notices(NoticeCallback callback, void* ctx,
                            std::string* error);

void host_unsubscribe_notices();

bool host_ping();

BridgeInvokeResult host_invoke(const std::string& method,
                               const std::string& args_json);

/// Desktop full SKU: ``TUNEBAG_ORIGIN_FETCH`` else true.
bool read_origin_fetch_capability();

}  // namespace tunebag
