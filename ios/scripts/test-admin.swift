// Checks the admin panel's API client with canned answers. From ios:
// swiftc -swift-version 5 Tailmux/Admin/Admin{Models,API,Policy,PolicyApp}.swift scripts/test-admin.swift -o build/test-admin && build/test-admin
import Foundation

extension PolicyFile {
    /// The app's editor is in Go and has its own tests. This one only reads.
    static func core(_ text: String, _ ops: String) -> String { #"{"text": "", "json": {}}"# }
}

/// A made-up Tailscale key, written so that scanners for leaked keys don't report it.
func made(_ rest: String) -> String { "tskey-" + rest }

/// Answers each request from a list, and keeps what was asked.
final class Canned: URLProtocol {
    struct Answer { var status = 200; var body = "{}"; var headers: [String: String] = [:] }

    static var answers: [String: [Answer]] = [:]
    static var asked: [(line: String, auth: String, body: String)] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!, line = "\(request.httpMethod!) \(url.path)"
        var body = Data()
        if let s = request.httpBodyStream {
            s.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while case let n = s.read(&buf, maxLength: buf.count), n > 0 { body.append(contentsOf: buf[..<n]) }
        }
        Self.asked.append((line + (url.query.map { "?" + $0 } ?? ""), request.value(forHTTPHeaderField: "Authorization") ?? "", String(decoding: body, as: UTF8.self)))
        var a = Answer(status: 404, body: "not found")
        if let all = Self.answers[line], let first = all.first {
            a = first
            if all.count > 1 { Self.answers[line]!.removeFirst() }
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: a.status, httpVersion: nil, headerFields: a.headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(a.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    static func session(_ answers: [String: [Answer]]) -> URLSession {
        self.answers = answers
        asked = []
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Canned.self]
        return URLSession(configuration: cfg)
    }
}

@main
enum AdminTests {
    static let base = URL(string: "https://server.example.com")!

    static func main() async throws {
        try await servers()
        try await clients()
        try await headscale()
        try await services()
        dates()
        reasons()
        try policies()
        diffs()
        print("admin: ok")
    }

    static func connect(_ secret: String, tailscale: Bool = false, _ answers: [String: [Canned.Answer]]) async throws -> AdminAPI {
        try await AdminAPI.connect(base: base, secret: secret, tailscale: tailscale, session: Canned.session(answers))
    }

