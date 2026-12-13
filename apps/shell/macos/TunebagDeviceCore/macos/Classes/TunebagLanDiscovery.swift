import Foundation

/// macOS DNS-SD for `_tunebag._tcp.` (Python zeroconf `SERVICE_TYPE` without the `.local.` suffix).
final class TunebagLanDiscovery: NSObject, NetServiceDelegate, NetServiceBrowserDelegate {
  static let serviceType = "_tunebag._tcp."
  static let domain = "local."
  private static let browseSeconds: TimeInterval = 2

  private var published: NetService?
  private var browser: NetServiceBrowser?
  private var resolving = [NetService]()
  private var ads = [String: [String: Any]]()
  private var browseDone: (([[String: Any]]) -> Void)?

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
    browser?.stop()
    resolving.removeAll()
    ads.removeAll()
    browseDone = completion
    let browser = NetServiceBrowser()
    browser.includesPeerToPeer = true
    browser.delegate = self
    self.browser = browser
    browser.searchForServices(ofType: Self.serviceType, inDomain: Self.domain)
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.browseSeconds) { [weak self] in
      self?.finishBrowse()
    }
  }

  private func finishBrowse() {
    browser?.stop()
    browser = nil
    resolving.forEach { $0.stop() }
    resolving.removeAll()
    let done = browseDone
    browseDone = nil
    done?(Array(ads.values))
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
    service.delegate = self
    resolving.append(service)
    service.resolve(withTimeout: Self.browseSeconds)
  }

  func netServiceDidResolveAddress(_ sender: NetService) {
    guard let ad = Self.ad(from: sender) else { return }
    if let locator = ad["locator"] as? String {
      ads[locator] = ad
    }
  }

  func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {}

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
    var locator = str("locator")
    if locator.isEmpty, let host = service.hostName, service.port > 0 {
      locator = "https://\(host):\(service.port)"
    }
    if locator.isEmpty {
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
