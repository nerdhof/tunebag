import FlutterMacOS
import Foundation
import Network

/// macOS MethodChannel bridge to in-process Device core (Python embed or ``libtunebag_core``).
public class TunebagDeviceCorePlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  private var deviceId: String?
  private let hostBridge: DeviceCoreHostBridge
  /// Serial queue for **all** CPython GIL work. Never ``main.sync`` from this
  /// queue (would deadlock with EventChannel ``onListen`` / MethodChannel hops).
  private let hostQueue = DispatchQueue(label: "dev.tunebag.device_core.host")
  /// Only touched on the main (platform) thread.
  private var noticeSink: FlutterEventSink?
  /// Rust host only: Python embed already runs zeroconf when background is on.
  private let lanDiscovery: TunebagLanDiscovery?

  private let pathQueue = DispatchQueue(label: "dev.tunebag.device_core.path")
  private var pathMonitor: NWPathMonitor?
  private var discoveryTick: DispatchSourceTimer?
  private var networkDebounceWork: DispatchWorkItem?
  private var browseInFlight = false
  private var lastPathFingerprint: String?
  private static let discoveryTickMin: TimeInterval = 60
  private static let discoveryTickMax: TimeInterval = 15 * 60
  /// Seconds until next offline tick; doubles after each offline browse, capped.
  private var discoveryBackoffSeconds: TimeInterval =
    TunebagDeviceCorePlugin.discoveryTickMin

  override init() {
    let bridge = DeviceCoreBackend.makeBridge()
    hostBridge = bridge
    lanDiscovery = (bridge is RustHostBridge) ? TunebagLanDiscovery() : nil
    super.init()
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "dev.tunebag/device_core",
      binaryMessenger: registrar.messenger)
    let instance = TunebagDeviceCorePlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)

    // Host→Dart section-id push (ids only; Dart pulls snapshots with ``invoke``).
    let notices = FlutterEventChannel(
      name: "dev.tunebag/device_core/notices",
      binaryMessenger: registrar.messenger)
    notices.setStreamHandler(instance)
  }

  public func onListen(
    withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    noticeSink = events
    // Never hostQueue.sync from main: first-frame tab invokes already occupy
    // that queue (cache/mix snapshots), and sync would freeze the UI thread.
    // Subscribe asynchronously; sink hops stay main-only.
    hostQueue.async { [weak self] in
      guard let self else { return }
      do {
        try self.hostBridge.subscribeNotices { [weak self] json in
          DispatchQueue.main.async { self?.noticeSink?(json) }
        }
      } catch {
        DispatchQueue.main.async {
          self.noticeSink?(
            FlutterError(
              code: "NOTICES_FAILED",
              message: error.localizedDescription,
              details: nil))
          self.noticeSink = nil
        }
      }
    }
    return nil
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    noticeSink = nil
    hostQueue.async { [weak self] in
      self?.hostBridge.unsubscribeNotices()
    }
    return nil
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      start(call: call, result: result)
    case "systemDeviceName":
      let name = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
      result((name?.isEmpty == false) ? name : nil)
    case "stop":
      hostQueue.async { [weak self] in
        guard let self else {
          DispatchQueue.main.async { result(nil) }
          return
        }
        self.stopDiscoveryMaintenance()
        // Ends the host subscription; Dart re-attaches after the next ``start``.
        self.hostBridge.bridgeStop()
        DispatchQueue.main.async {
          self.lanDiscovery?.withdraw()
          self.deviceId = nil
          result(nil)
        }
      }
    case "deviceId":
      if let deviceId {
        result(deviceId)
      } else {
        result(FlutterError(code: "NOT_STARTED", message: "Device core not started", details: nil))
      }
    case "ping":
      hostQueue.async { [weak self] in
        let alive = self?.hostBridge.bridgePing() ?? false
        DispatchQueue.main.async { result(alive) }
      }
    case "invoke":
      invokeBridge(call: call, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func invokeBridge(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any],
          let method = args["method"] as? String else {
      result(FlutterError(code: "BAD_ARGS", message: "invoke requires method", details: nil))
      return
    }
    let payload = args["args"] as? [String: Any]
    if method == "refreshDiscovery", lanDiscovery != nil {
      browseThenRefresh(result: result)
      return
    }
    hostQueue.async { [weak self] in
      guard let self else {
        DispatchQueue.main.async {
          result(FlutterError(code: "GONE", message: "plugin released", details: nil))
        }
        return
      }
      do {
        let value = try self.hostBridge.bridgeInvoke(method: method, args: payload)
        if method.hasPrefix("pairSession") {
          self.publishAdvertisement()
        }
        DispatchQueue.main.async { result(value) }
      } catch {
        DispatchQueue.main.async {
          result(
            FlutterError(
              code: "INVOKE_FAILED",
              message: error.localizedDescription,
              details: nil))
        }
      }
    }
  }

  private func browseThenRefresh(result: @escaping FlutterResult) {
    guard let lanDiscovery else {
      hostQueue.async { [weak self] in
        do {
          let value = try self?.hostBridge.bridgeInvoke(method: "refreshDiscovery", args: nil)
          DispatchQueue.main.async { result(value) }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "INVOKE_FAILED", message: error.localizedDescription, details: nil))
          }
        }
      }
      return
    }
    DispatchQueue.main.async {
      self.browseInFlight = true
      lanDiscovery.browse { ads in
        self.hostQueue.async {
          defer {
            DispatchQueue.main.async { self.browseInFlight = false }
          }
          do {
            let value = try self.hostBridge.bridgeInvoke(
              method: "refreshDiscovery",
              args: ["ads": ads])
            self.publishAdvertisement()
            DispatchQueue.main.async { result(value) }
          } catch {
            DispatchQueue.main.async {
              result(
                FlutterError(
                  code: "INVOKE_FAILED",
                  message: error.localizedDescription,
                  details: nil))
            }
          }
        }
      }
    }
  }

  /// Fire-and-forget browse + republish (start / path change / offline tick).
  private func passiveRediscovery() {
    guard lanDiscovery != nil else { return }
    DispatchQueue.main.async {
      if self.browseInFlight { return }
      self.browseThenRefresh { _ in }
    }
  }

  private func schedulePassiveRediscovery() {
    resetDiscoveryBackoff()
    // Path change: browse soon, and don't leave a long offline backoff pending.
    scheduleDiscoveryTick(after: Self.discoveryTickMin)
    networkDebounceWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      self?.passiveRediscovery()
    }
    networkDebounceWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
  }

  private func resetDiscoveryBackoff() {
    discoveryBackoffSeconds = Self.discoveryTickMin
  }

  private func startDiscoveryMaintenance() {
    stopDiscoveryMaintenance()
    guard lanDiscovery != nil else { return }

    let monitor = NWPathMonitor()
    pathMonitor = monitor
    monitor.pathUpdateHandler = { [weak self] path in
      guard let self else { return }
      let fingerprint = Self.pathFingerprint(path)
      let previous = self.lastPathFingerprint
      self.lastPathFingerprint = fingerprint
      // Skip the first callback (baseline after start); act on later changes.
      guard previous != nil, previous != fingerprint else { return }
      guard path.status == .satisfied else { return }
      self.schedulePassiveRediscovery()
    }
    monitor.start(queue: pathQueue)

    resetDiscoveryBackoff()
    scheduleDiscoveryTick(after: Self.discoveryTickMin)
  }

  private func stopDiscoveryMaintenance() {
    networkDebounceWork?.cancel()
    networkDebounceWork = nil
    pathMonitor?.cancel()
    pathMonitor = nil
    lastPathFingerprint = nil
    discoveryTick?.cancel()
    discoveryTick = nil
    resetDiscoveryBackoff()
  }

  private func scheduleDiscoveryTick(after seconds: TimeInterval) {
    discoveryTick?.cancel()
    let timer = DispatchSource.makeTimerSource(queue: hostQueue)
    timer.schedule(deadline: .now() + max(1, seconds), repeating: .never)
    timer.setEventHandler { [weak self] in
      self?.tickDiscovery()
    }
    timer.resume()
    discoveryTick = timer
  }

  /// Python `tick_discovery`: browse when no trusted Peer is currently live.
  /// While offline, exponential backoff (60s → 15m) so failed meet storms cool down.
  private func tickDiscovery() {
    if browseInFlight {
      scheduleDiscoveryTick(after: discoveryBackoffSeconds)
      return
    }
    if anyTrustedPeerLive() {
      resetDiscoveryBackoff()
      scheduleDiscoveryTick(after: Self.discoveryTickMin)
      return
    }
    DispatchQueue.main.async { [weak self] in
      self?.passiveRediscovery()
    }
    discoveryBackoffSeconds = min(Self.discoveryTickMax, discoveryBackoffSeconds * 2)
    scheduleDiscoveryTick(after: discoveryBackoffSeconds)
  }

  /// Must run on ``hostQueue``.
  private func anyTrustedPeerLive() -> Bool {
    guard
      let snap = try? hostBridge.bridgeInvoke(method: "peersSnapshot", args: nil) as? [String: Any],
      let peers = snap["peers"] as? [[String: Any]]
    else {
      return false
    }
    return peers.contains { ($0["status"] as? String) == "online" }
  }

  private static func pathFingerprint(_ path: NWPath) -> String {
    let ifaces = path.availableInterfaces.map(\.name).sorted().joined(separator: ",")
    return "\(path.status == .satisfied ? "up" : "down")|\(ifaces)|\(path.isExpensive)|\(path.isConstrained)"
  }

  private func publishAdvertisement() {
    guard lanDiscovery != nil else { return }
    do {
      guard let ad = try hostBridge.bridgeInvoke(method: "discoveryAdvertisement", args: nil)
        as? [String: Any]
      else { return }
      DispatchQueue.main.async { self.lanDiscovery?.advertise(ad) }
    } catch {
      // Advertise is best-effort; paste locator still works.
    }
  }

  private func start(call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    let name = (args?["deviceName"] as? String) ?? "MacBag"
    let dataDir = args?["dataDir"] as? String
    let originFetch = Self.readOriginFetchCapability()
    hostQueue.async { [weak self] in
      guard let self else {
        DispatchQueue.main.async {
          result(FlutterError(code: "GONE", message: "plugin released", details: nil))
        }
        return
      }
      do {
        let payload = try self.hostBridge.bridgeStart(name: name, dataDir: dataDir, originFetch: originFetch)
        self.publishAdvertisement()
        DispatchQueue.main.async {
          self.deviceId = payload["deviceId"]
          result(nil)
        }
        // Cold-ready is answered. Warm boot stays in this block, so nothing queued after
        // `start` can run before it.
        self.warmBoot()
        if self.lanDiscovery != nil {
          self.startDiscoveryMaintenance()
          self.browseThenRefresh { _ in }
        }
      } catch {
        DispatchQueue.main.async {
          result(
            FlutterError(
              code: "START_FAILED",
              message: error.localizedDescription,
              details: nil))
        }
      }
    }
  }

  /// Must run on ``hostQueue``. ``start`` is already answered, so a failure is only logged.
  private func warmBoot() {
    do {
      _ = try hostBridge.bridgeInvoke(method: "warmBoot", args: nil)
    } catch {
      NSLog("TunebagDeviceCore warmBoot failed: %@", error.localizedDescription)
    }
  }

  /// Origin download capability for this SKU: Info.plist ``dev.tunebag.origin_fetch`` (restricted
  /// builds set false), else ``TUNEBAG_ORIGIN_FETCH`` for desktop dev runs, else true.
  static func readOriginFetchCapability() -> Bool {
    if let raw = Bundle.main.object(forInfoDictionaryKey: "dev.tunebag.origin_fetch") {
      if let flag = raw as? Bool { return flag }
      if let text = raw as? String { return (text as NSString).boolValue }
    }
    if let env = ProcessInfo.processInfo.environment["TUNEBAG_ORIGIN_FETCH"] {
      let v = env.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      return !(v == "0" || v == "false" || v == "no")
    }
    return true
  }
}
