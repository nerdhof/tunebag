#include "lan_discovery.hpp"

#include <cctype>
#include <cstdio>
#include <sstream>

namespace tunebag {
namespace {

std::string json_escape(const std::string& s) {
  std::string out;
  out.reserve(s.size() + 8);
  for (unsigned char c : s) {
    switch (c) {
      case '"':
        out += "\\\"";
        break;
      case '\\':
        out += "\\\\";
        break;
      case '\n':
        out += "\\n";
        break;
      case '\r':
        out += "\\r";
        break;
      case '\t':
        out += "\\t";
        break;
      default:
        if (c < 0x20) {
          char buf[8];
          std::snprintf(buf, sizeof(buf), "\\u%04x", c);
          out += buf;
        } else {
          out.push_back(static_cast<char>(c));
        }
    }
  }
  return out;
}

std::string extract_string_field(const std::string& json, const char* field) {
  const std::string needle = std::string("\"") + field + "\"";
  auto pos = json.find(needle);
  if (pos == std::string::npos) {
    return {};
  }
  pos = json.find('"', pos + needle.size());
  if (pos == std::string::npos) {
    return {};
  }
  pos++;
  std::string out;
  while (pos < json.size()) {
    char c = json[pos++];
    if (c == '\\' && pos < json.size()) {
      out.push_back(json[pos++]);
      continue;
    }
    if (c == '"') {
      break;
    }
    out.push_back(c);
  }
  return out;
}

}  // namespace

std::string LanDiscovery::encode_ads_json(const std::vector<LanAd>& ads) {
  std::ostringstream oss;
  oss << "{\"ads\":[";
  for (size_t i = 0; i < ads.size(); ++i) {
    if (i > 0) {
      oss << ',';
    }
    const LanAd& ad = ads[i];
    oss << "{\"name\":\"" << json_escape(ad.name) << "\","
        << "\"fingerprint\":\"" << json_escape(ad.fingerprint) << "\","
        << "\"short_code\":\"" << json_escape(ad.fingerprint) << "\","
        << "\"locator\":\"" << json_escape(ad.locator) << "\","
        << "\"pairing\":" << (ad.pairing ? "true" : "false") << '}';
  }
  oss << "]}";
  return oss.str();
}

bool LanDiscovery::parse_ad_json(const std::string& json, LanAd* out) {
  if (out == nullptr) {
    return false;
  }
  out->locator = extract_string_field(json, "locator");
  if (out->locator.empty()) {
    return false;
  }
  out->name = extract_string_field(json, "name");
  out->fingerprint = extract_string_field(json, "fingerprint");
  if (out->fingerprint.empty()) {
    out->fingerprint = extract_string_field(json, "short_code");
  }
  const std::string pairing = extract_string_field(json, "pairing");
  if (pairing == "1" || pairing == "true") {
    out->pairing = true;
  } else {
    // bool without quotes
    out->pairing = json.find("\"pairing\":true") != std::string::npos;
  }
  return true;
}

int LanDiscovery::port_from_locator(const std::string& locator) {
  // https://host:port[/...]
  auto scheme = locator.find("://");
  if (scheme == std::string::npos) {
    return 0;
  }
  auto host_start = scheme + 3;
  auto slash = locator.find('/', host_start);
  auto hostport = slash == std::string::npos
                      ? locator.substr(host_start)
                      : locator.substr(host_start, slash - host_start);
  // strip IPv6 brackets
  auto colon = hostport.rfind(':');
  if (colon == std::string::npos) {
    return 0;
  }
  try {
    return std::stoi(hostport.substr(colon + 1));
  } catch (...) {
    return 0;
  }
}

std::string LanDiscovery::safe_name(const std::string& name) {
  std::string out;
  out.reserve(name.size());
  for (unsigned char c : name) {
    if (std::isalnum(c) || c == '-' || c == '_') {
      out.push_back(static_cast<char>(c));
    } else {
      out.push_back('-');
    }
  }
  while (!out.empty() && out.front() == '-') {
    out.erase(out.begin());
  }
  while (!out.empty() && out.back() == '-') {
    out.pop_back();
  }
  return out.empty() ? "tunebag" : out;
}

}  // namespace tunebag
