import Foundation
import Observation
import UIKit

/// What GET /resolve answers: which tailnet a destination goes to, and why.
struct ResolveResponse: Decodable {
    struct Target: Decodable {
        var host: String
        var tailnet: String?
        var decision: Decision?
        var ips: [String]?
    }

    struct Decision: Decodable {
        var tailnet: String?
        var kind: String?
        var peer: String?
        var query: String?
    }

    var target: Target?
    var error: String?
}

/// One fetch made through the daemon's HTTP proxy.
struct FetchResult {
    var url: String
    var status: Int?
    var body: String
    var millis: Int
    var error: String?
}

/// The policies a tailnet's page can change, by their config key.
enum PolicyKey: String {
    case shieldsUp = "shields_up"
    case peerOnly = "peer_only"
    case noDNSOverride = "no_dns_override"
}

/// Polls the daemon once a second and holds what the screens show.
@MainActor @Observable
final class Store {
    var status: StatusResponse?
    var stats: [String: TailnetStats] = [:]
    var peers: [PeerInfo] = [] {
        didSet {
            var seen: Set<String> = []
            sharedAliases = Set(peers.map(\.alias).filter { !seen.insert($0).inserted })
        }
    }
    /// Aliases that more than one device has, like one shared from another
    /// tailnet with the name of your own.
    private var sharedAliases: Set<String> = []

    /// What reaches this device and no other: its alias, or its MagicDNS
    /// name when another device has the same alias.
    func address(of p: PeerInfo) -> String {
        sharedAliases.contains(p.alias) && !p.fqdn.isEmpty ? p.fqdn : p.alias
    }
    var exitNodes: [ExitNodeInfo] = []
    var offline: String?
    var pending: Set<String> = []
    var actionError: String?

    private(set) var api: API
    private var poller: Task<Void, Never>?
    private var ticks = 0

    /// Where the tailnets live; nil until onboarding picks.
    private(set) var mode: RunMode?
    var onboarded: Bool {
        didSet { UserDefaults.standard.set(onboarded, forKey: "onboarded") }
    }

    /// A Mac's API, e.g. http://100.101.102.103:1056. The TAILMUX_API
    /// environment variable wins and skips onboarding (the UI tests).
    static let addressKey = "daemonAddress"
    static var savedAddress: String {
        UserDefaults.standard.string(forKey: addressKey) ?? "http://127.0.0.1:1056"
    }

    init() {
        #if targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment["TAILMUX_API"]
        if let env, let url = Store.normalize(env) {
            UserDefaults.standard.set(url.absoluteString, forKey: Store.addressKey)
            UserDefaults.standard.set(RunMode.mac.rawValue, forKey: "mode")
            UserDefaults.standard.set(true, forKey: "onboarded")
        }
        #else
        if UserDefaults.standard.string(forKey: "mode") == RunMode.mac.rawValue {
            UserDefaults.standard.removeObject(forKey: "mode")
            UserDefaults.standard.removeObject(forKey: "onboarded")
        }
        #endif
        let m = UserDefaults.standard.string(forKey: "mode").flatMap(RunMode.init(rawValue:))
        mode = m
        onboarded = UserDefaults.standard.bool(forKey: "onboarded")
        api = API(base: Store.baseURL(for: m))
    }

    static func baseURL(for mode: RunMode?) -> URL {
        mode != .mac ? Shared.apiURL : (normalize(savedAddress) ?? URL(string: "http://127.0.0.1:1056")!)
    }

