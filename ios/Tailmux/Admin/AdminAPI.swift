import Foundation

/// Why an admin request failed, in the server's words.
struct AdminError: LocalizedError {
    var status: Int
    var message: String

    var errorDescription: String? { message }
    var denied: Bool { status == 401 || status == 403 }
}

/// Sends requests to one server with one credential: an API key, or an OAuth
/// client's secret, which it exchanges for tokens that last an hour.
actor AdminHTTP {
    nonisolated let base: URL
    private let secret: String
    private let session: URLSession
    private var token: (value: String, expires: Date)?

    init(base: URL, secret: String, session: URLSession? = nil) {
        self.base = base
        self.secret = secret
        self.session = session ?? {
            let cfg = URLSessionConfiguration.ephemeral // keeps nothing on disk
            cfg.timeoutIntervalForRequest = 20
            cfg.httpShouldSetCookies = false
            return URLSession(configuration: cfg, delegate: NoRedirects(), delegateQueue: nil)
        }()
    }

    /// "tskey-client-<id>-<secret>", or Headscale's "hskey-client-…".
    static func isClientSecret(_ s: String) -> Bool { s.hasPrefix("tskey-client-") || s.hasPrefix("hskey-client-") }

    /// Keys carry their ID: tskey-api-<id>-<secret>.
    nonisolated func carries(_ id: String) -> Bool {
        !id.isEmpty && ["tskey-api-", "tskey-client-", "hskey-api-", "hskey-client-"].contains { secret.hasPrefix($0 + id + "-") }
    }

    nonisolated var isClient: Bool { Self.isClientSecret(secret) }

    func send(_ method: String, _ path: [String], query: [(String, String)] = [], body: Data? = nil,
              headers: [String: String] = [:]) async throws -> (data: Data, response: HTTPURLResponse) {
        do {
            return try await attempt(method, path, query, body, headers)
        } catch let e as AdminError where e.status == 401 && token != nil {
            token = nil // it was revoked, or the clock is off
            return try await attempt(method, path, query, body, headers)
        }
    }

    private func attempt(_ method: String, _ path: [String], _ query: [(String, String)], _ body: Data?,
                         _ headers: [String: String]) async throws -> (data: Data, response: HTTPURLResponse) {
        var r = request(method, path, query)
        r.setValue("Bearer " + (try await bearer()), forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return try await perform(r)
    }

    private func request(_ method: String, _ path: [String], _ query: [(String, String)] = []) -> URLRequest {
        func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? s }
        var s = base.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        s += "/" + path.map(encode).joined(separator: "/")
        if !query.isEmpty { s += "?" + query.map { encode($0.0) + "=" + encode($0.1) }.joined(separator: "&") }
        var r = URLRequest(url: URL(string: s) ?? base)
        r.httpMethod = method
        r.cachePolicy = .reloadIgnoringLocalCacheData
        return r
    }

    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:@")

    private func perform(_ r: URLRequest) async throws -> (data: Data, response: HTTPURLResponse) {
        let (data, resp) = try await session.data(for: r)
        guard let http = resp as? HTTPURLResponse else { throw AdminError(status: 0, message: "No HTTP answer") }
        guard (200..<300).contains(http.statusCode) else {
            throw AdminError(status: http.statusCode, message: Self.reason(data, http))
        }
        return (data, http)
    }

    private func bearer() async throws -> String {
        guard Self.isClientSecret(secret) else { return secret }
        if let token, token.expires > .now.addingTimeInterval(60) { return token.value }
        // The secret carries the client's ID: tskey-client-<id>-<secret>.
        let id = secret.split(separator: "-").dropFirst(2).first.map(String.init) ?? ""
        var form = URLComponents()
        form.queryItems = [.init(name: "grant_type", value: "client_credentials"),
                           .init(name: "client_id", value: id), .init(name: "client_secret", value: secret)]
        var r = request("POST", ["api", "v2", "oauth", "token"])
        r.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        struct Answer: Decodable { var access_token: String; var expires_in: Double? }
        let a = try JSONDecoder().decode(Answer.self, from: try await perform(r).data)
        token = (a.access_token, .now.addingTimeInterval(a.expires_in ?? 3600))
        return a.access_token
    }

    /// The message in an error answer. Tailscale sends {message, data}, with a
    /// policy's failed tests in data. Headscale sends that, {title, detail}, or text.
    static func reason(_ data: Data, _ resp: HTTPURLResponse) -> String {
        let fallback = HTTPURLResponse.localizedString(forStatusCode: resp.statusCode).capitalizedFirst + " (\(resp.statusCode))"
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            let text = String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty || text.hasPrefix("<") ? fallback : text
        }
        return explain(o) ?? fallback
    }

    static func explain(_ o: [String: Any]) -> String? {
        func first(_ keys: String...) -> String? { keys.lazy.compactMap { o[$0] as? String }.first { !$0.isEmpty } }
        var lines = [first("message", "detail", "title", "error_description", "error")].compactMap { $0 }
        for d in o["data"] as? [[String: Any]] ?? [] {
            let errors = (d["errors"] as? [String] ?? []) + (d["warnings"] as? [String] ?? [])
            let who = (d["user"] as? String).map { $0 + ": " } ?? ""
            lines += errors.map { who + $0 }
        }
        for e in o["errors"] as? [[String: Any]] ?? [] {
            guard let m = e["message"] as? String else { continue }
            lines.append([e["location"] as? String, m].compactMap { $0 }.joined(separator: ": "))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// An API doesn't redirect. Following one could hand the key to another server.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// The admin API of a tailnet's control server.
struct AdminAPI: Sendable {
    enum Server: Equatable, Sendable {
        /// Every endpoint of https://tailscale.com/api.
        case tailscale
        /// Headscale 0.30 and later: a part of Tailscale's API, and its own
        /// at /api/headscale/v0 for the rest.
        case headscale
        /// Headscale before 0.30, which has /api/v1 only.
        case headscaleV1
    }

    static let tailscaleURL = URL(string: "https://api.tailscale.com")!

    let http: AdminHTTP
    let server: Server

    var isTailscale: Bool { server == .tailscale }

    /// Finds out which API the server has, and that the key works.
    static func connect(base: URL, secret: String, tailscale: Bool, session: URLSession? = nil) async throws -> AdminAPI {
        let http = AdminHTTP(base: base, secret: secret, session: session)
        if tailscale {
            let api = AdminAPI(http: http, server: .tailscale)
            do {
                _ = try await api.keyAccess()
            } catch let e as AdminError where e.status == 403 || e.status == 404 {
                // A narrow OAuth client. It works, the screens it can't read say so.
            }
            return api
        }
        do {
            _ = try await http.send("GET", ["api", "v2", "tailnet", "-", "devices"])
        } catch let e as AdminError where e.status == 404 && AdminHTTP.isClientSecret(secret) {
            // Headscale says "not found" for what a client may not read. Only
            // 0.30 and later have clients.
        } catch let e as AdminError where e.status == 404 {
            _ = try await http.send("GET", ["api", "v1", "node"])
            return AdminAPI(http: http, server: .headscaleV1)
        } catch let e as AdminError where e.status == 403 {
            // As above.
        }
        return AdminAPI(http: http, server: .headscale)
    }

    /// The tailnet this key is for, when it isn't the one with this suffix. A
    /// Tailscale key opens its own tailnet, whichever page it's pasted on.
    /// Compares MagicDNS names, and says nothing when it can't tell.
    func otherTailnet(than suffix: String?) async -> String? {
        guard isTailscale, let suffix, let devices = try? await devices() else { return nil }
        let found = Set(devices.filter { $0.isExternal != true }.compactMap { d in
            d.name.flatMap { n in n.firstIndex(of: ".").map { String(n[n.index(after: $0)...]).lowercased() } }
        })
        return found.isEmpty || found.contains(suffix) ? nil : found.sorted().first
    }

    /// Any request that only a working key can make.
    private func keyAccess() async throws { try await call("GET", tailnet("devices")) }

    // MARK: requests

    private func tailnet(_ path: String...) -> [String] { ["api", "v2", "tailnet", "-"] + path }
    private func v2(_ path: String...) -> [String] { ["api", "v2"] + path }
    private func v1(_ path: String...) -> [String] { ["api", "v1"] + path }
    private func v0(_ path: String...) -> [String] { ["api", "headscale", "v0"] + path }

    @discardableResult
    private func call(_ method: String, _ path: [String], query: [(String, String)] = [], json: Any? = nil,
                      headers: [String: String] = [:]) async throws -> Data {
        let body = try json.map { try JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) }
        return try await http.send(method, path, query: query, body: body, headers: headers).data
    }

    private func get<T: Decodable>(_ path: [String], query: [(String, String)] = []) async throws -> T {
        try decode(try await call("GET", path, query: query))
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try Self.decoder.decode(T.self, from: data) } catch {
            throw AdminError(status: 200, message: "The server's answer has an unknown format.")
        }
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            return parseDate(s) ?? .distantPast // "" means none, see known
        }
        return d
    }()

    static func parseDate(_ s: String) -> Date? {
        // ISO8601DateFormatter keeps milliseconds only and refuses Go's nanoseconds.
        guard let dot = s.firstIndex(of: ".") else { return try? Date(s, strategy: .iso8601) }
        let rest = s[s.index(after: dot)...]
        let digits = rest.prefix { $0.isNumber }
        guard let d = try? Date(s[..<dot] + rest.dropFirst(digits.count), strategy: .iso8601) else { return nil }
        return d.addingTimeInterval(Double("0." + digits) ?? 0)
    }

    static func stamp(_ d: Date) -> String { d.formatted(.iso8601) }

    private func dictionary<T: Encodable>(_ v: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(v), options: .fragmentsAllowed)
    }

    /// All pages of one of Headscale's v0 lists.
    private func pages(_ name: String, _ key: String) async throws -> [[String: Any]] {
        var out: [[String: Any]] = [], next: String?
        repeat {
            let data = try await call("GET", v0(name), query: next.map { [("pageToken", $0)] } ?? [])
            let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            out += o[key] as? [[String: Any]] ?? []
            next = (o["nextPageToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        } while next != nil
        return out
    }

    // MARK: devices

    func devices() async throws -> [AdminDevice] {
        if server == .headscaleV1 {
            struct Answer: Decodable { var nodes: [V1Node]? }
            let a: Answer = try await get(v1("node"))
            return (a.nodes ?? []).map(\.device)
        }
        struct Answer: Decodable { var devices: [AdminDevice]? }
        let a: Answer = try await get(tailnet("devices"), query: [("fields", "all")])
        return a.devices ?? []
    }

    func device(_ ref: String) async throws -> AdminDevice {
        if server == .headscaleV1 {
            struct Answer: Decodable { var node: V1Node }
            let a: Answer = try await get(v1("node", ref))
            return a.node.device
        }
        return try await get(v2("device", ref), query: [("fields", "all")])
    }

    func deleteDevice(_ ref: String) async throws {
        try await call("DELETE", server == .headscaleV1 ? v1("node", ref) : v2("device", ref))
    }

    func authorize(_ ref: String, _ on: Bool) async throws {
        try await call("POST", v2("device", ref, "authorized"), json: ["authorized": on])
    }

    func renameDevice(_ ref: String, _ name: String) async throws {
        if server == .headscaleV1 { try await call("POST", v1("node", ref, "rename", name)) }
        else { try await call("POST", v2("device", ref, "name"), json: ["name": name]) }
    }

    func setTags(_ ref: String, _ tags: [String]) async throws {
        try await call("POST", server == .headscaleV1 ? v1("node", ref, "tags") : v2("device", ref, "tags"), json: ["tags": tags])
    }

    func setKeyExpiry(_ ref: String, disabled: Bool) async throws {
        if server == .headscaleV1 {
            // It has no default to go back to. 180 days is Tailscale's.
            let q = disabled ? ("disableExpiry", "true") : ("expiry", Self.stamp(.now.addingTimeInterval(180 * 86400)))
            try await call("POST", v1("node", ref, "expire"), query: [q])
        } else {
            try await call("POST", v2("device", ref, "key"), json: ["keyExpiryDisabled": disabled])
        }
    }

    /// The device has to log in again.
    func expireKey(_ ref: String) async throws {
        try await call("POST", server == .headscaleV1 ? v1("node", ref, "expire") : v2("device", ref, "expire"))
    }

    /// Turns routes on or off. The API replaces them all, so start from what
    /// they are now.
    func setRoutes(_ ref: String, _ changed: Set<String>, to on: Bool) async throws {
        try await setRoutes(ref, try await device(ref).routes(setting: changed, to: on))
    }

    func setRoutes(_ ref: String, _ routes: [String]) async throws {
        try await call("POST", server == .headscaleV1 ? v1("node", ref, "approve_routes") : v2("device", ref, "routes"), json: ["routes": routes])
    }

    func setIPv4(_ ref: String, _ ip: String) async throws {
        try await call("POST", v2("device", ref, "ip"), json: ["ipv4": ip])
    }

    /// Headscale's. Tailscale has it too, but doesn't document it.
    func updateClient(_ ref: String) async throws { try await call("POST", v2("device", ref, "update-client")) }

    func attributes(_ ref: String) async throws -> AdminAttributes { try await get(v2("device", ref, "attributes")) }

    func setAttribute(_ ref: String, _ key: String, _ value: AdminValue, expiry: Date?, comment: String) async throws {
        var body: [String: Any] = ["value": value.json]
        if let expiry { body["expiry"] = Self.stamp(expiry) }
        if !comment.isEmpty { body["comment"] = comment }
        try await call("POST", v2("device", ref, "attributes", key), json: body)
    }

    /// Sets a custom attribute on several devices, or removes it with nil.
    func setAttribute(on refs: [String], _ key: String, _ value: AdminValue?, expiry: Date? = nil, comment: String = "") async throws {
        var change: Any = NSNull()
        if let value {
            var v: [String: Any] = ["value": value.json]
            if let expiry { v["expiry"] = Self.stamp(expiry) }
            change = v
        }
        var body: [String: Any] = ["nodes": Dictionary(uniqueKeysWithValues: Set(refs).map { ($0, [key: change]) })]
        if !comment.isEmpty { body["comment"] = comment }
        try await call("PATCH", tailnet("device-attributes"), json: body)
    }

    func deleteAttribute(_ ref: String, _ key: String) async throws {
        try await call("DELETE", v2("device", ref, "attributes", key))
    }

    // MARK: sharing

    func deviceInvites(_ ref: String) async throws -> [AdminDeviceInvite] { try await get(v2("device", ref, "device-invites")) }

    func inviteToDevice(_ ref: String, email: String, multiUse: Bool, exitNode: Bool) async throws -> AdminDeviceInvite? {
        var invite: [String: Any] = ["multiUse": multiUse, "allowExitNode": exitNode]
        if !email.isEmpty { invite["email"] = email }
        let made: [AdminDeviceInvite] = try decode(try await call("POST", v2("device", ref, "device-invites"), json: [invite]))
        return made.first
    }

    func deleteDeviceInvite(_ id: String) async throws { try await call("DELETE", v2("device-invites", id)) }
    func resendDeviceInvite(_ id: String) async throws { try await call("POST", v2("device-invites", id, "resend")) }

    /// Takes the invite's link or its code. Answers the shared device's name.
    func acceptDeviceInvite(_ invite: String) async throws -> String? {
        struct Answer: Decodable {
            struct Device: Decodable { var name: String? }
            var device: Device?
        }
        let a: Answer = try decode(try await call("POST", v2("device-invites", "-", "accept"), json: ["invite": invite]))
        return a.device?.name
    }

    // MARK: users

    func users() async throws -> [AdminUser] {
        struct Answer: Decodable { var users: [AdminUser]? }
        switch server {
        case .tailscale:
            let a: Answer = try await get(tailnet("users"), query: [("type", "all")]) // else without shared ones
            return a.users ?? []
        case .headscale:
            let list = try await pages("users", "users")
            return try decode(JSONSerialization.data(withJSONObject: list))
        case .headscaleV1:
            struct V1: Decodable { var users: [V1User]? }
            let a: V1 = try await get(v1("user"))
            return (a.users ?? []).map(\.user)
        }
    }

    enum UserAction: String { case approve, suspend, restore, delete }

    func user(_ id: String, _ action: UserAction) async throws { try await call("POST", v2("users", id, action.rawValue)) }
    func setRole(_ id: String, _ role: String) async throws { try await call("POST", v2("users", id, "role"), json: ["role": role]) }

    func userInvites() async throws -> [AdminUserInvite] { try await get(tailnet("user-invites")) }

    func inviteUser(email: String, role: String) async throws -> AdminUserInvite? {
        var invite = ["role": role]
        if !email.isEmpty { invite["email"] = email }
        let made: [AdminUserInvite] = try decode(try await call("POST", tailnet("user-invites"), json: [invite]))
        return made.first
    }

    func deleteUserInvite(_ id: String) async throws { try await call("DELETE", v2("user-invites", id)) }
    func resendUserInvite(_ id: String) async throws { try await call("POST", v2("user-invites", id, "resend")) }

    func createUser(name: String, displayName: String, email: String) async throws {
        var body = ["name": name]
        if !displayName.isEmpty { body["displayName"] = displayName }
        if !email.isEmpty { body["email"] = email }
        try await call("POST", server == .headscaleV1 ? v1("user") : v0("users"), json: body)
    }

    func renameUser(_ id: String, _ name: String) async throws {
        if server == .headscaleV1 { try await call("POST", v1("user", id, "rename", name)) }
        else { try await call("PATCH", v0("users", id), json: ["name": name]) }
    }

    func deleteUser(_ id: String) async throws {
        if isTailscale { try await user(id, .delete) }
        else { try await call("DELETE", server == .headscaleV1 ? v1("user", id) : v0("users", id)) }
    }

    // MARK: joining a Headscale server

    /// The ID in a login link, .../register/<id>, or the ID itself.
    static func authID(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.contains("/") ? t.split(separator: "/").last.map { String($0.prefix { $0 != "?" && $0 != "#" }) } ?? t : t
    }

    /// Lets the device that shows this login link in, as the user's.
    func register(_ id: String, user: AdminUser) async throws {
        if server == .headscaleV1 {
            try await call("POST", v1("auth", "register"), json: ["user": user.name ?? "", "authId": id])
        } else {
            try await call("POST", v0("auth-requests", id, "register"), json: ["userId": user.id])
        }
    }

    /// Answers an SSH check.
    func answerCheck(_ id: String, approve: Bool) async throws {
        let verb = approve ? "approve" : "reject"
        if server == .headscaleV1 { try await call("POST", v1("auth", verb), json: ["authId": id]) }
        else { try await call("POST", v0("auth-requests", id, verb)) }
    }

    // MARK: keys

    func keys() async throws -> [AdminKey] {
        struct Answer: Decodable { var keys: [AdminKey]? }
        switch server {
        case .tailscale:
            let a: Answer = try await get(tailnet("keys"), query: [("all", "true")])
            return a.keys ?? []
        case .headscale:
            // Each kind has a scope of its own. Show what this key may read.
            var out: [AdminKey] = [], refused: [AdminError] = []
            for (name, key, read) in [("auth-keys", "authKeys", Self.authKey), ("oauth-clients", "oauthClients", Self.oauthClient), ("api-keys", "apiKeys", Self.apiKey)] {
                do { out += try await pages(name, key).map(read) } catch let e as AdminError where http.isClient && (e.denied || e.status == 404) { refused.append(e) }
            }
            if refused.count == 3 { throw refused[0] }
            return out
        case .headscaleV1:
            async let auth = call("GET", v1("preauthkey"))
            async let api = call("GET", v1("apikey"))
            let (a, b) = try await (auth, api)
            return Self.list(a, "preAuthKeys").map(Self.v1AuthKey) + Self.list(b, "apiKeys").map(Self.apiKey)
        }
    }

    struct NewAuthKey {
        var description = ""
        var reusable = false
        var ephemeral = false
        var preapproved = false
        var tags: [String] = []
        var days = 90
        /// Headscale's: whose key it is, unless it has tags.
        var user: AdminUser?
    }

    func createAuthKey(_ k: NewAuthKey) async throws -> AdminKey {
        let expiry = Self.stamp(.now.addingTimeInterval(Double(k.days) * 86400))
        switch server {
        case .tailscale:
            var create: [String: Any] = ["reusable": k.reusable, "ephemeral": k.ephemeral, "preauthorized": k.preapproved]
            if !k.tags.isEmpty { create["tags"] = k.tags }
            return try decode(try await call("POST", tailnet("keys"), json: [
                "keyType": "auth", "description": k.description, "expirySeconds": k.days * 86400,
                "capabilities": ["devices": ["create": create]],
            ]))
        case .headscale:
            var body: [String: Any] = ["reusable": k.reusable, "ephemeral": k.ephemeral, "preapproved": k.preapproved, "expiry": expiry]
            if !k.description.isEmpty { body["description"] = k.description }
            if k.tags.isEmpty { body["userId"] = k.user?.id } else { body["tags"] = k.tags }
            return Self.authKey(Self.object(try await call("POST", v0("auth-keys"), json: body)))
        case .headscaleV1:
            var body: [String: Any] = ["reusable": k.reusable, "ephemeral": k.ephemeral, "expiration": expiry]
            if let u = k.user { body["user"] = u.id }
            if !k.tags.isEmpty { body["aclTags"] = k.tags }
            let o = Self.object(try await call("POST", v1("preauthkey"), json: body))
            return Self.v1AuthKey(o["preAuthKey"] as? [String: Any] ?? [:])
        }
    }

    /// An OAuth client, or with an issuer a federated identity.
    struct Credential {
        var description = ""
        var scopes: [String] = []
        var tags: [String] = []
        var issuer = ""
        var subject = ""
        var audience = ""
        var claims: [String: String] = [:]
    }

    private func body(_ c: Credential, _ kind: AdminKey.Kind) -> [String: Any] {
        var b: [String: Any] = ["keyType": kind.rawValue, "description": c.description, "scopes": c.scopes, "tags": c.tags]
        if kind == .federated {
            b["issuer"] = c.issuer
            b["subject"] = c.subject
            if !c.audience.isEmpty { b["audience"] = c.audience }
            b["customClaimRules"] = c.claims
        }
        return b
    }

    func create(_ c: Credential, _ kind: AdminKey.Kind) async throws -> AdminKey {
        if server == .headscale {
            var b: [String: Any] = ["scopes": c.scopes, "description": c.description]
            if !c.tags.isEmpty { b["tags"] = c.tags }
            return Self.oauthClient(Self.object(try await call("POST", v0("oauth-clients"), json: b)))
        }
        return try decode(try await call("POST", tailnet("keys"), json: body(c, kind)))
    }

    func update(_ id: String, _ c: Credential, _ kind: AdminKey.Kind) async throws {
        try await call("PUT", tailnet("keys", id), json: body(c, kind))
    }

    /// Headscale's. Tailscale's access tokens come from its console only.
    func createAPIKey(days: Int) async throws -> AdminKey {
        let expiry = Self.stamp(.now.addingTimeInterval(Double(days) * 86400))
        if server == .headscaleV1 {
            let o = Self.object(try await call("POST", v1("apikey"), json: ["expiration": expiry]))
            return AdminKey(id: "", key: o["apiKey"] as? String, keyType: "api")
        }
        return Self.apiKey(Self.object(try await call("POST", v0("api-keys"), json: ["expiry": expiry])))
    }

    func revoke(_ k: AdminKey) async throws {
        switch server {
        case .tailscale: try await call("DELETE", tailnet("keys", k.id))
        case .headscale: try await call("DELETE", v0(k.kind == .auth ? "auth-keys" : k.kind == .client ? "oauth-clients" : "api-keys", k.id))
        case .headscaleV1:
            if k.kind == .auth { try await call("DELETE", v1("preauthkey"), query: [("id", k.id)]) }
            else { try await call("DELETE", v1("apikey", Self.prefix(k))) }
        }
    }

    /// A Headscale API key's prefix: "abc" of "hskey-api-abc-***".
    private static func prefix(_ k: AdminKey) -> String {
        (k.description ?? "").replacingOccurrences(of: "hskey-api-", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "-*")) // old ones: "abc***"
    }

    /// Whether this is the key the app itself uses here.
    func isOwn(_ k: AdminKey) -> Bool { http.carries(k.id) || !isTailscale && k.kind == .api && http.carries(Self.prefix(k)) }

    /// Ends a key but keeps it in the list. Headscale before 0.30 only.
    func expire(_ k: AdminKey) async throws {
        try await call("POST", v1(k.kind == .auth ? "preauthkey" : "apikey", "expire"), json: ["id": k.id])
    }

    // MARK: DNS

    func dns() async throws -> AdminDNS { try await get(tailnet("dns", "configuration")) }
    func setDNS(_ d: AdminDNS) async throws { try await call("POST", tailnet("dns", "configuration"), json: try dictionary(d)) }

    // MARK: policy file

    func policy() async throws -> AdminPolicy {
        if server == .headscaleV1 {
            do {
                let o = Self.object(try await call("GET", v1("policy")))
                return AdminPolicy(text: o["policy"] as? String ?? "", etag: nil)
            } catch let e as AdminError where e.message.contains("policy not found") {
                return AdminPolicy(text: "", etag: nil)
            }
        }
        let (data, resp) = try await http.send("GET", tailnet("acl"), headers: ["Accept": "application/hujson"])
        return AdminPolicy(text: String(decoding: data, as: UTF8.self), etag: resp.value(forHTTPHeaderField: "ETag"))
    }

    /// With an ETag it fails with 412 when the file changed since. Without one
    /// it overwrites.
    func setPolicy(_ p: AdminPolicy) async throws {
        if server == .headscaleV1 {
            try await call("PUT", v1("policy"), json: ["policy": p.text])
            return
        }
        var h = ["Accept": "application/hujson", "Content-Type": "application/hujson"]
        h["If-Match"] = p.etag
        _ = try await http.send("POST", tailnet("acl"), body: Data(p.text.utf8), headers: h)
    }

    func policyFile() async throws -> PolicyFile { try PolicyFile(try await policy()) }

    /// Makes these edits, unless someone else changed the file since.
    func change(_ file: PolicyFile, _ ops: [PolicyOp]) async throws {
        if !ops.isEmpty { try await save(try file.applying(ops)) }
    }

    func save(_ file: PolicyFile) async throws { try await replace(file.saved, with: file.text) }

    /// Fails with 412 when the policy isn't the old one anymore. Headscale
    /// before 0.30 doesn't check that, so ask it first.
    func replace(_ old: AdminPolicy, with text: String) async throws {
        let other = AdminError(status: 412, message: "Someone else changed the policy file in the meantime. Cancel this and open it again.")
        if old.etag == nil, try await policy().text != old.text { throw other }
        do { try await setPolicy(AdminPolicy(text: text, etag: old.etag)) } catch let e as AdminError where e.status == 412 { throw other }
    }

    /// What's wrong with a policy file, or nil when it's fine.
    func checkPolicy(_ text: String) async throws -> String? {
        if server == .headscaleV1 {
            do {
                try await call("POST", v1("policy", "check"), json: ["policy": text])
                return nil
            } catch let e as AdminError where e.status == 400 {
                return e.message
            }
        }
        do {
            // Tailscale takes JSON to mean the file, and a list to mean tests.
            let data = try await http.send("POST", tailnet("acl", "validate"), body: Data(text.utf8),
                                           headers: ["Content-Type": "application/hujson"]).data
            return AdminHTTP.explain(Self.object(data))
        } catch let e as AdminError where e.status == 400 {
            return e.message
        }
    }

    /// The rules of a policy file that apply to a user or an "IP:port".
    func previewPolicy(_ text: String, for what: String) async throws -> [AdminPolicyMatch] {
        struct Answer: Decodable { var matches: [AdminPolicyMatch]? }
        let data = try await http.send("POST", tailnet("acl", "preview"),
                                       query: [("type", what.contains("@") ? "user" : "ipport"), ("previewFor", what)],
                                       body: Data(text.utf8), headers: ["Content-Type": "application/hujson"]).data
        let a: Answer = try decode(data)
        return a.matches ?? []
    }

    /// Whether the policy lets this source reach a "host:port".
    func canReach(_ file: PolicyFile, from: String, to: String, proto: String) async throws -> PolicyTrial.Answer {
        let t = try PolicyTrial.file(file, from: from, to: to, proto: proto)
        let answer = PolicyTrial.answer(try await checkPolicy(t.with))
        // A file that is broken without the test says nothing about it.
        if answer != .yes, let problem = try await checkPolicy(t.without) { return .unclear(problem) }
        return answer
    }

    // MARK: services

    func services() async throws -> [AdminService] {
        struct Answer: Decodable { var vipServices: [AdminService]? }
        let a: Answer = try await get(tailnet("services"))
        return a.vipServices ?? []
    }

    func service(_ name: String) async throws -> AdminService { try await get(tailnet("services", name)) }

    /// Creates a service, or turns old into it.
    func putService(_ s: AdminService, old: AdminService? = nil) async throws {
        var o = try dictionary(s) as? [String: Any] ?? [:]
        if let old {
            // The API replaces the whole service, which has more than this app
            // knows, such as the Kubernetes operator's notes. So change only
            // what the user did, in what it is now.
            let was = try dictionary(old) as? [String: Any] ?? [:]
            o = o.filter { k, v in !(was[k] as AnyObject).isEqual(v) }
            o = Self.object(try await call("GET", tailnet("services", old.name))).merging(o) { $1 }
            o["id"] = nil // read-only
        }
        try await call("PUT", tailnet("services", old?.name ?? s.name), json: o)
    }

    func deleteService(_ name: String) async throws { try await call("DELETE", tailnet("services", name)) }

    func serviceHosts(_ name: String) async throws -> [AdminServiceHost] {
        struct Answer: Decodable { var hosts: [AdminServiceHost]? }
        let a: Answer = try await get(tailnet("services", name, "devices"))
        return a.hosts ?? []
    }

    func approveHost(_ service: String, _ device: String, _ on: Bool) async throws {
        try await call("POST", tailnet("services", service, "device", device, "approved"), json: ["approved": on])
    }

    // MARK: logs

    /// Newest first.
    func auditLog(since start: Date, to end: Date = .now, actor: String = "") async throws -> [AdminAudit] {
        struct Answer: Decodable { var logs: [AdminAudit]? }
        var q = [("start", Self.stamp(start)), ("end", Self.stamp(end))]
        if !actor.isEmpty { q.append(("actor", "~" + actor)) }
        let a: Answer = try await get(tailnet("logging", "configuration"), query: q)
        return (a.logs ?? []).sorted { $0.eventTime ?? .distantPast > $1.eventTime ?? .distantPast }
    }

    func flowLog(since start: Date, to end: Date = .now) async throws -> [AdminFlow] {
        struct Answer: Decodable { var logs: [AdminFlow]? }
        let a: Answer = try await get(tailnet("logging", "network"), query: [("start", Self.stamp(start)), ("end", Self.stamp(end))])
        return (a.logs ?? []).sorted { $0.start ?? .distantPast > $1.start ?? .distantPast }
    }

    enum LogKind: String, CaseIterable { case configuration, network }

    /// Nil when this kind of log isn't streamed.
    func logStream(_ k: LogKind) async throws -> AdminLogStream? {
        do {
            let s: AdminLogStream = try await get(tailnet("logging", k.rawValue, "stream"))
            return (s.destinationType ?? "").isEmpty ? nil : s
        } catch let e as AdminError where e.status == 404 { return nil }
    }

    func logStreamStatus(_ k: LogKind) async throws -> AdminLogStreamStatus {
        try await get(tailnet("logging", k.rawValue, "stream", "status"))
    }

    func setLogStream(_ k: LogKind, _ s: AdminLogStream) async throws {
        try await call("PUT", tailnet("logging", k.rawValue, "stream"), json: try dictionary(s))
    }

    func deleteLogStream(_ k: LogKind) async throws { try await call("DELETE", tailnet("logging", k.rawValue, "stream")) }

    func awsExternalID() async throws -> AdminAWSExternalID {
        try decode(try await call("POST", tailnet("aws-external-id"), json: ["reusable": true]))
    }

    func checkAWSRole(_ externalID: String, _ arn: String) async throws {
        try await call("POST", tailnet("aws-external-id", externalID, "validate-aws-trust-policy"), json: ["roleArn": arn])
    }

    // MARK: settings

    func settings() async throws -> AdminTailnetSettings { try await get(tailnet("settings")) }
    func setSetting(_ key: String, _ value: Any) async throws { try await call("PATCH", tailnet("settings"), json: [key: value]) }

    /// By type: account, support and security.
    func contacts() async throws -> [String: AdminContact] { try await get(tailnet("contacts")) }
    func setContact(_ type: String, _ email: String) async throws { try await call("PATCH", tailnet("contacts", type), json: ["email": email]) }
    func resendContact(_ type: String) async throws { try await call("POST", tailnet("contacts", type, "resend-verification-email")) }

    func webhooks() async throws -> [AdminWebhook] {
        struct Answer: Decodable { var webhooks: [AdminWebhook]? }
        let a: Answer = try await get(tailnet("webhooks"))
        return a.webhooks ?? []
    }

    func webhook(_ id: String) async throws -> AdminWebhook { try await get(v2("webhooks", id)) }

    func createWebhook(url: String, provider: String, events: [String]) async throws -> AdminWebhook {
        var b: [String: Any] = ["endpointUrl": url, "subscriptions": events]
        if !provider.isEmpty { b["providerType"] = provider }
        return try decode(try await call("POST", tailnet("webhooks"), json: b))
    }

    func setWebhook(_ id: String, events: [String]) async throws { try await call("PATCH", v2("webhooks", id), json: ["subscriptions": events]) }
    func deleteWebhook(_ id: String) async throws { try await call("DELETE", v2("webhooks", id)) }
    func testWebhook(_ id: String) async throws { try await call("POST", v2("webhooks", id, "test")) }
    /// Answers the new secret. The old one stops working.
    func rotateWebhook(_ id: String) async throws -> AdminWebhook { try decode(try await call("POST", v2("webhooks", id, "rotate"))) }

    func postures() async throws -> [AdminPosture] {
        struct Answer: Decodable { var integrations: [AdminPosture]? }
        let a: Answer = try await get(tailnet("posture", "integrations"))
        return a.integrations ?? []
    }

    /// Creates an integration, or changes the one with this ID. Nil leaves a
    /// value as it is, and so does an empty secret.
    func setPosture(_ id: String?, provider: String, cloudId: String?, clientId: String?, tenantId: String?, secret: String) async throws {
        var b = ["cloudId": cloudId, "clientId": clientId, "tenantId": tenantId].compactMapValues { $0 }
        if !secret.isEmpty { b["clientSecret"] = secret }
        if let id { try await call("PATCH", v2("posture", "integrations", id), json: b) }
        else {
            b["provider"] = provider
            try await call("POST", tailnet("posture", "integrations"), json: b.filter { !$0.value.isEmpty })
        }
    }

    func deletePosture(_ id: String) async throws { try await call("DELETE", v2("posture", "integrations", id)) }

    func oauthApps() async throws -> [AdminOAuthApp] {
        struct Answer: Decodable { var oauthApps: [AdminOAuthApp]? }
        let a: Answer = try await get(tailnet("oauth-apps"))
        return a.oauthApps ?? []
    }

    /// Creates an app, or changes the one with this ID. A new one has its secret.
    func setOAuthApp(_ id: String?, name: String, description: String, redirects: [String], scopes: [String],
                     attributes: [String]) async throws -> AdminOAuthApp {
        var b: [String: Any] = ["name": name, "description": description, "redirectURIs": redirects, "scopes": scopes]
        if !attributes.isEmpty || id != nil { b["allowedNodeAttributes"] = attributes }
        return try decode(try await call(id == nil ? "POST" : "PUT", tailnet("oauth-apps") + (id.map { [$0] } ?? []), json: b))
    }

    func deleteOAuthApp(_ id: String) async throws { try await call("DELETE", tailnet("oauth-apps", id)) }

    // MARK: any request

    /// Sends any request, for what has no screen here. Answers also when it
    /// fails, with the status.
    func raw(_ method: String, _ path: String, body: String) async throws -> (status: Int, text: String) {
        let parts = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let segments = parts[0].split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        let query = URLComponents(string: "/?" + (parts.count > 1 ? parts[1] : ""))?.queryItems ?? []
        // The policy file's comments come only when asked for.
        let policy = segments.last == "acl"
        do {
            let (data, resp) = try await http.send(
                method, segments, query: query.map { ($0.name, $0.value ?? "") },
                body: method == "GET" || body.isEmpty ? nil : Data(body.utf8),
                headers: policy ? ["Accept": "application/hujson"].merging(method == "POST" ? ["Content-Type": "application/hujson"] : [:]) { $1 } : [:])
            return (resp.statusCode, Self.readable(data, pretty: !policy))
        } catch let e as AdminError where e.status > 0 { return (e.status, e.message) }
    }

    private static func readable(_ data: Data, pretty: Bool) -> String {
        guard pretty, let o = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed),
              let out = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        else { return String(decoding: data, as: UTF8.self) }
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: organization

    func orgTailnets() async throws -> [AdminOrgTailnet] {
        struct Answer: Decodable { var tailnets: [AdminOrgTailnet]?; var cursor: String? }
        var out: [AdminOrgTailnet] = [], cursor = ""
        repeat {
            let a: Answer = try await get(v2("organizations", "-", "tailnets"), query: cursor.isEmpty ? [] : [("cursor", cursor)])
            out += a.tailnets ?? []
            cursor = a.cursor ?? ""
        } while !cursor.isEmpty
        return out
    }

    func createTailnet(_ name: String) async throws -> AdminNewTailnet {
        try decode(try await call("POST", v2("organizations", "-", "tailnets"), json: ["displayName": name]))
    }

    /// Deletes this key's own tailnet. Tailscale allows it for tailnets made through its API.
    func deleteTailnet() async throws { try await call("DELETE", v2("tailnet", "-")) }

    // MARK: a Headscale server

    struct ServerInfo {
        var version: String?
        var healthy: Bool?
        var problems: [String] = []
        /// The config file it runs with, as YAML. Headscale leaves secrets out.
        var config: String?
    }

    func serverInfo() async throws -> ServerInfo {
        var info = ServerInfo()
        info.version = Self.object(try await call("GET", ["version"]))["version"] as? String
        if server == .headscaleV1 {
            info.healthy = Self.object(try await call("GET", v1("health")))["databaseConnectivity"] as? Bool
            return info
        }
        let h = Self.object(try await call("GET", v0("health")))
        info.healthy = h["healthy"] as? Bool
        info.problems = (h["warnings"] as? [[String: Any]] ?? []).compactMap { $0["message"] as? String }
        info.config = (try? await call("GET", v0("config"))).map { String(decoding: $0, as: UTF8.self) }
        return info
    }
}

// MARK: Headscale's own shapes

extension AdminAPI {
    private static func object(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private static func list(_ data: Data, _ key: String) -> [[String: Any]] { object(data)[key] as? [[String: Any]] ?? [] }

    private static func date(_ v: Any?) -> Date? { (v as? String).flatMap(parseDate) }

    private static func authKey(_ o: [String: Any]) -> AdminKey {
        let owner = o["owner"] as? [String: Any]
        let user = owner?["user"] as? [String: Any]
        var k = AdminKey(id: o["id"] as? String ?? "", key: o["key"] as? String, keyType: "auth")
        k.description = o["description"] as? String
        k.created = date(o["created"])
        k.expires = date(o["expiry"])
        k.revoked = date(o["revoked"])
        k.used = o["used"] as? Bool
        k.owner = user?["loginName"] as? String
        k.capabilities = .init(devices: .init(create: .init(
            reusable: o["reusable"] as? Bool, ephemeral: o["ephemeral"] as? Bool,
            preauthorized: o["preapproved"] as? Bool, tags: owner?["tags"] as? [String])))
        return k
    }

    private static func oauthClient(_ o: [String: Any]) -> AdminKey {
        var k = AdminKey(id: o["id"] as? String ?? "", key: o["key"] as? String, keyType: "client")
        k.description = o["description"] as? String
        k.created = date(o["created"])
        k.revoked = date(o["revoked"])
        k.scopes = o["scopes"] as? [String]
        k.tags = o["tags"] as? [String]
        return k
    }

    private static func apiKey(_ o: [String: Any]) -> AdminKey {
        var k = AdminKey(id: o["id"] as? String ?? "", key: o["key"] as? String, keyType: "api")
        k.description = o["prefix"] as? String
        k.created = date(o["created"] ?? o["createdAt"])
        k.expires = date(o["expiry"] ?? o["expiration"])
        k.revoked = date(o["revoked"])
        return k
    }

    private static func v1AuthKey(_ o: [String: Any]) -> AdminKey {
        var k = AdminKey(id: o["id"] as? String ?? "", key: o["key"] as? String, keyType: "auth")
        k.description = (o["key"] as? String).flatMap { $0.contains("***") ? $0 : nil }
        k.created = date(o["createdAt"])
        k.expires = date(o["expiration"])
        k.used = o["used"] as? Bool
        k.owner = (o["user"] as? [String: Any])?["name"] as? String
        k.capabilities = .init(devices: .init(create: .init(
            reusable: o["reusable"] as? Bool, ephemeral: o["ephemeral"] as? Bool, tags: o["aclTags"] as? [String])))
        return k
    }

    fileprivate struct V1User: Decodable {
        var id: String
        var name: String?
        var displayName: String?
        var email: String?
        var provider: String?
        var createdAt: Date?

        var user: AdminUser {
            AdminUser(id: id, displayName: displayName, loginName: email.flatMap { $0.isEmpty ? nil : $0 } ?? name,
                      created: createdAt, name: name, email: email, provider: provider)
        }
    }

    fileprivate struct V1Node: Decodable {
        var id: String
        var name: String?
        var givenName: String?
        var user: V1User?
        var ipAddresses: [String]?
        var createdAt: Date?
        var lastSeen: Date?
        var expiry: Date?
        var online: Bool?
        var tags: [String]?
        var approvedRoutes: [String]?
        var availableRoutes: [String]?
        var nodeKey: String?
        var machineKey: String?

        var device: AdminDevice {
            AdminDevice(id: id, name: givenName, hostname: name, user: user?.user.loginName, addresses: ipAddresses,
                        created: createdAt, lastSeen: lastSeen, connectedToControl: online, expires: expiry,
                        keyExpiryDisabled: expiry?.known == nil, tags: tags, advertisedRoutes: availableRoutes,
                        enabledRoutes: approvedRoutes, nodeKey: nodeKey, machineKey: machineKey)
        }
    }
}
