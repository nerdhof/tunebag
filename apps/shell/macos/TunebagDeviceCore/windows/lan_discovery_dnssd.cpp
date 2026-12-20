#include "../common/lan_discovery.hpp"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <windns.h>

#include <chrono>
#include <map>
#include <mutex>
#include <thread>
#include <vector>

#pragma comment(lib, "dnsapi.lib")

namespace tunebag {
namespace {

constexpr const wchar_t* kServiceType = L"_tunebag._tcp.local";
constexpr int kBrowseQuietMs = 2500;
constexpr int kBrowseCapMs = 5000;

std::wstring utf8_to_wide(const std::string& s) {
  if (s.empty()) {
    return {};
  }
  int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()),
                              nullptr, 0);
  if (n <= 0) {
    return {};
  }
  std::wstring out(static_cast<size_t>(n), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()),
                      out.data(), n);
  return out;
}

std::string wide_to_utf8(const wchar_t* s) {
  if (s == nullptr || s[0] == L'\0') {
    return {};
  }
  int n = WideCharToMultiByte(CP_UTF8, 0, s, -1, nullptr, 0, nullptr, nullptr);
  if (n <= 1) {
    return {};
  }
  std::string out(static_cast<size_t>(n - 1), '\0');
  WideCharToMultiByte(CP_UTF8, 0, s, -1, out.data(), n, nullptr, nullptr);
  return out;
}

void parse_txt_into(LanAd* ad, PDNS_RECORD records) {
  for (PDNS_RECORD t = records; t != nullptr; t = t->pNext) {
    if (t->wType != DNS_TYPE_TEXT) {
      continue;
    }
    for (DWORD i = 0; i < t->Data.TXT.dwStringCount; ++i) {
      const std::string pair = wide_to_utf8(t->Data.TXT.pStringArray[i]);
      auto eq = pair.find('=');
      if (eq == std::string::npos) {
        continue;
      }
      const std::string key = pair.substr(0, eq);
      const std::string val = pair.substr(eq + 1);
      if (key == "name") {
        ad->name = val;
      } else if (key == "fingerprint" || key == "short_code") {
        ad->fingerprint = val;
      } else if (key == "locator") {
        ad->locator = val;
      } else if (key == "pairing") {
        ad->pairing = val == "1";
      }
    }
  }
  for (PDNS_RECORD t = records; t != nullptr; t = t->pNext) {
    if (t->wType == DNS_TYPE_SRV && ad->locator.empty()) {
      const std::string host = wide_to_utf8(t->Data.SRV.pNameTarget);
      if (!host.empty() && t->Data.SRV.wPort > 0) {
        ad->locator =
            "https://" + host + ":" + std::to_string(t->Data.SRV.wPort);
      }
    }
  }
}

}  // namespace

struct LanDiscovery::Impl {
  std::mutex mu;
  DNS_SERVICE_INSTANCE* instance = nullptr;
  DNS_SERVICE_CANCEL browse_cancel{};
  bool browsing = false;
  std::map<std::string, LanAd> ads;
  LanBrowseDone browse_done;
  int browse_generation = 0;

  ~Impl() {
    withdraw();
    cancel_browse();
  }

  void cancel_browse() {
    if (browsing) {
      DnsServiceBrowseCancel(&browse_cancel);
      browsing = false;
    }
  }

  void withdraw() {
    std::lock_guard<std::mutex> lock(mu);
    if (instance == nullptr) {
      return;
    }
    DNS_SERVICE_REGISTER_REQUEST req{};
    req.Version = DNS_QUERY_REQUEST_VERSION1;
    req.pServiceInstance = instance;
    req.unicastEnabled = FALSE;
    DnsServiceDeRegister(&req, nullptr);
    DnsServiceFreeInstance(instance);
    instance = nullptr;
  }

