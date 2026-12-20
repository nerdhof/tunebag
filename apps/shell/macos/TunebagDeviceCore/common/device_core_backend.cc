#include "device_core_backend.hpp"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>

#include "rust_host_bridge.hpp"

namespace tunebag {
namespace {

std::mutex g_backend_mu;
bool g_backend_resolved = false;
BackendKind g_backend = BackendKind::Python;

std::string trim_lower(const char* env) {
  if (env == nullptr) {
    return {};
  }
  std::string s(env);
  while (!s.empty() && (s.front() == ' ' || s.front() == '\t')) {
    s.erase(s.begin());
  }
  while (!s.empty() && (s.back() == ' ' || s.back() == '\t' || s.back() == '\n' ||
                        s.back() == '\r')) {
    s.pop_back();
  }
  for (char& c : s) {
    if (c >= 'A' && c <= 'Z') {
      c = static_cast<char>(c - 'A' + 'a');
    }
  }
  return s;
}

}  // namespace

BackendKind resolve_backend(const char* env, bool core_linked,
                            bool require_rust) {
  const std::string v = trim_lower(env);
  if (v == "python") {
    return BackendKind::Python;
  }
  if (v == "rust") {
    return BackendKind::Rust;
  }
  return (require_rust || core_linked) ? BackendKind::Rust : BackendKind::Python;
}

bool packaged_requires_rust() {
  const char* flag = std::getenv("TUNEBAG_REQUIRE_RUST_CORE");
  if (flag != nullptr) {
    const std::string v = trim_lower(flag);
    if (v == "1" || v == "true" || v == "yes") {
      return true;
    }
  }
  // Packaged archives also drop data/tunebag/require_rust_core next to the bundle.
  // Best-effort: relative paths from CWD (launcher usually starts in the bundle).
  FILE* f = std::fopen("data/tunebag/require_rust_core", "r");
  if (f == nullptr) {
    f = std::fopen("data/require_rust_core", "r");
  }
  if (f != nullptr) {
    std::fclose(f);
    return true;
  }
  return false;
}

BackendKind active_backend() {
  std::lock_guard<std::mutex> lock(g_backend_mu);
  if (!g_backend_resolved) {
    g_backend = resolve_backend(std::getenv("TUNEBAG_CORE_BACKEND"),
                                rust::core_linked(), packaged_requires_rust());
    g_backend_resolved = true;
  }
  return g_backend;
}

bool host_is_rust() { return active_backend() == BackendKind::Rust; }

BridgeStartResult host_start(const std::string& name,
                             const std::optional<std::string>& data_dir,
                             bool origin_fetch) {
  if (active_backend() == BackendKind::Rust) {
    return rust::bridge_start(name, data_dir, origin_fetch);
  }
  return bridge_start(name, data_dir, origin_fetch);
}

void host_stop() {
  if (active_backend() == BackendKind::Rust) {
    rust::bridge_stop();
  } else {
    bridge_stop();
  }
}

bool host_subscribe_notices(NoticeCallback callback, void* ctx,
                            std::string* error) {
  if (active_backend() == BackendKind::Rust) {
    return rust::bridge_subscribe_notices(callback, ctx, error);
  }
  return bridge_subscribe_notices(callback, ctx, error);
}

void host_unsubscribe_notices() {
  if (active_backend() == BackendKind::Rust) {
    rust::bridge_unsubscribe_notices();
  } else {
    bridge_unsubscribe_notices();
  }
}

bool host_ping() {
  if (active_backend() == BackendKind::Rust) {
    return rust::bridge_ping();
  }
  return bridge_ping();
}

BridgeInvokeResult host_invoke(const std::string& method,
                               const std::string& args_json) {
  if (active_backend() == BackendKind::Rust) {
    return rust::bridge_invoke(method, args_json);
  }
  return bridge_invoke(method, args_json);
}

bool read_origin_fetch_capability() {
  const char* env = std::getenv("TUNEBAG_ORIGIN_FETCH");
  if (env == nullptr) {
    return true;
  }
  const std::string v = trim_lower(env);
  return !(v == "0" || v == "false" || v == "no");
}

}  // namespace tunebag
