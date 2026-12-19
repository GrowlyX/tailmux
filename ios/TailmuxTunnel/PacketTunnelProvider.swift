import NetworkExtension
import TailmuxCore

/// The phone's VPN: tailmux runs here, joined to every tailnet, and the
/// tunnel carries what they claim. Everything else stays on the normal
/// network unless an exit node is picked.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    override func handleAppMessage(_ messageData: Data) async -> Data? {
        await PrivateAPI.handle(messageData)
    }

    /// Packet tunnels are killed above about 50 MB; leave room for the
    /// Go runtime and the system's own allocations.
    private static let goMemoryLimit: Int64 = 36 << 20

    private var applied: TunnelSettings?
    private let applyQueue = DispatchQueue(label: "tailmux.settings")

    override func startTunnel(options: [String: NSObject]?) async throws {
        guard PhoneConfig.exists else {
            throw tunnelError("Add a tailnet in the tailmux app first.")
        }
        try PhoneConfig.migrate()
        // The utun only exists once settings are set. Start with just the
        // fake range; tailmux sends the full set as it learns routes.
        try await setTunnelNetworkSettings(Self.initialSettings())
        let fd = TailmuxFindTunnelFD()
        guard fd >= 0 else { throw tunnelError("Couldn't find the tunnel's file descriptor.") }

        TailmuxSetMemoryLimit(Self.goMemoryLimit)
        let me = Unmanaged.passUnretained(self).toOpaque()
        let err = Shared.configURL.path.withCString { path in
            TailmuxStart(UnsafeMutablePointer(mutating: path), fd, { json, ctx in
                guard let json, let ctx else { return }
                let provider = Unmanaged<PacketTunnelProvider>.fromOpaque(ctx).takeUnretainedValue()
                provider.received(String(cString: json))
            }, me)
        }
        if let err {
            defer { free(err) }
            throw tunnelError(String(cString: err))
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {
        TailmuxStop()
    }

    override func sleep() async {}
    override func wake() {}

    // MARK: settings

    private func received(_ json: String) {
        guard let s = try? Self.decoder.decode(TunnelSettings.self, from: Data(json.utf8)) else { return }
        // Called on a Go thread. Apply in order, one at a time.
        applyQueue.async { [weak self] in
            guard let self, s != self.applied else { return }
            let done = DispatchSemaphore(value: 0)
            self.setTunnelNetworkSettings(Self.networkSettings(s)) { error in
                if let error { NSLog("tailmux: applying settings: \(error)") } else { self.applied = s }
                done.signal()
            }
            done.wait()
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

    private func tunnelError(_ msg: String) -> NSError {
        NSError(domain: "tailmux", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
    }
}
