#pragma once

#include <functional>
#include <map>
#include <string>
#include <vector>

namespace tunebag {

/// One DNS-SD ad (wire parity with macOS ``TunebagLanDiscovery`` / Python zeroconf).
struct LanAd {
  std::string name;
  std::string fingerprint;
  std::string locator;
  bool pairing = false;
};

using LanBrowseDone = std::function<void(std::vector<LanAd>)>;

/// Platform DNS-SD for ``_tunebag._tcp`` (Avahi on Linux, Win32 DNS-SD on Windows).
class LanDiscovery {
 public:
  LanDiscovery();
  ~LanDiscovery();

  LanDiscovery(const LanDiscovery&) = delete;
  LanDiscovery& operator=(const LanDiscovery&) = delete;

  void advertise(const LanAd& ad);
  void withdraw();

  /// Browse until quiet/cap, then invoke ``done`` on the calling/platform thread
  /// that the implementation chooses (GTK main / UI thread preferred).
  void browse(LanBrowseDone done);

  static std::string encode_ads_json(const std::vector<LanAd>& ads);
  static bool parse_ad_json(const std::string& json, LanAd* out);
  static int port_from_locator(const std::string& locator);
  static std::string safe_name(const std::string& name);

 private:
  struct Impl;
  Impl* impl_;
};

}  // namespace tunebag
