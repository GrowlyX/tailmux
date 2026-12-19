import Foundation

/// What the app and its packet tunnel agree on: where the config lives
/// and where the phone's own tailmux listens.
enum Shared {
    static let appGroup = "group.dev.growlyx.tailmux"
    static let tunnelBundleID = "dev.growlyx.tailmux.remote.tunnel"

    /// The phone's own tailmux, wherever it runs (app or tunnel).
    static let apiAddress = "127.0.0.1:41056"
    static let socksAddress = "127.0.0.1:41055"
    static var apiURL: URL { URL(string: "http://" + apiAddress)! }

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
    static var logURL: URL { stateDir.appendingPathComponent("tailmux.log") }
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

    /// Writes a config with one tailnet. tailmux needs at least one to start;
    /// the rest are added through its API.
    static func create(tailnet: TailnetDraft, hostname: String) throws {
        let t = tailnet.json
        let cfg: [String: Any] = [
            "state_dir": Shared.stateDir.path,
            "hostname": hostname,
            "socks5": Shared.socksAddress,
            "http": Shared.apiAddress,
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

    /// Forgets everything: config, logins and state.
    static func erase() {
        try? FileManager.default.removeItem(at: Shared.container)
    }
}

/// A tailnet the user is about to add.
struct TailnetDraft {
    var name = ""
    /// Empty for Tailscale; a Headscale or other control server URL otherwise.
    var controlURL = ""
    var authKey = ""

    /// tailmux names are single DNS labels: they become `host.<name>`.
    var cleanName: String {
        name.lowercased().trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    var json: [String: Any] {
        var t: [String: Any] = ["name": cleanName]
        if !controlURL.isEmpty { t["control_url"] = controlURL.trimmingCharacters(in: .whitespaces) }
        if !authKey.isEmpty { t["auth_key"] = authKey.trimmingCharacters(in: .whitespaces) }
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
