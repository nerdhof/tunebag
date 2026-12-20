#include "../common/lan_discovery.hpp"

#include <avahi-client/client.h>
#include <avahi-client/lookup.h>
#include <avahi-client/publish.h>
#include <avahi-common/alternative.h>
#include <avahi-common/error.h>
#include <avahi-common/malloc.h>
#include <avahi-common/simple-watch.h>
#include <avahi-common/thread-watch.h>

#include <chrono>
#include <cstring>
#include <map>
#include <mutex>
#include <thread>

namespace tunebag {
namespace {

constexpr const char* kServiceType = "_tunebag._tcp";
constexpr int kBrowseQuietMs = 2500;
constexpr int kBrowseCapMs = 5000;

std::string txt_get(AvahiStringList* txt, const char* key) {
  AvahiStringList* found = avahi_string_list_find(txt, key);
  if (found == nullptr) {
    return {};
  }
  char* value = nullptr;
  size_t size = 0;
  if (avahi_string_list_get_pair(found, nullptr, &value, &size) < 0 ||
      value == nullptr) {
    return {};
  }
  std::string out(value, size);
  avahi_free(value);
  return out;
}

}  // namespace

struct LanDiscovery::Impl {
  std::mutex mu;
  AvahiThreadedPoll* poll = nullptr;
  AvahiClient* client = nullptr;
  AvahiEntryGroup* group = nullptr;
  std::string published_name;
  int published_port = 0;

  AvahiServiceBrowser* browser = nullptr;
  std::map<std::string, LanAd> ads;
  LanBrowseDone browse_done;
  int browse_generation = 0;
  int pending_resolvers = 0;
  bool browse_all_for_now = false;

  Impl() {
    poll = avahi_threaded_poll_new();
    if (poll == nullptr) {
      return;
    }
    int error = 0;
    client = avahi_client_new(avahi_threaded_poll_get(poll),
                              static_cast<AvahiClientFlags>(0),
                              nullptr, nullptr, &error);
    if (client == nullptr) {
      avahi_threaded_poll_free(poll);
      poll = nullptr;
      return;
    }
    avahi_threaded_poll_start(poll);
  }

  ~Impl() {
    withdraw_locked();
    stop_browse_locked();
    if (poll != nullptr) {
      avahi_threaded_poll_stop(poll);
    }
    if (client != nullptr) {
      avahi_client_free(client);
      client = nullptr;
    }
    if (poll != nullptr) {
      avahi_threaded_poll_free(poll);
      poll = nullptr;
    }
  }

  void withdraw_locked() {
    if (group != nullptr) {
      avahi_entry_group_reset(group);
      avahi_entry_group_free(group);
      group = nullptr;
    }
    published_name.clear();
    published_port = 0;
  }

  void stop_browse_locked() {
    if (browser != nullptr) {
      avahi_service_browser_free(browser);
      browser = nullptr;
    }
    browse_done = nullptr;
    pending_resolvers = 0;
    browse_all_for_now = false;
  }

  static void entry_group_callback(AvahiEntryGroup* g, AvahiEntryGroupState state,
                                   void* userdata) {
    (void)g;
    (void)state;
    (void)userdata;
  }

  void advertise(const LanAd& ad) {
    std::lock_guard<std::mutex> lock(mu);
    if (client == nullptr || poll == nullptr) {
      return;
    }
    const int port = LanDiscovery::port_from_locator(ad.locator);
    if (port <= 0) {
      withdraw_locked();
      return;
    }
    const std::string name = LanDiscovery::safe_name(
        ad.name.empty() ? "tunebag" : ad.name);
    if (group != nullptr && published_port == port && published_name == name) {
      // Update TXT only via reset+readd (Avahi has no partial TXT update helper here).
      withdraw_locked();
    } else {
      withdraw_locked();
    }
    avahi_threaded_poll_lock(poll);
    group = avahi_entry_group_new(client, entry_group_callback, this);
    if (group == nullptr) {
      avahi_threaded_poll_unlock(poll);
      return;
    }
    AvahiStringList* txt = nullptr;
    txt = avahi_string_list_add_pair(txt, "name", ad.name.c_str());
    txt = avahi_string_list_add_pair(txt, "fingerprint", ad.fingerprint.c_str());
    txt = avahi_string_list_add_pair(txt, "short_code", ad.fingerprint.c_str());
    txt = avahi_string_list_add_pair(txt, "locator", ad.locator.c_str());
    txt = avahi_string_list_add_pair(txt, "pairing", ad.pairing ? "1" : "0");
    int ret = avahi_entry_group_add_service_strlst(
        group, AVAHI_IF_UNSPEC, AVAHI_PROTO_UNSPEC,
        static_cast<AvahiPublishFlags>(0), name.c_str(), kServiceType, nullptr,
        nullptr, static_cast<uint16_t>(port), txt);
    avahi_string_list_free(txt);
    if (ret < 0) {
      avahi_entry_group_free(group);
      group = nullptr;
      avahi_threaded_poll_unlock(poll);
      return;
    }
    ret = avahi_entry_group_commit(group);
    if (ret < 0) {
      avahi_entry_group_free(group);
      group = nullptr;
      avahi_threaded_poll_unlock(poll);
      return;
    }
    published_name = name;
    published_port = port;
    avahi_threaded_poll_unlock(poll);
  }

