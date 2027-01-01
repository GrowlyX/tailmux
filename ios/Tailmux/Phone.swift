import Foundation
import NetworkExtension
import Observation
import TailmuxCore

/// Where the tailnets live.
enum RunMode: String {
    /// tailmux runs on this iPhone, in its VPN.
    case phone
    /// A Mac (or any machine) runs tailmux; the app is its remote.
    case mac
}

/// The phone's own tailmux: the VPN that runs it, or, where there's no
/// VPN (the simulator, or before it's installed), a copy in the app.
@MainActor @Observable
final class Phone {
    private(set) var rules = DemandRules()
    private(set) var onDemand = false
    private(set) var savingRules = false
    var vpnInstalled = false
    var vpnStatus: NEVPNStatus = .invalid
    var vpnError: String?
    /// The VPN can't be installed here (simulator, or no entitlement).
    var vpnUnavailable = false
    var inAppRunning = false
    var inAppError: String?

    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?

    var vpnConnected: Bool { vpnStatus == .connected }

    /// Where the phone's tailmux runs right now.
    var where_: String {
        if vpnInstalled {
            switch vpnStatus {
            case .connected: return "VPN on"
            case .connecting, .reasserting: return "VPN connecting"
            case .disconnecting: return "VPN stopping"
            default: return "VPN off"
            }
        }
        return inAppRunning ? "In the app" : "Stopped"
    }

    // MARK: VPN

    func loadVPN() async {
        do {
            let all = try await NETunnelProviderManager.loadAllFromPreferences()
            manager = all.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Shared.tunnelBundleID }
            vpnInstalled = manager != nil
            watch()
        } catch {
            vpnUnavailable = true
            vpnError = error.localizedDescription
        }
    }

    /// Adds tailmux to Settings › VPN. iOS asks the user to allow it.
    func installVPN() async -> Bool {
        vpnError = nil
        let m = manager ?? NETunnelProviderManager()
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = Shared.tunnelBundleID
        proto.serverAddress = "Every tailnet, at once"
        m.protocolConfiguration = proto
        m.localizedDescription = "tailmux"
        m.isEnabled = true
        do {
            try await m.saveToPreferences()
            try await m.loadFromPreferences()
        } catch {
            vpnError = Phone.describe(error)
            vpnUnavailable = true
            return false
        }
        manager = m
        vpnInstalled = true
        watch()
        // The tunnel and the app can't both run tailmux on the same state.
        stopInApp()
        return true
    }

    func connectVPN() {
        guard let manager else { return }
        vpnError = nil
        stopInApp()
        do {
            try manager.connection.startVPNTunnel(options: ["manual": NSNumber(value: true)])
            UserDefaults.standard.removeObject(forKey: "vpnPaused")
        } catch {
            vpnError = Phone.describe(error)
        }
    }

    func disconnectVPN() {
        guard !savingRules else { return }
        UserDefaults.standard.set(true, forKey: "vpnPaused")
        if onDemand {
            Task {
                await setOnDemand(false)
                if !onDemand { manager?.connection.stopVPNTunnel() }
            }
        } else {
            manager?.connection.stopVPNTunnel()
        }
    }

    func setOnDemand(_ enabled: Bool, rules edited: DemandRules? = nil) async {
        guard let manager, !savingRules else { return }
        savingRules = true
        defer { savingRules = false }
        vpnError = nil
        do {
            var next = edited ?? rules
            next.enabled = enabled
            guard let proto = manager.protocolConfiguration as? NETunnelProviderProtocol else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var config = proto.providerConfiguration ?? [:]
            config["rules"] = try JSONEncoder().encode(next)
            proto.providerConfiguration = config
            manager.protocolConfiguration = proto
            manager.onDemandRules = enabled ? next.vpnRules() : []
            manager.isOnDemandEnabled = enabled
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            watch()
            if onDemand { UserDefaults.standard.removeObject(forKey: "vpnPaused") }
        } catch {
            vpnError = Self.describe(error)
            await loadVPN()
        }
    }

    func removeVPN() async {
        try? await manager?.removeFromPreferences()
        PhoneTransport.session = nil
        manager = nil
        vpnInstalled = false
        vpnStatus = .invalid
    }

    private func watch() {
        onDemand = manager?.isOnDemandEnabled ?? false
        rules = DemandRules.load(manager?.protocolConfiguration)
        rules.enabled = onDemand
        vpnStatus = manager?.connection.status ?? .invalid
        PhoneTransport.session = manager?.connection as? NETunnelProviderSession
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let before = self.vpnStatus
                self.vpnStatus = self.manager?.connection.status ?? .invalid
                if [.connecting, .connected].contains(self.vpnStatus) { self.vpnError = nil }
                if self.vpnStatus == .disconnected, before != .disconnected { self.explainStop() }
            }
        }
    }

    /// Shows why the tunnel stopped, if something went wrong: starting it
    /// only fails later, in the extension.
    private func explainStop() {
        manager?.connection.fetchLastDisconnectError { [weak self] error in
            guard let error else { return }
            let text = error.localizedDescription
            Task { @MainActor in
                if self?.vpnStatus == .disconnected { self?.vpnError = text }
            }
        }
    }

    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NEVPNErrorDomain, let code = NEVPNError.Code(rawValue: ns.code) {
            switch code {
            case .configurationReadWriteFailed, .configurationInvalid:
                return "This build can't add a VPN: it needs the Network Extension entitlement, and the simulator can't run VPNs."
            case .configurationDisabled: return "The VPN is turned off in Settings."
            case .connectionFailed: return "The VPN couldn't start."
            default: break
            }
        }
        return error.localizedDescription
    }

    // MARK: in the app

    /// Runs tailmux inside the app: tailnets work for the app itself (the
    /// Reach tab, the device list) but not for other apps.
    func startInApp() {
        guard !inAppRunning, PhoneConfig.exists else { return }
        inAppError = nil
        DiagnosticLog.open()
        DiagnosticLog.write("app: starting tailmux in the app")
        do { try PhoneConfig.migrate() } catch { inAppError = error.localizedDescription; return }
        let err = Shared.configURL.path.withCString { TailmuxStart(UnsafeMutablePointer(mutating: $0), -1, nil, nil) }
        if let err {
            inAppError = String(cString: err)
            free(err)
            return
        }
        inAppRunning = true
    }

    func stopInApp() {
        guard inAppRunning else { return }
        TailmuxStop()
        inAppRunning = false
    }

    /// Starts tailmux wherever it should run: the VPN if it's installed,
    /// the app otherwise.
    func ensureRunning() {
        guard PhoneConfig.exists else { return }
        if vpnInstalled {
            guard !onDemand, !UserDefaults.standard.bool(forKey: "vpnPaused") else { return }
            if vpnStatus == .disconnected || vpnStatus == .invalid { connectVPN() }
        } else {
            startInApp()
        }
    }

    /// Forgets the phone's tailnets and logins, and the VPN.
    func reset() async {
        stopInApp()
        if onDemand { await setOnDemand(false) }
        manager?.connection.stopVPNTunnel()
        await removeVPN()
        UserDefaults.standard.removeObject(forKey: "vpnPaused")
        PhoneConfig.erase()
    }
}