  void advertise(const LanAd& ad) {
    withdraw();
    const int port = LanDiscovery::port_from_locator(ad.locator);
    if (port <= 0) {
      return;
    }
    const std::string safe = LanDiscovery::safe_name(
        ad.name.empty() ? "tunebag" : ad.name);
    std::wstring instance_name =
        utf8_to_wide(safe) + L"." + kServiceType;

    std::wstring w_name = utf8_to_wide(ad.name);
    std::wstring w_fp = utf8_to_wide(ad.fingerprint);
    std::wstring w_loc = utf8_to_wide(ad.locator);
    std::wstring w_pair = ad.pairing ? L"1" : L"0";

    PWSTR keys[5] = {const_cast<PWSTR>(L"name"),
                     const_cast<PWSTR>(L"fingerprint"),
                     const_cast<PWSTR>(L"short_code"),
                     const_cast<PWSTR>(L"locator"),
                     const_cast<PWSTR>(L"pairing")};
    PWSTR values[5] = {w_name.data(), w_fp.data(), w_fp.data(), w_loc.data(),
                       w_pair.data()};

    PDNS_SERVICE_INSTANCE built = DnsServiceConstructInstance(
        instance_name.c_str(), nullptr, nullptr, nullptr,
        static_cast<WORD>(port), 0, 0, 5, keys, values);
    if (built == nullptr) {
      return;
    }

    DNS_SERVICE_REGISTER_REQUEST req{};
    req.Version = DNS_QUERY_REQUEST_VERSION1;
    req.InterfaceIndex = 0;
    req.pServiceInstance = built;
    req.pRegisterCompletionCallback =
        [](DWORD /*status*/, PVOID /*ctx*/, PDNS_SERVICE_INSTANCE pInstance) {
          if (pInstance != nullptr) {
            DnsServiceFreeInstance(pInstance);
          }
        };
    req.pQueryContext = this;
    req.unicastEnabled = FALSE;

    DNS_STATUS status = DnsServiceRegister(&req, nullptr);
    if (status == DNS_REQUEST_PENDING || status == ERROR_SUCCESS) {
      std::lock_guard<std::mutex> lock(mu);
      instance = built;
    } else {
      DnsServiceFreeInstance(built);
    }
  }

  static void WINAPI browse_callback(DWORD status, PVOID context,
                                     PDNS_RECORD pDnsRecord) {
    auto* self = static_cast<Impl*>(context);
    if (status != ERROR_SUCCESS || pDnsRecord == nullptr) {
      return;
    }
    for (PDNS_RECORD cur = pDnsRecord; cur != nullptr; cur = cur->pNext) {
      if (cur->wType != DNS_TYPE_PTR) {
        continue;
      }
      LanAd ad;
      ad.name = wide_to_utf8(cur->Data.PTR.pNameHost);
      parse_txt_into(&ad, pDnsRecord);
      if (!ad.locator.empty()) {
        std::lock_guard<std::mutex> lock(self->mu);
        self->ads[ad.locator] = ad;
      }
    }
  }

  void finish_browse_locked() {
    if (browse_done == nullptr) {
      return;
    }
    LanBrowseDone done = std::move(browse_done);
    browse_done = nullptr;
    cancel_browse();
    std::vector<LanAd> out;
    out.reserve(ads.size());
    for (const auto& kv : ads) {
      out.push_back(kv.second);
    }
    done(std::move(out));
  }

  void browse(LanBrowseDone done) {
    std::lock_guard<std::mutex> lock(mu);
    browse_generation++;
    const int generation = browse_generation;
    cancel_browse();
    ads.clear();
    browse_done = std::move(done);

    DNS_SERVICE_BROWSE_REQUEST req{};
    req.Version = DNS_QUERY_REQUEST_VERSION1;
    req.InterfaceIndex = 0;
    req.QueryName = const_cast<PWSTR>(kServiceType);
    req.pBrowseCallback = browse_callback;
    req.pQueryContext = this;

    ZeroMemory(&browse_cancel, sizeof(browse_cancel));
    DNS_STATUS status = DnsServiceBrowse(&req, &browse_cancel);
    browsing = (status == DNS_REQUEST_PENDING || status == ERROR_SUCCESS);

    std::thread([this, generation]() {
      std::this_thread::sleep_for(std::chrono::milliseconds(kBrowseQuietMs));
      std::lock_guard<std::mutex> lock(mu);
      if (generation != browse_generation || browse_done == nullptr) {
        return;
      }
      if (ads.empty()) {
        finish_browse_locked();
      }
    }).detach();

    std::thread([this, generation]() {
      std::this_thread::sleep_for(std::chrono::milliseconds(kBrowseCapMs));
      std::lock_guard<std::mutex> lock(mu);
      if (generation != browse_generation || browse_done == nullptr) {
        return;
      }
      finish_browse_locked();
    }).detach();

    if (!browsing) {
      finish_browse_locked();
    }
  }
};

LanDiscovery::LanDiscovery() : impl_(new Impl()) {}
LanDiscovery::~LanDiscovery() { delete impl_; }

void LanDiscovery::advertise(const LanAd& ad) { impl_->advertise(ad); }
void LanDiscovery::withdraw() { impl_->withdraw(); }
void LanDiscovery::browse(LanBrowseDone done) {
  impl_->browse(std::move(done));
}

}  // namespace tunebag
