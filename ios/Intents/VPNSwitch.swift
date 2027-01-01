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
                if rules(m).paused == true { try await setRules(m, paused: false) }
                try m.connection.startVPNTunnel(options: ["manual": NSNumber(value: true)])
                // It counts as disconnected until iOS has launched the tunnel.
                try await wait(m, for: 3, until: { $0 != .disconnected })
            }
            // The next step of a shortcut may need it connected.
            try await wait(m, until: { $0 != .connecting })
            guard isOn(m.connection.status) else { throw VPNSwitchError.didNotStart }
            guard m.connection.status != .connecting else { throw VPNSwitchError.tooSlow }
        } else {
            if m.isOnDemandEnabled, rules(m).connects { try await setRules(m, paused: true) } // they would start the VPN again
            m.connection.stopVPNTunnel()
            try await wait(m, until: { $0 == .disconnected || $0 == .invalid })
            guard m.connection.status != .disconnecting else { throw VPNSwitchError.tooSlow }
        }
    }

    private static func rules(_ m: NETunnelProviderManager) -> DemandRules { .load(m.protocolConfiguration) }

    private static func setRules(_ m: NETunnelProviderManager, paused: Bool) async throws {
        guard let proto = m.protocolConfiguration as? NETunnelProviderProtocol else { return }
        var rules = rules(m)
        rules.enabled = true
        rules.paused = paused ? true : nil
        var config = proto.providerConfiguration ?? [:]
        config["rules"] = try JSONEncoder().encode(rules)
        proto.providerConfiguration = config
        m.protocolConfiguration = proto
        m.onDemandRules = rules.vpnRules()
        m.isOnDemandEnabled = true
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
        case .notInstalled: return "Open Tailmux and install its VPN first."
        case .didNotStart: return "The VPN didn't start. Open Tailmux to see why."
        case .tooSlow: return "The VPN is taking long. Open Tailmux to see how it goes."
        case .off: return "Tailmux's VPN is off."
        case .unknownTailnet: return "Tailmux has no tailnet with that name."
        }
    }
}
