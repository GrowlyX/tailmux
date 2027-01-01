import Network
import NetworkExtension
import TailmuxCore

/// The phone's VPN: tailmux runs here, joined to every tailnet, and the
/// tunnel carries what they claim. Everything else stays on the normal
/// network unless an exit node is picked.
final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    // All mutable state below belongs to applyQueue.
    private var rules = DemandRules()
    private var monitor: NWPathMonitor?
    private var pathState = DemandPath()
    private var desired: TunnelSettings?
    private var applied: TunnelSettings?
    private var pending: UUID?
    private var retries = 0
    private var asleep = false
    private var force = false
    private var idleTimer: DispatchSourceTimer?
    /// Looking up a hostname would start the VPN again on this network.
    private var wakes = false
    private let applyQueue = DispatchQueue(label: "tailmux.settings")

    override func startTunnel(options: [String: NSObject]?) async throws {
        DiagnosticLog.open()
        let manual = options?["manual"] as? Bool == true
        DiagnosticLog.write("tunnel: starting (\(manual ? "from the app" : "by iOS"))")
        do {
            // The kill switch's own rule starts this again after it failed, not
            // for a hostname, so what was connected comes back. A paused one
            // has no such rule, and then it is a hostname.
            let again = protocolConfiguration.includeAllNetworks && DemandRules.load(protocolConfiguration).paused != true
            try await start(manual: manual || again)
        } catch {
            DiagnosticLog.write("tunnel: did not start: \(error.localizedDescription)")
            throw error
        }
        DiagnosticLog.write("tunnel: started")
    }

    private func start(manual: Bool) async throws {
        guard PhoneConfig.exists else {
            throw tunnelError("Add a tailnet in the tailmux app first.")
        }
        LogUploads.watch()
        LogUploads.apply()
        try PhoneConfig.migrate()
        // The utun only exists once settings are set. Start with just the
        // fake range; tailmux sends the full set as it learns routes.
        let config = DemandRules.load(protocolConfiguration)
        let initial = Self.initialSettings()
        if config.enabled {
            let domains = Set(config.domains(config.wifi).keys).union(config.domains(config.cellular).keys)
            if !domains.isEmpty {
                let dns = NEDNSSettings(servers: ["198.18.0.53"])
                dns.matchDomains = domains.sorted()
                initial.dnsSettings = dns
            }
        }
        try await setTunnelNetworkSettings(initial)
        let fd = TailmuxFindTunnelFD()
        guard fd >= 0 else { throw tunnelError("Couldn't find the tunnel's file descriptor.") }

        let ready: Bool = await withCheckedContinuation { continuation in
            applyQueue.async { [self] in
                self.rules = config
                let watcher = NWPathMonitor()
                self.monitor = watcher
                watcher.pathUpdateHandler = { [weak self, weak watcher] path in
                    guard let self, let watcher, watcher === self.monitor else { return }
                    let active: DemandPath.Link?
                    if path.status != .satisfied { active = nil }
                    else if path.usesInterfaceType(.wifi) { active = .wifi }
                    else if path.usesInterfaceType(.cellular) { active = .cellular }
                    else { active = .other }
                    let rule = active == .wifi ? config.wifi :
                        (active == .cellular ? config.cellular : DemandRules.Interface())
                    DiagnosticLog.write("tunnel: network is \(active.map { "\($0)" } ?? "offline")")
                    // Only Wi-Fi and cellular have rules that wait for a hostname.
                    self.wakes = config.enabled && (active == .wifi || active == .cellular) && !config.domains(rule).isEmpty
                    let keep = rule.action == .ignore && !config.detect
                    switch self.pathState.update(active, keepSelection: keep) {
                    case .initial:
                        continuation.resume(returning: self.select(rule, offline: active == nil, manual: manual))
                    case .handoff(let firstUsable):
                        guard self.select(rule, offline: false, manual: manual && firstUsable) else {
                            self.fail("Could not apply the network rule.")
                            return
                        }
                        self.repair()
                    case .repair:
                        self.repair()
                    case .unchanged:
                        break
                    }
                }
                watcher.start(queue: self.applyQueue)
            }
        }
        guard ready else {
            applyQueue.sync { clear() }
            throw tunnelError("Could not select tailnets for this network.")
        }
        let me = Unmanaged.passUnretained(self).toOpaque()
        let err = Shared.configURL.path.withCString { path in
            TailmuxStart(UnsafeMutablePointer(mutating: path), fd, { json, ctx in
                guard let json, let ctx else { return }
                let provider = Unmanaged<PacketTunnelProvider>.fromOpaque(ctx).takeUnretainedValue()
                provider.received(String(cString: json))
            }, me)
        }
        if let err {
            applyQueue.sync { clear() }
            defer { free(err) }
            throw tunnelError(String(cString: err))
        }
        if let minutes = config.idle { applyQueue.sync { watchIdle(minutes) } }
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {
        DiagnosticLog.write("tunnel: stopping (reason \(reason.rawValue))")
        applyQueue.sync { clear() }
        TailmuxStop()
    }

    /// Ends the tunnel once nothing has used it for a while. Only where a
    /// hostname starts it again: an Always rule would do so right away.
    private func watchIdle(_ minutes: Int) {
        guard monitor != nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: applyQueue)
        timer.schedule(deadline: .now() + 30, repeating: 30, leeway: .seconds(10))
        timer.setEventHandler { [weak self] in
            guard let self, self.wakes, !self.asleep, TailmuxIdle() >= Double(minutes * 60) else { return }
            DiagnosticLog.write("tunnel: ending: not used for \(minutes) minutes")
            self.end(nil)
        }
        timer.resume()
        idleTimer = timer
    }

    private func clear() {
        idleTimer?.cancel()
        idleTimer = nil
        monitor?.cancel()
        monitor = nil
        pathState = DemandPath()
        pending = nil
        desired = nil
        applied = nil
        retries = 0
        asleep = false
        force = false
    }

    override func sleep() async {
        DiagnosticLog.write("tunnel: device sleeps")
        applyQueue.sync { asleep = true }
    }

    override func wake() {
        applyQueue.async {
            self.asleep = false
            self.repair()
        }
    }

    private func select(_ rule: DemandRules.Interface, offline: Bool, manual: Bool) -> Bool {
        if !rules.enabled { return TailmuxDemand(nil) == 0 }
        let domains = rules.domains(rule)
        var policy: [String: Any] = ["domains": domains]
        if offline || (!manual && (rule.action == .never || !domains.isEmpty)) {
            policy["selected"] = [String]()
        } else if let names = rule.selected {
            policy["selected"] = names.sorted()
        }
        guard let data = try? JSONSerialization.data(withJSONObject: policy) else { return false }
        return String(decoding: data, as: UTF8.self).withCString {
            TailmuxDemand(UnsafeMutablePointer(mutating: $0)) == 0
        }
    }

    private func repair() {
        guard monitor != nil, !asleep else { return }
        TailmuxRepair()
        force = true
        applyLatest()
    }

    private func fail(_ message: String) {
        DiagnosticLog.write("tunnel: ending: \(message)")
        end(tunnelError(message))
    }

    private func end(_ error: NSError?) {
        clear()
        TailmuxStop()
        cancelTunnelWithError(error)
    }

    private func received(_ json: String) {
        applyQueue.async { [weak self] in
            guard let self, self.monitor != nil else { return }
            guard let settings = try? Self.decoder.decode(TunnelSettings.self, from: Data(json.utf8)),
                  !settings.gateway.isEmpty else {
                self.fail("Packet tunnel lost. Reconnect the VPN.")
                return
            }
            self.desired = settings
            self.applyLatest()
        }
    }

    private func applyLatest() {
        guard !asleep, pending == nil, let settings = desired, force || settings != applied else { return }
        force = false
        let id = UUID()
        pending = id
        applyQueue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.pending == id else { return }
            self.fail("Timed out applying VPN settings.")
        }
        setTunnelNetworkSettings(Self.networkSettings(settings)) { [weak self] error in
            self?.applyQueue.async { [weak self] in
                guard let self, self.pending == id else { return }
                self.pending = nil
                if let error {
                    DiagnosticLog.write("tunnel: applying settings failed: \(error.localizedDescription)")
                    guard self.retries < 3 else {
                        self.fail("Could not restore VPN routes and DNS.")
                        return
                    }
                    self.force = true
                    let delay = 1 << self.retries
                    self.retries += 1
                    let ticket = UUID()
                    self.pending = ticket
                    self.applyQueue.asyncAfter(deadline: .now() + .seconds(delay)) { [weak self] in
                        guard let self, self.pending == ticket else { return }
                        self.pending = nil
                        self.applyLatest()
                    }
                    return
                }
                self.applied = settings
                self.retries = 0
                self.applyLatest()
            }
        }
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    /// Must match the defaults of tun.fake_range (198.18.0.0/15).
    static func initialSettings() -> NEPacketTunnelNetworkSettings {
        let s = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        let v4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.255.255.255"])
        v4.includedRoutes = [NEIPv4Route(destinationAddress: "198.18.0.0", subnetMask: "255.254.0.0")]
        s.ipv4Settings = v4
        s.mtu = 1500
        return s
    }

    static func networkSettings(_ t: TunnelSettings) -> NEPacketTunnelNetworkSettings {
        let s = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        s.mtu = NSNumber(value: t.mtu)

        var v4: [NEIPv4Route] = []
        var v6: [NEIPv6Route] = []
        for r in t.routes ?? [] {
            let parts = r.split(separator: "/")
            guard parts.count == 2, let bits = Int(parts[1]) else { continue }
            let addr = String(parts[0])
            if addr.contains(":") {
                v6.append(NEIPv6Route(destinationAddress: addr, networkPrefixLength: NSNumber(value: bits)))
            } else {
                v4.append(NEIPv4Route(destinationAddress: addr, subnetMask: mask(bits)))
            }
        }
        if t.exit {
            // Both families: tun.StartOn counts on IPv6 going in too.
            v4.append(.default())
            v6.append(.default())
        }

        let ip4 = NEIPv4Settings(addresses: [t.gateway], subnetMasks: ["255.255.255.255"])
        ip4.includedRoutes = v4
        s.ipv4Settings = ip4
        if !v6.isEmpty {
            // tailmux answers on any address; this one only gives the
            // interface an IPv6 address so the routes can attach.
            let ip6 = NEIPv6Settings(addresses: ["fd7a:115c:a1e0:ab12::ffff"], networkPrefixLengths: [128])
            ip6.includedRoutes = v6
            s.ipv6Settings = ip6
        }

        guard t.domains?.isEmpty == false else { return s }
        let dns = NEDNSSettings(servers: [t.dns])
        // "." means every name (an exit node is in use); "" is iOS for that.
        dns.matchDomains = (t.domains ?? []).map { $0 == "." ? "" : $0 }
        dns.searchDomains = t.searchDomains
        s.dnsSettings = dns
        return s
    }

    static func mask(_ bits: Int) -> String {
        let m: UInt32 = bits == 0 ? 0 : ~UInt32(0) << (32 - UInt32(bits))
        return [24, 16, 8, 0].map { String((m >> UInt32($0)) & 0xff) }.joined(separator: ".")
    }

    override func handleAppMessage(_ messageData: Data) async -> Data? {
        await PrivateAPI.handle(messageData)
    }

    private func tunnelError(_ msg: String) -> NSError {
        NSError(domain: "tailmux", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
    }
}