  void withdraw() {
    std::lock_guard<std::mutex> lock(mu);
    if (poll != nullptr) {
      avahi_threaded_poll_lock(poll);
    }
    withdraw_locked();
    if (poll != nullptr) {
      avahi_threaded_poll_unlock(poll);
    }
  }

  static void resolve_callback(AvahiServiceResolver* r, AvahiIfIndex interface,
                               AvahiProtocol protocol, AvahiResolverEvent event,
                               const char* name, const char* type,
                               const char* domain, const char* host_name,
                               const AvahiAddress* address, uint16_t port,
                               AvahiStringList* txt, AvahiLookupResultFlags flags,
                               void* userdata) {
    (void)interface;
    (void)protocol;
    (void)type;
    (void)domain;
    (void)host_name;
    (void)address;
    (void)flags;
    auto* self = static_cast<Impl*>(userdata);
    std::lock_guard<std::mutex> lock(self->mu);
    self->pending_resolvers =
        self->pending_resolvers > 0 ? self->pending_resolvers - 1 : 0;
    if (event == AVAHI_RESOLVER_FOUND && txt != nullptr) {
      LanAd ad;
      ad.name = txt_get(txt, "name");
      if (ad.name.empty() && name != nullptr) {
        ad.name = name;
      }
      ad.fingerprint = txt_get(txt, "fingerprint");
      if (ad.fingerprint.empty()) {
        ad.fingerprint = txt_get(txt, "short_code");
      }
      ad.locator = txt_get(txt, "locator");
      if (ad.locator.empty() && host_name != nullptr && port > 0) {
        ad.locator = std::string("https://") + host_name + ":" +
                     std::to_string(port);
      }
      const std::string pairing = txt_get(txt, "pairing");
      ad.pairing = pairing == "1";
      if (!ad.locator.empty()) {
        self->ads[ad.locator] = ad;
      }
    }
    avahi_service_resolver_free(r);
    self->maybe_finish_browse_locked();
  }

  static void browse_callback(AvahiServiceBrowser* b, AvahiIfIndex interface,
                              AvahiProtocol protocol, AvahiBrowserEvent event,
                              const char* name, const char* type,
                              const char* domain, AvahiLookupResultFlags flags,
                              void* userdata) {
    (void)b;
    (void)flags;
    auto* self = static_cast<Impl*>(userdata);
    std::lock_guard<std::mutex> lock(self->mu);
    if (event == AVAHI_BROWSER_NEW) {
      self->pending_resolvers++;
      if (avahi_service_resolver_new(
              self->client, interface, protocol, name, type, domain,
              AVAHI_PROTO_UNSPEC, static_cast<AvahiLookupFlags>(0),
              resolve_callback, self) == nullptr) {
        self->pending_resolvers--;
      }
    } else if (event == AVAHI_BROWSER_ALL_FOR_NOW ||
               event == AVAHI_BROWSER_CACHE_EXHAUSTED) {
      self->browse_all_for_now = true;
      self->maybe_finish_browse_locked();
    }
  }

  void maybe_finish_browse_locked() {
    if (browse_done == nullptr) {
      return;
    }
    if (!browse_all_for_now || pending_resolvers > 0) {
      return;
    }
    finish_browse_locked();
  }

  void finish_browse_locked() {
    if (browse_done == nullptr) {
      return;
    }
    LanBrowseDone done = std::move(browse_done);
    browse_done = nullptr;
    std::vector<LanAd> out;
    out.reserve(ads.size());
    for (const auto& kv : ads) {
      out.push_back(kv.second);
    }
    if (browser != nullptr) {
      avahi_service_browser_free(browser);
      browser = nullptr;
    }
    pending_resolvers = 0;
    browse_all_for_now = false;
    // Call outside Avahi lock: unlock poll before invoking if held by caller.
    done(std::move(out));
  }

  void browse(LanBrowseDone done) {
    std::lock_guard<std::mutex> lock(mu);
    if (client == nullptr || poll == nullptr) {
      done({});
      return;
    }
    browse_generation++;
    const int generation = browse_generation;
    if (browser != nullptr) {
      avahi_threaded_poll_lock(poll);
      avahi_service_browser_free(browser);
      browser = nullptr;
      avahi_threaded_poll_unlock(poll);
    }
    ads.clear();
    pending_resolvers = 0;
    browse_all_for_now = false;
    browse_done = std::move(done);

    avahi_threaded_poll_lock(poll);
    browser = avahi_service_browser_new(
        client, AVAHI_IF_UNSPEC, AVAHI_PROTO_UNSPEC, kServiceType, nullptr,
        static_cast<AvahiLookupFlags>(0), browse_callback, this);
    avahi_threaded_poll_unlock(poll);
    if (browser == nullptr) {
      LanBrowseDone cb = std::move(browse_done);
      browse_done = nullptr;
      cb({});
      return;
    }

    std::thread([this, generation]() {
      std::this_thread::sleep_for(std::chrono::milliseconds(kBrowseQuietMs));
      std::lock_guard<std::mutex> lock(mu);
      if (generation != browse_generation || browse_done == nullptr) {
        return;
      }
      if (pending_resolvers == 0 && ads.empty()) {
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
