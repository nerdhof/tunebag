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
bool g_python_rejected = false;
std::string g_python_reject_error;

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

BackendKind resolve_backend(const char* env, bool /*core_linked*/,
                            bool /*require_rust*/) {
  const std::string v = trim_lower(env);
  if (v == "python") {
    // Recorded for host_start; selection itself is always Rust.
    return BackendKind::Rust;
  }
  return BackendKind::Rust;
}

bool packaged_requires_rust() {
  const char* flag = std::getenv("TUNEBAG_REQUIRE_RUST_CORE");
  if (flag != nullptr) {
    const std::string v = trim_lower(flag);
    if (v == "1" || v == "true" || v == "yes") {
      return true;
    }
  }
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
    const char* env = std::getenv("TUNEBAG_CORE_BACKEND");
    if (trim_lower(env) == "python") {
      g_python_rejected = true;
      g_python_reject_error =
          "Python Device core removed; unset TUNEBAG_CORE_BACKEND=python "
          "(Rust is the only host)";
    }
    g_backend_resolved = true;
  }
  return BackendKind::Rust;
}

bool host_is_rust() { return true; }

BridgeStartResult host_start(const std::string& name,
                             const std::optional<std::string>& data_dir,
                             bool origin_fetch) {
  (void)active_backend();
  if (g_python_rejected) {
    BridgeStartResult out;
    out.ok = false;
    out.error = g_python_reject_error;
    return out;
  }
  return rust::bridge_start(name, data_dir, origin_fetch);
}

void host_stop() { rust::bridge_stop(); }

bool host_subscribe_notices(NoticeCallback callback, void* ctx,
                            std::string* error) {
  return rust::bridge_subscribe_notices(callback, ctx, error);
}

void host_unsubscribe_notices() { rust::bridge_unsubscribe_notices(); }

bool host_ping() { return rust::bridge_ping(); }

BridgeInvokeResult host_invoke(const std::string& method,
                               const std::string& args_json) {
  return rust::bridge_invoke(method, args_json);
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