    /// Finds out which API a server has.
    static func servers() async throws {
        let devices = "GET /api/v2/tailnet/-/devices"
        var api = try await connect("hskey-api-abc-def", [devices: [.init()]])
        precondition(api.server == .headscale)
        precondition(Canned.asked[0].auth == "Bearer hskey-api-abc-def")
        api = try await connect("hskey-api-abc-def", ["GET /api/v1/node": [.init()]])
        precondition(api.server == .headscaleV1)
        api = try await connect(made("api-k1-x"), tailscale: true, [devices: [.init()]])
        precondition(api.server == .tailscale && api.isOwn(AdminKey(id: "k1")) && !api.isOwn(AdminKey(id: "k")))
        do {
            _ = try await connect("wrong", tailscale: true, [devices: [.init(status: 401, body: #"{"message":"API token invalid"}"#)]])
            preconditionFailure("connected with a wrong key")
        } catch let e as AdminError { precondition(e.status == 401 && e.message == "API token invalid") }
    }

    /// An OAuth client gets a token, and a new one when the old one stops working.
    static func clients() async throws {
        let token = "POST /api/v2/oauth/token", devices = "GET /api/v2/tailnet/-/devices"
        _ = try await connect(made("client-k9-s+1"), tailscale: true, [
            token: [.init(body: #"{"access_token":"one","expires_in":3600}"#), .init(body: #"{"access_token":"two","expires_in":3600}"#)],
            devices: [.init(status: 401), .init()],
        ])
        precondition(Canned.asked.map(\.auth) == ["", "Bearer one", "", "Bearer two"])
        precondition(Canned.asked[0].body.contains("client_id=k9&") && Canned.asked[0].body.hasSuffix("-k9-s%2B1")) // the secret, with its + escaped
        // A client that may not list devices still works for the rest.
        let narrow = try await connect("hskey-client-k9-s", [token: [.init(body: #"{"access_token":"one"}"#)]])
        precondition(narrow.server == .headscale)
    }

    static func headscale() async throws {
        let api = try await connect("hskey-api-abc-def", ["GET /api/v1/node": [.init(body: #"""
        {"nodes":[{"id":"7","name":"web","givenName":"web-1","user":{"id":"1","name":"bob","email":""},"ipAddresses":["100.64.0.7"],
          "expiry":"0001-01-01T00:00:00Z","online":true,"tags":["tag:ci"],"approvedRoutes":["10.0.0.0/24"],"availableRoutes":["10.0.0.0/24","10.1.0.0/24"]}]}
        """#)], "GET /api/v1/policy": [.init(status: 500, body: #"{"message":"acl policy not found"}"#)],
            "DELETE /api/v1/apikey/abc": [.init()]])
        let d = try await api.devices()[0]
        precondition(d.ref == "7" && d.online && d.keyExpiryDisabled == true && d.user == "bob" && d.waitingRoutes == 1)
        let policy = try await api.policy()
        precondition(policy.text.isEmpty)
        var key = AdminKey(id: "3", keyType: "api")
        key.description = "hskey-api-abc-***"
        precondition(api.isOwn(key))
        try await api.revoke(key)
        precondition(AdminAPI.authID("https://hs.example.com/register/hskey-authreq-x?a=b") == "hskey-authreq-x")
    }

    /// A save keeps what the app doesn't know, and what someone else changed.
    static func services() async throws {
        let api = try await connect(made("api-k1-x"), tailscale: true, [
            "GET /api/v2/tailnet/-/devices": [.init()],
            "GET /api/v2/tailnet/-/services/svc:web": [.init(body: #"{"name":"svc:web","addrs":["100.1.1.2"],"comment":"old","ports":["tcp:80"],"annotations":{"owner":"k8s"}}"#)],
            "PUT /api/v2/tailnet/-/services/svc:web": [.init()],
            "GET /api/v2/tailnet/-/users": [.init(body: #"{"users":[{"id":"1","type":"shared"}]}"#)],
        ])
        let users = try await api.users()
        precondition(users.first?.type == "shared" && Canned.asked.last!.line.hasSuffix("?type=all"))
        let old = AdminService(name: "svc:web", addrs: ["100.1.1.1"], comment: "old", ports: ["tcp:80"])
        var new = old
        new.comment = "new"
        try await api.putService(new, old: old)
        let sent = try JSONSerialization.jsonObject(with: Data(Canned.asked.last!.body.utf8)) as! [String: Any]
        precondition(sent["comment"] as? String == "new" && sent["addrs"] as? [String] == ["100.1.1.2"] && sent["annotations"] != nil)
    }

    static func dates() {
        precondition(AdminAPI.parseDate("2027-01-02T03:04:05.123456789Z")!.timeIntervalSince(AdminAPI.parseDate("2027-01-02T03:04:05Z")!) > 0.1)
        precondition(AdminAPI.parseDate("2027-01-02T03:04:05+02:00") == AdminAPI.parseDate("2027-01-02T01:04:05Z"))
        precondition(AdminAPI.parseDate("0001-01-01T00:00:00Z")?.known == nil && AdminAPI.parseDate("") == nil)
    }

    static func reasons() {
        func reason(_ body: String) -> String {
            AdminHTTP.reason(Data(body.utf8), HTTPURLResponse(url: base, statusCode: 400, httpVersion: nil, headerFields: nil)!)
        }
        precondition(reason(#"{"message":"test(s) failed","data":[{"user":"ann","errors":["got: Drop"]}]}"#) == "test(s) failed\nann: got: Drop")
        precondition(reason(#"{"title":"Bad","errors":[{"location":"body.name","message":"too long"}]}"#) == "Bad\nbody.name: too long")
        precondition(reason("plain text") == "plain text")
        precondition(reason("<html>").hasSuffix("(400)"))
    }

    /// What the forms ask the editor to change.
    static func policies() throws {
        var asked = ""
        let editor: PolicyFile.Editor = { text, ops in
            asked = ops
            return #"{"text": \#(PolicyJSON.text(text)), "json": \#(text), "notes": {"/Groups/group:a": "The team."}}"#
        }
        let text = #"{"Groups": {"group:a": ["ann@example.com"]}, "acls": [{"action": "accept", "users": ["*"], "ports": ["*:*"], "x": 1}], "nodeAttrs": [{"target": ["*"], "app": {"tailscale.com/app-connectors": [{"name": "A", "connectors": ["tag:c"], "domains": ["a.com"]}]}}]}"#
        let file = try PolicyFile(AdminPolicy(text: text, etag: "1"), editor: editor)

        // Old files have other names for some keys, and keep them.
        var group = PolicyEntry.all(PolicyPart.definitions[0], in: file)[0]
        precondition(group.title == "a" && group.note == "The team.")
        let was = group
        group.lists[""] = ["ann@example.com", "bob@example.com"]
        group.name = "group:b"
        precondition(group.edits(from: was, in: file).map(\.json) == [
            #"{"op": "replace", "path": "/Groups/group:a", "value": ["ann@example.com", "bob@example.com"]}"#,
            #"{"op": "rename", "path": "/Groups/group:a", "value": "group:b"}"#,
        ])
        let acls = PolicyPart.policies.first { $0.id == "acls" }!
        var acl = PolicyEntry.all(acls, in: file)[0]
        let old = acl
        precondition(acl.title == "Everyone" && acl.summary == "to everything")
        acl.lists["src"] = ["group:a"]
        acl.texts["proto"] = "tcp"
        precondition(acl.edits(from: old, in: file).map(\.json) == [
            #"{"op": "replace", "path": "/acls/0/users", "value": ["group:a"]}"#, #"{"op": "add", "path": "/acls/0/proto", "value": "tcp"}"#,
        ])

        // What's missing on the way is made too.
        var route = PolicyEntry(PolicyPart.policies.first { $0.id == "autoApprovers/routes" }!)
        route.name = "10.0.0.0/8"
        route.lists[""] = ["tag:c"]
        precondition(route.complete)
        precondition(route.edits(from: nil, in: file).map(\.json) == [#"{"op": "add", "path": "/autoApprovers", "value": {"routes": {"10.0.0.0/8": ["tag:c"]}}}"#])

        // The last app goes with the entry that only held it.
        precondition(PolicyApp.all(in: file)[0].removal(from: file).map(\.json) == [#"{"op": "remove", "path": "/nodeAttrs/0"}"#])
        var app = PolicyApp()
        app.name = "B"
        app.domains = ["b.com"]
        app.connectors = ["*"]
        _ = try app.saved(in: file, old: nil, approve: true, editor: editor)
        precondition(asked == #"[{"op": "add", "path": "/nodeAttrs/0/app/tailscale.com~1app-connectors/-", "value": {"name": "B", "connectors": ["*"], "domains": ["b.com"]}}]"#)

        precondition(PolicyTrial.answer(nil) == .yes)
        precondition(PolicyTrial.answer("test(s) failed\nann: address \"web:22\": want: Accept, got: Drop") == .no)
        precondition(PolicyTrial.answer("ann -> web:22: expected ALLOWED, got DENIED") == .no)
        precondition(PolicyTrial.answer("user not found") == .unclear("user not found"))
    }

    static func diffs() {
        precondition(LineDiff.lines(from: "a\nb", to: "a\nb").isEmpty)
        let d = LineDiff.lines(from: "1\n2\n3\n4\n5\n6", to: "1\n2\n3\n4\nfive\n6", around: 1)
        precondition(d.map { "\($0.kind) \($0.number) \($0.text)" } == ["gap 0 …", "same 4 4", "removed 5 5", "added 5 five", "same 6 6"])
        precondition(Set(d.map(\.id)).count == d.count)
    }
}
