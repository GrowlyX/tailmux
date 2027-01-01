import Foundation
import NetworkExtension
import Observation
import TailmuxCore
import UIKit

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
    /// iOS starts and stops the VPN by itself. False while another app's VPN
    /// is selected.
    private(set) var onDemand = false
    private(set) var savingRules = false
    var vpnInstalled = false
    var vpnStatus: NEVPNStatus = .invalid
    var vpnError: String?
    /// The VPN can't be installed here (simulator, or no entitlement).
    var vpnUnavailable = false
    var inAppRunning = false
    var inAppError: String?

    private static let vpnName = "Tailmux"

    /// The user wants nothing to go around the exit node. See setBlocking.
    var killSwitch = UserDefaults.standard.bool(forKey: Phone.killSwitchKey) {
        didSet { UserDefaults.standard.set(killSwitch, forKey: Phone.killSwitchKey) }
    }
    /// iOS sends everything into the VPN, or nowhere.
    private(set) var blocking = false
    /// What setBlocking was asked for last. A call that had to wait for
    /// another one gives up when this has changed since.
    private var wantsBlocking = false
    static let killSwitchKey = "killSwitch"

    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?

    var vpnConnected: Bool { vpnStatus == .connected }
    /// On, or about to be.
    var vpnOn: Bool { [.connected, .connecting, .reasserting].contains(vpnStatus) }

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
            manager = try await VPNSwitch.manager()
            vpnInstalled = manager != nil
            watch()
        } catch {
            vpnUnavailable = true
            vpnError = error.localizedDescription
        }
    }

    /// Picks up changes made outside the app.
    func reloadVPN() async {
        guard vpnInstalled, !savingRules else { return }
        await loadVPN()
    }

    /// Adds tailmux to Settings › VPN. iOS asks the user to allow it.
    func installVPN() async -> Bool {
        vpnError = nil
        let m = manager ?? NETunnelProviderManager()
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = Shared.tunnelBundleID
        proto.serverAddress = "Every tailnet, at once"
        m.protocolConfiguration = proto
        m.localizedDescription = Self.vpnName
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
        Task {
            do {
                // iOS has one VPN selected at a time: turning on another
                // app's deselects this one, and it won't start until it is
                // selected again.
                try await manager.loadFromPreferences()
                if !manager.isEnabled || manager.localizedDescription != Self.vpnName {
                    manager.isEnabled = true
                    manager.localizedDescription = Self.vpnName // older versions wrote it in lowercase
                    try await manager.saveToPreferences()
                    try await manager.loadFromPreferences()
                }
                watch() // the rules count again
                if rules.paused == true { await setOnDemand(rules.enabled) }
                try manager.connection.startVPNTunnel(options: ["manual": NSNumber(value: true)])
                VPNSwitch.paused = false
            } catch {
                vpnError = Phone.describe(error)
            }
        }
    }

    func disconnectVPN() {
        guard !savingRules else { return }
        VPNSwitch.paused = true
        // What starts the VPN by itself would do so at once.
        if let manager, manager.isEnabled, manager.isOnDemandEnabled, rules.connects || blocking {
            Task {
                await setOnDemand(rules.enabled, paused: true)
                if vpnError == nil { manager.connection.stopVPNTunnel() }
            }
        } else {
            manager?.connection.stopVPNTunnel()
        }
    }

    /// Paused rules apply again once the user turns the VPN on.
    func setOnDemand(_ enabled: Bool, rules edited: DemandRules? = nil, paused: Bool = false) async {
        guard let manager, !savingRules else { return }
        savingRules = true
        defer { savingRules = false }
        vpnError = nil
        do {
            var next = edited ?? rules
            next.enabled = enabled
            next.paused = paused ? true : nil
            try manager.setDemand(next)
            // iOS skips the rules of a VPN that isn't selected. Changing rules
            // that were on already doesn't take over from another VPN.
            if enabled, !rules.enabled { manager.isEnabled = true }
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            watch()
            if onDemand && !paused { VPNSwitch.paused = false }
        } catch {
            vpnError = Self.describe(error)
            await loadVPN()
        }
    }

    /// The kill switch. Without it, traffic can leave directly while the VPN
    /// connects, or after iOS ended it. iOS reads this when the VPN starts, so
    /// a running one starts again. It doesn't always block after a crash, so
    /// On Demand also starts the VPN again then. See DemandRules.vpnRules.
    func setBlocking(_ on: Bool) async {
        wantsBlocking = on
        for _ in 0..<300 where savingRules { try? await Task.sleep(for: .milliseconds(100)) }
        guard wantsBlocking == on, let manager, !savingRules, let proto = manager.protocolConfiguration, proto.includeAllNetworks != on else { return }
        savingRules = true
        defer { savingRules = false }
        // Leaving the app now must not leave this half done.
        let time = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(time) }
        vpnError = nil
        // iOS may stop a running VPN by itself when this changes. And a VPN
        // that a hostname started still counts as turned off by you.
        let restarts = vpnOn
        if restarts { VPNSwitch.paused = false }
        var next = manager.demand
        if on { next.paused = restarts ? nil : true }
        do {
            proto.includeAllNetworks = on
            proto.excludeLocalNetworks = true // printers, AirPlay
            manager.protocolConfiguration = proto
            try manager.setDemand(next)
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
        } catch {
            vpnError = Self.describe(error)
            await loadVPN()
            killSwitch = blocking // what the switch shows is true
            return
        }
        watch()
        guard restarts else { return }
        manager.connection.stopVPNTunnel()
        // On Demand may start it before this sees that it stopped.
        var stopping = false
        for _ in 0..<100 {
            let status = manager.connection.status
            if status == .disconnected || stopping && VPNSwitch.isOn(status) { break }
            if status == .disconnecting { stopping = true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        // A widget may have turned it off.
        guard manager.connection.status == .disconnected, !VPNSwitch.paused else { return }
        do { try manager.connection.startVPNTunnel(options: ["manual": NSNumber(value: true)]) } catch { vpnError = Self.describe(error) }
    }

    func removeVPN() async {
        try? await manager?.removeFromPreferences()
        PhoneTransport.session = nil
        manager = nil
        vpnInstalled = false
        vpnStatus = .invalid
        Kind.reload()
    }

    private func watch() {
        rules = manager?.demand ?? DemandRules()
        onDemand = rules.enabled && manager?.isEnabled == true
        vpnStatus = manager?.connection.status ?? .invalid
        blocking = manager?.blocks == true
        PhoneTransport.session = manager?.connection as? NETunnelProviderSession
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let before = self.vpnStatus
                self.vpnStatus = self.manager?.connection.status ?? .invalid
                Kind.reload()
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
                guard let self, self.vpnStatus == .disconnected else { return }
                // iOS calls the VPN off now. It usually still blocks, but doesn't say so.
                self.vpnError = self.blocking ? text + " The kill switch usually still blocks the internet, but not always. Turn the VPN on again, or on and then off to go without it." : text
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
        LogUploads.apply()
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
            guard !onDemand, !VPNSwitch.paused else { return }
            // Opening the app doesn't take over from another app's VPN.
            guard manager?.isEnabled == true else { return }
            if vpnStatus == .disconnected || vpnStatus == .invalid { connectVPN() }
        } else {
            startInApp()
        }
    }

    /// Forgets the phone's tailnets and logins, and the VPN.
    func reset() async {
        stopInApp()
        if rules.enabled || blocking { await setOnDemand(false, paused: true) }
        manager?.connection.stopVPNTunnel()
        await removeVPN()
        VPNSwitch.paused = false
        killSwitch = false
        PhoneConfig.erase()
        LogUploads.allow(false)
    }
}
