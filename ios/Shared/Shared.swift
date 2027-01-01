import Foundation
import TailmuxCore

/// What the app and its packet tunnel agree on: where the config lives
/// and how to identify local requests.
enum Shared {
    /// Both come from Signing.xcconfig, through each target's Info.plist
    /// and bundle ID.
    static let appGroup = Bundle.main.object(forInfoDictionaryKey: "TailmuxAppGroup") as? String ?? ""
    /// Only right in the app: the tunnel is the app's ID plus ".tunnel".
    static let tunnelBundleID = (Bundle.main.bundleIdentifier ?? "") + ".tunnel"

    /// The phone's own tailmux, wherever it runs (app or tunnel).
    static let apiURL = URL(string: "tailmux://phone")!

    /// The app group container, shared with the tunnel. Falls back to the
    /// app's own Application Support when the group isn't provisioned.
    static var container: URL {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("tailmux", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var configURL: URL { container.appendingPathComponent("config.json") }
    static var stateDir: URL { container.appendingPathComponent("state", isDirectory: true) }
    static var logURL: URL { stateDir.appendingPathComponent("diagnostics.log") }
}

/// Whether the Tailscale libraries may send their logs to Tailscale. Off
/// unless the user turns it on; a few tailnets refuse to run without it.
enum LogUploads {
    private static let key = "sendLogsToTailscale"
    private static var defaults: UserDefaults { UserDefaults(suiteName: Shared.appGroup) ?? .standard }

    static var allowed: Bool {
        get { defaults.bool(forKey: key) }
        set { defaults.set(newValue, forKey: key) }
    }

    /// Call before every start of the core.
    static func apply() {
        if !allowed { TailmuxDisableLogUploads() }
    }
}

/// The phone's tailmux config file. The daemon rewrites it as tailnets
/// are added and removed, so this keeps keys it doesn't know.
enum PhoneConfig {
    static var exists: Bool { FileManager.default.fileExists(atPath: Shared.configURL.path) }

    static func read() -> [String: Any] {
        guard let data = try? Data(contentsOf: Shared.configURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return obj
    }

    static var tailnetNames: [String] {
        (read()["tailnets"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    }

    /// Writes a config with the first tailnet. The rest are added through
    /// tailmux's API, which also works after every tailnet was removed.
    static func create(tailnet: TailnetDraft, hostname: String) throws {
        let t = try tailnet.record()
        let cfg: [String: Any] = [
            "state_dir": Shared.stateDir.path,
            "hostname": hostname,
            "tailnets": [t],
            // The phone runs no official Tailscale client next to tailmux,
            // so tailmux can own the whole Tailscale address range.
            "tun": ["cgnat": true],
            "updates": ["check": false],
        ]
        try FileManager.default.createDirectory(at: Shared.stateDir, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: cfg, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: Shared.configURL, options: .atomic)
    }

    static var records: [[String: Any]] { read()["tailnets"] as? [[String: Any]] ?? [] }

    static func record(_ name: String) -> [String: Any] {
        records.first { $0["name"] as? String == name } ?? [:]
    }

    static func migrate() throws {
        var config = read()
        guard var nets = config["tailnets"] as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
        // Early builds logged login links here.
        try? FileManager.default.removeItem(at: Shared.stateDir.appendingPathComponent("tailmux.log"))
        var changed = false
        for i in nets.indices {
            guard let key = nets[i]["auth_key"] as? String, !key.isEmpty, !key.hasPrefix("keychain:") else { continue }
            nets[i]["auth_key"] = try Credentials.save(key)
            changed = true
        }
        if changed {
            config["tailnets"] = nets
            try JSONSerialization.data(withJSONObject: config).write(to: Shared.configURL, options: .atomic)
        }
    }

    /// Forgets everything: config, logins and state.
    static func erase() {
        for net in records { Credentials.remove(net["auth_key"] as? String) }
        try? FileManager.default.removeItem(at: Shared.container)
    }
}

/// A tailnet the user is about to add.
struct TailnetDraft {
    var name = ""
    /// Empty for Tailscale; a Headscale or other control server URL otherwise.
    var controlURL = ""
    var authKey = ""
    var shieldsUp = true
    var peerOnly = false

    /// tailmux names are single DNS labels: they become `host.<name>`.
    var cleanName: String {
        name.lowercased().trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    func record() throws -> [String: Any] {
        var t: [String: Any] = ["name": cleanName, "shields_up": shieldsUp, "peer_only": peerOnly]
        if !controlURL.isEmpty { t["control_url"] = controlURL.trimmingCharacters(in: .whitespaces) }
        let key = authKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { t["auth_key"] = try Credentials.save(key) }
        return t
    }
}

/// The routes and DNS the phone's tailmux wants the tunnel to claim
/// (tun.Settings in Go).
struct TunnelSettings: Decodable, Equatable {
    var routes: [String]?
    var domains: [String]?
    var searchDomains: [String]?
    var dns: String
    var gateway: String
    var fakeRange: String
    var exit: Bool
    var mtu: Int
}
