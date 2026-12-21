import Darwin
import Foundation

/// macOS DNS-SD for `_tunebag._tcp.` (Python zeroconf `SERVICE_TYPE` without the `.local.` suffix).
final class TunebagLanDiscovery: NSObject, NetServiceDelegate, NetServiceBrowserDelegate {
  static let serviceType = "_tunebag._tcp."
  static let domain = "local."
  /// Empty LAN returns after this. A seen service may still be resolving until `browseCap`.
  private static let browseQuiet: TimeInterval = 2.5
  private static let browseCap: TimeInterval = 5

  private var published: NetService?
  private var browser: NetServiceBrowser?
  private var resolving = [NetService]()
  private var ads = [String: [String: Any]]()
  private var browseDone: (([[String: Any]]) -> Void)?
  private var browseGeneration = 0
  /// Last `didFind` reported `moreComing == false`.
  private var browseIdle = false

  func advertise(_ ad: [String: Any]) {
    let locator = (ad["locator"] as? String) ?? ""
    guard let port = Self.port(from: locator), port > 0 else {
      withdraw()
      return
    }
    let name = Self.safeName((ad["name"] as? String) ?? "tunebag")
    let txt = Self.txtRecord(ad)
    if let published, published.port == port, published.name == name {
      published.setTXTRecord(txt)
      return
    }
    withdraw()
    let service = NetService(domain: Self.domain, type: Self.serviceType, name: name, port: Int32(port))
    service.includesPeerToPeer = true
    service.setTXTRecord(txt)
    service.delegate = self
    service.publish()
    published = service
  }

  func withdraw() {
    published?.stop()
    published = nil
  }

