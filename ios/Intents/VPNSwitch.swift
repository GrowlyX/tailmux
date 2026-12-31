import Foundation
import NetworkExtension

/// Turns the saved VPN on and off outside the app's screens: from the widget,
/// Control Center and Shortcuts.
enum VPNSwitch {
    /// The user turned the VPN off, so opening the app must not start it.
    /// Kept in the app group, since a widget turns it off in its own process.
    static var paused: Bool {
        get { defaults.bool(forKey: "vpnPaused") }
        set { newValue ? defaults.set(true, forKey: "vpnPaused") : defaults.removeObject(forKey: "vpnPaused") }
    }

    private static var defaults: UserDefaults { UserDefaults(suiteName: Shared.appGroup) ?? .standard }

    static func manager() async throws -> NETunnelProviderManager? {
        try await NETunnelProviderManager.loadAllFromPreferences().first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Shared.tunnelBundleID
        }
    }

    static func isOn(_ status: NEVPNStatus?) -> Bool {
        switch status {
        case .connected, .connecting, .reasserting: return true
        default: return false
        }
    }

    static func isOn() async -> Bool { isOn((try? await manager())?.connection.status) }

    /// Returns once the VPN is on or off, or throws what went wrong.
    static func set(_ on: Bool) async throws {
        guard let m = try await manager() else { throw VPNSwitchError.notInstalled }
        paused = !on
        if on {
            // One that is still stopping refuses to start.
            try await wait(m, until: { $0 != .disconnecting })
            if !isOn(m.connection.status) {
                if !m.isEnabled {
                    m.isEnabled = true // another VPN app was chosen since
                    try await m.saveToPreferences()
                    try await m.loadFromPreferences()
                }
                try m.connection.startVPNTunnel(options: ["manual": NSNumber(value: true)])
                // It counts as disconnected until iOS has launched the tunnel.
                try await wait(m, for: 3, until: { $0 != .disconnected })
            }
            // The next step of a shortcut may need it connected.
            try await wait(m, until: { $0 != .connecting })
            guard isOn(m.connection.status) else { throw VPNSwitchError.didNotStart }
            guard m.connection.status != .connecting else { throw VPNSwitchError.tooSlow }
        } else {
            if m.isOnDemandEnabled { try await stopOnDemand(m) } // it would start the VPN again
            m.connection.stopVPNTunnel()
            try await wait(m, until: { $0 == .disconnected || $0 == .invalid })
            guard m.connection.status != .disconnecting else { throw VPNSwitchError.tooSlow }
        }
    }

    private static func stopOnDemand(_ m: NETunnelProviderManager) async throws {
        if let proto = m.protocolConfiguration as? NETunnelProviderProtocol {
            var rules = DemandRules.load(proto)
            rules.enabled = false
            var config = proto.providerConfiguration ?? [:]
            config["rules"] = try JSONEncoder().encode(rules)
            proto.providerConfiguration = config
            m.protocolConfiguration = proto
        }
        m.onDemandRules = []
        m.isOnDemandEnabled = false
        try await m.saveToPreferences()
        try await m.loadFromPreferences()
    }

    /// Gives up quietly: the caller looks at the status, and iOS stops an
    /// intent that takes longer than 30 seconds.
    private static func wait(_ m: NETunnelProviderManager, for seconds: Double = 12, until done: (NEVPNStatus) -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done(m.connection.status), Date() < end { try await Task.sleep(for: .milliseconds(200)) }
    }
}

enum VPNSwitchError: Error, CustomLocalizedStringResourceConvertible {
    case notInstalled, didNotStart, tooSlow, off, unknownTailnet

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notInstalled: return "Open tailmux and install its VPN first."
        case .didNotStart: return "The VPN didn't start. Open tailmux to see why."
        case .tooSlow: return "The VPN is taking long. Open tailmux to see how it goes."
        case .off: return "tailmux's VPN is off."
        case .unknownTailnet: return "tailmux has no tailnet with that name."
        }
    }
}