    /// Accepts "100.64.0.1", "100.64.0.1:1056" or a full URL.
    static func normalize(_ s: String) -> URL? {
        var a = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return nil }
        if !a.contains("://") { a = "http://" + a }
        guard var c = URLComponents(string: a), c.host?.isEmpty == false else { return nil }
        if c.port == nil { c.port = 1056 }
        c.path = ""
        return c.url
    }

    var address: String { api.base.absoluteString }

    func setMode(_ m: RunMode) {
        mode = m
        UserDefaults.standard.set(m.rawValue, forKey: "mode")
        repoint(Store.baseURL(for: m))
    }

    /// Points the app at a Mac's tailmux.
    func setAddress(_ s: String) -> Bool {
        guard let url = Store.normalize(s) else { return false }
        UserDefaults.standard.set(url.absoluteString, forKey: Store.addressKey)
        if mode == .mac { repoint(url) }
        return true
    }

    private func repoint(_ url: URL) {
        api = API(base: url)
        status = nil
        stats = [:]
        peers = []
        exitNodes = []
        waitingFiles = 0
        offline = nil
        Task { await refresh(); await refreshSlow() }
    }

    /// Back to a fresh install's state (onboarding, no mode).
    func forget() {
        AdminAccount.remove(nil)
        for k in ["mode", "onboarded", "suffixes", Store.addressKey] { UserDefaults.standard.removeObject(forKey: k) }
        mode = nil
        onboarded = false
        repoint(Store.baseURL(for: nil))
    }

    func start() {
        guard poller == nil else { return }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(self?.offline == nil ? 1 : 5))
            }
        }
    }

    func stop() {
        poller?.cancel()
        poller = nil
    }

    func refresh() async {
        do {
            async let st = api.get("status", as: StatusResponse.self)
            async let sx = api.get("stats", as: StatsResponse.self)
            let (s, x) = try await (st, sx)
            status = s
            if mode == .phone { learnSuffixes() }
            stats = Dictionary(uniqueKeysWithValues: x.tailnets.map { ($0.name, $0) })
            offline = nil
        } catch {
            offline = error.localizedDescription
        }
        // Peers and exit nodes change slowly and can be long lists.
        if offline == nil && ticks % 5 == 0 { await refreshSlow() }
        ticks += 1
    }

    /// The MagicDNS suffix of every tailnet that was ever connected, by name.
    /// On Demand needs it while the tailnet is off.
    static var suffixes: [String: String] {
        UserDefaults.standard.dictionary(forKey: "suffixes") as? [String: String] ?? [:]
    }

    /// This tailnet's MagicDNS suffix, if it's known.
    func suffix(_ name: String) -> String? {
        let s = tailnets.first { $0.name == name }?.suffix ?? Self.suffixes[name] ?? ""
        return s.isEmpty ? nil : s.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    private func learnSuffixes() {
        let old = Self.suffixes
        var new = old
        for t in tailnets {
            if let s = t.suffix, !s.isEmpty { new[t.name] = s }
        }
        if new != old { UserDefaults.standard.set(new, forKey: "suffixes") }
    }

    func refreshSlow() async {
        if let p = try? await api.get("peers", as: [PeerInfo].self) { peers = p }
        if let e = try? await api.get("exit-nodes", as: ExitNodesResponse.self) { exitNodes = e.nodes ?? [] }
        if mode == .phone, let f = try? await api.get("files", as: FilesResponse.self) { waitingFiles = f.waiting.count }
    }

    /// Files other devices sent that the Files screen hasn't fetched yet.
    var waitingFiles = 0

    var tailnets: [TailnetStatus] { status?.tailnets ?? [] }
    var runningCount: Int { tailnets.filter(\.running).count }
    var exitNode: ExitStatus? { status?.exitNode }

    func series(_ name: String) -> [Double] {
        guard let s = stats[name] else { return [] }
        return zip(s.rx ?? [], s.tx ?? []).map { $0 + $1 }
    }

    func rate(_ name: String) -> Double {
        guard let s = stats[name] else { return 0 }
        return (s.rx?.last ?? 0) + (s.tx?.last ?? 0)
    }

    // MARK: actions

    func setEnabled(_ name: String, _ on: Bool) {
        pending.insert(name)
        // Show the switch flip right away; the next poll confirms it.
        if let i = status?.tailnets.firstIndex(where: { $0.name == name }) {
            status?.tailnets[i].enabled = on
        }
        Task {
            do { try await api.setEnabled(name, on) } catch { actionError = error.localizedDescription }
            pending.remove(name)
            await refresh()
            await refreshSlow()
        }
    }

    /// Follows a change of the exit node, for the kill switch.
    var exitNodeChanged: ((Bool) async -> Void)?
    /// Changes of the exit node under way. Until they're done, `exitNode` can
    /// still be the old one.
    private(set) var exitNodeChanges = 0

    func setExitNode(_ node: ExitNodeInfo?) {
        for i in exitNodes.indices { exitNodes[i].selected = exitNodes[i].key == node?.key }
        exitNodeChanges += 1
        Task {
            // The kill switch has to follow also when you leave the app right away.
            let time = UIApplication.shared.beginBackgroundTask()
            defer { UIApplication.shared.endBackgroundTask(time) }
            do {
                try await api.setExitNode(tailnet: node?.tailnet, node: node?.spec)
                await exitNodeChanged?(node != nil)
            } catch { actionError = error.localizedDescription }
            await refresh()
            exitNodeChanges -= 1
            await refreshSlow()
        }
    }

    /// Signs this device out of a tailnet; the daemon starts a new login.
    /// Adds a tailnet to the running tailmux. The reply carries its
    /// login URL when it needs one.
    func addTailnet(_ d: TailnetDraft) async -> Result<TailnetStatus, Error> {
        do {
            let record = try d.record()
            defer {
                if PhoneConfig.record(d.cleanName)["auth_key"] as? String != record["auth_key"] as? String {
                    Credentials.remove(record["auth_key"] as? String)
                }
            }
            let data = try await api.send("POST", "tailnets", json: record)
            let t = try api.decode(data, as: TailnetStatus.self)
            await refresh()
            return .success(t)
        } catch {
            return .failure(error)
        }
    }

    func removeTailnet(_ name: String) async {
        let ref = PhoneConfig.record(name)["auth_key"] as? String
        do {
            try await api.send("DELETE", "tailnets/\(name)")
            Credentials.remove(ref)
            AdminAccount.remove(name)
            UserDefaults.standard.set(Self.suffixes.filter { $0.key != name }, forKey: "suffixes")
        } catch { actionError = error.localizedDescription }
        await refresh()
        await refreshSlow()
    }

    /// Changes a tailnet's saved policy. The tailnet reconnects.
    func setPolicy(_ name: String, _ key: PolicyKey, _ on: Bool) async {
        pending.insert(name)
        defer { pending.remove(name) }
        do {
            try await api.send("PATCH", "tailnets/\(name)", json: [key.rawValue: on])
        } catch { actionError = error.localizedDescription }
        await refresh()
        await refreshSlow()
    }

    func logout(_ name: String) async -> URL? {
        do {
            let data = try await api.send("POST", "tailnets/\(name)/logout")
            await refresh()
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            return (obj?["auth_url"] as? String).flatMap(URL.init(string:))
        } catch {
            actionError = error.localizedDescription
            return nil
        }
    }

    func resolve(_ host: String) async -> ResolveResponse {
        var c = URLComponents(url: api.base.appendingPathComponent("resolve"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "host", value: host)]
        do {
            if mode == .phone {
                let data = try await PhoneTransport.request("GET", "resolve", host: host)
                return try api.decode(data, as: ResolveResponse.self)
            }
            let (data, resp) = try await URLSession.shared.data(from: c.url!)
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
                return ResolveResponse(error: String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            let d = JSONDecoder()
            d.keyDecodingStrategy = .convertFromSnakeCase
            return try d.decode(ResolveResponse.self, from: data)
        } catch {
            return ResolveResponse(error: error.localizedDescription)
        }
    }

    /// Fetches a URL through the daemon's HTTP proxy (same port as the
    /// API), so the request leaves through whichever tailnet owns it.
    func fetch(_ raw: String) async -> FetchResult {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if !s.contains("://") { s = "http://" + s }
        guard let url = URL(string: s), url.host?.isEmpty == false, ["http", "https"].contains(url.scheme?.lowercased()),
              url.user == nil || mode == .mac, // the phone's tailmux refuses logins in a URL
              let host = api.base.host else {
            return FetchResult(url: raw, body: "", millis: 0, error: "Not an HTTP address")
        }
        // tailmux answers 502 when it can't reach the device. Any other
        // status, 404 too, is the device's own answer.
        let unreachable = 502
        if mode == .phone {
            let start = Date()
            do {
                let reply = try await PhoneTransport.exchange(["method": "POST", "path": "fetch", "host": url.absoluteString])
                let body = String(decoding: reply.body, as: UTF8.self)
                return FetchResult(url: s, status: reply.status, body: body, millis: Int(Date().timeIntervalSince(start) * 1000),
                                   error: reply.status == unreachable ? body : nil)
            } catch {
                return FetchResult(url: s, body: "", millis: 0, error: error.localizedDescription)
            }
        }
        let port = api.base.port ?? 1056
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.connectionProxyDictionary = [
            "HTTPEnable": 1, "HTTPProxy": host, "HTTPPort": port,
            "HTTPSEnable": 1, "HTTPSProxy": host, "HTTPSPort": port,
        ]
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        let start = Date()
        do {
            let (data, resp) = try await session.data(from: url)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let code = (resp as? HTTPURLResponse)?.statusCode
            let body = String(decoding: data.prefix(4096), as: UTF8.self)
            let err = code == unreachable ? body.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            return FetchResult(url: url.absoluteString, status: code, body: body, millis: ms, error: err)
        } catch {
            return FetchResult(url: url.absoluteString, body: "", millis: Int(Date().timeIntervalSince(start) * 1000), error: error.localizedDescription)
        }
    }
}

func formatRate(_ bps: Double) -> String { formatBytes(bps) + "/s" }

func formatBytes(_ b: Double) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var v = b
    var i = 0
    while v >= 1000 && i < units.count - 1 {
        v /= 1000
        i += 1
    }
    if i == 0 { return "\(Int(v)) B" }
    return String(format: v < 10 ? "%.1f %@" : "%.0f %@", v, units[i])
}