  func browse(completion: @escaping ([[String: Any]]) -> Void) {
    finishBrowse(generation: browseGeneration)
    browseGeneration += 1
    let generation = browseGeneration
    browseIdle = false
    resolving.removeAll()
    ads.removeAll()
    browseDone = completion
    let browser = NetServiceBrowser()
    browser.includesPeerToPeer = true
    browser.delegate = self
    self.browser = browser
    browser.searchForServices(ofType: Self.serviceType, inDomain: Self.domain)
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.browseQuiet) { [weak self] in
      guard let self, generation == self.browseGeneration, self.resolving.isEmpty, self.ads.isEmpty else {
        return
      }
      self.finishBrowse(generation: generation)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.browseCap) { [weak self] in
      self?.finishBrowse(generation: generation)
    }
  }

  private func finishBrowse(generation: Int) {
    guard generation == browseGeneration, browseDone != nil else { return }
    browseGeneration += 1
    browser?.stop()
    browser = nil
    resolving.forEach { $0.stop() }
    resolving.removeAll()
    let done = browseDone
    browseDone = nil
    done?(Array(ads.values))
  }

  /// Finish shortly after the browser goes idle and every resolve has landed.
  private func scheduleSettle(generation: Int) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
      guard let self, generation == self.browseGeneration, self.browseIdle, self.resolving.isEmpty else {
        return
      }
      self.finishBrowse(generation: generation)
    }
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
    service.delegate = self
    resolving.append(service)
    service.resolve(withTimeout: Self.browseCap)
    browseIdle = !moreComing
    if browseIdle {
      scheduleSettle(generation: browseGeneration)
    }
  }

  func netServiceDidResolveAddress(_ sender: NetService) {
    resolving.removeAll { $0 === sender }
    if let ad = Self.ad(from: sender), let locator = ad["locator"] as? String {
      ads[locator] = ad
    }
    if browseIdle {
      scheduleSettle(generation: browseGeneration)
    }
  }

  func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
    resolving.removeAll { $0 === sender }
    if browseIdle {
      scheduleSettle(generation: browseGeneration)
    }
  }

  static func txtRecord(_ ad: [String: Any]) -> Data {
    let fingerprint = (ad["fingerprint"] as? String) ?? (ad["short_code"] as? String) ?? ""
    let pairing = (ad["pairing"] as? Bool) == true
    let dict: [String: Data] = [
      "name": ((ad["name"] as? String) ?? "").data(using: .utf8) ?? Data(),
      "fingerprint": fingerprint.data(using: .utf8) ?? Data(),
      "short_code": fingerprint.data(using: .utf8) ?? Data(),
      "locator": ((ad["locator"] as? String) ?? "").data(using: .utf8) ?? Data(),
      "pairing": (pairing ? "1" : "0").data(using: .utf8) ?? Data(),
    ]
    return NetService.data(fromTXTRecord: dict)
  }

  static func ad(from service: NetService) -> [String: Any]? {
    let txt = NetService.dictionary(fromTXTRecord: service.txtRecordData() ?? Data())
    func str(_ key: String) -> String {
      guard let data = txt[key], let value = String(data: data, encoding: .utf8) else {
        return ""
      }
      return value
    }
    let txtLocator = str("locator")
    let resolvedHost = resolvedIPAddress(from: service)
    let resolvedPort = service.port > 0 ? service.port : nil
    guard let locator = preferredLocator(
      txtLocator: txtLocator, resolvedHost: resolvedHost, resolvedPort: resolvedPort)
    else {
      return nil
    }
    let fingerprint = str("fingerprint").isEmpty ? str("short_code") : str("fingerprint")
    return [
      "name": str("name").isEmpty ? service.name : str("name"),
      "fingerprint": fingerprint,
      "short_code": fingerprint,
      "locator": locator,
      "pairing": str("pairing") == "1",
    ]
  }

  /// Prefer NSD-resolved host:port when TXT locator host disagrees (stale advertise
  /// after WLAN change) or TXT is empty.
  static func preferredLocator(
    txtLocator: String, resolvedHost: String?, resolvedPort: Int?
  ) -> String? {
    let txt = txtLocator.trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if let resolvedHost, !resolvedHost.isEmpty, let resolvedPort, resolvedPort > 0 {
      let host: String
      if resolvedHost.contains(":"), !resolvedHost.hasPrefix("[") {
        host = "[\(resolvedHost)]"
      } else {
        host = resolvedHost
      }
      let fromResolve = "https://\(host):\(resolvedPort)"
      if txt.isEmpty {
        return fromResolve
      }
      let txtHost = URL(string: txt)?.host?
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
      let resolvedNorm = resolvedHost
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
        .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
      let txtNorm = txtHost?.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
      if txtNorm == nil || txtNorm != resolvedNorm {
        return fromResolve
      }
      return txt
    }
    return txt.isEmpty ? nil : txt
  }

  /// IPv4/IPv6 from resolved addresses; prefer numeric over `.local` hostname.
  static func resolvedIPAddress(from service: NetService) -> String? {
    guard let addresses = service.addresses else { return nil }
    for data in addresses {
      var storage = sockaddr_storage()
      data.withUnsafeBytes { raw in
        guard let base = raw.bindMemory(to: sockaddr.self).baseAddress else { return }
        memcpy(&storage, base, min(MemoryLayout<sockaddr_storage>.size, raw.count))
      }
      if storage.ss_family == sa_family_t(AF_INET) {
        var addr = sockaddr_in()
        memcpy(&addr, &storage, MemoryLayout<sockaddr_in>.size)
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var sin = addr.sin_addr
        inet_ntop(AF_INET, &sin, &buf, socklen_t(INET_ADDRSTRLEN))
        let ip = String(cString: buf)
        if !ip.isEmpty, ip != "0.0.0.0" {
          return ip
        }
      } else if storage.ss_family == sa_family_t(AF_INET6) {
        var addr = sockaddr_in6()
        memcpy(&addr, &storage, MemoryLayout<sockaddr_in6>.size)
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        var sin6 = addr.sin6_addr
        inet_ntop(AF_INET6, &sin6, &buf, socklen_t(INET6_ADDRSTRLEN))
        let ip = String(cString: buf)
        if !ip.isEmpty, ip != "::", !ip.hasPrefix("fe80") {
          return ip
        }
      }
    }
    // Fall back to hostname (may be `.local`) when no usable IP.
    if let host = service.hostName, !host.isEmpty {
      return host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
    return nil
  }

  static func port(from locator: String) -> Int32? {
    guard let url = URL(string: locator), let port = url.port else { return nil }
    return Int32(port)
  }

  static func safeName(_ name: String) -> String {
    let mapped = name.map { ch -> Character in
      if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" { return ch }
      return "-"
    }
    let trimmed = String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    return trimmed.isEmpty ? "tunebag" : trimmed
  }
}
