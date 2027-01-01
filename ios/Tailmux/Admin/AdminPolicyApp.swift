import Foundation

/// An app connector's app. It's a part of the policy file.
struct PolicyApp: Identifiable {
    static let key = "tailscale.com/app-connectors"

    /// Nil for a new one.
    var pointer: String?
    var name = ""
    var connectors: [String] = []
    var domains: [String] = []
    var routes: [String] = []
    /// A list of domains that Tailscale keeps, or empty.
    var preset = ""

    var id: String { pointer ?? "new" }

    static let presets = ["github", "google-workspace", "microsoft-365", "okta", "salesforce", "salesforce-hyperforce",
                          "confluence", "jira", "stripe", "aws-cloudfront-global", "oracle-osn-global"]

    static func name(_ preset: String) -> String {
        ["": "My own domains", "github": "GitHub", "google-workspace": "Google Workspace", "microsoft-365": "Microsoft 365",
         "salesforce-hyperforce": "Salesforce Hyperforce", "aws-cloudfront-global": "AWS CloudFront", "oracle-osn-global": "Oracle services network"][preset] ?? preset.capitalized
    }

    static func all(in file: PolicyFile) -> [PolicyApp] {
        let (pointer, value) = file.find(["nodeAttrs"])
        var out: [PolicyApp] = []
        for (i, a) in (value as? [[String: Any]] ?? []).enumerated() {
            for (j, o) in ((a["app"] as? [String: Any])?[key] as? [[String: Any]] ?? []).enumerated() {
                out.append(PolicyApp(pointer: "\(pointer)/\(i)/app/\(PolicyOp.escape(key))/\(j)", name: o["name"] as? String ?? "",
                                     connectors: PolicyJSON.list(o["connectors"]), domains: PolicyJSON.list(o["domains"]),
                                     routes: PolicyJSON.list(o["routes"]), preset: o["presetAppID"] as? String ?? ""))
            }
        }
        return out
    }

    private var members: [(String, String?)] {
        func list(_ l: [String]) -> String? { l.isEmpty ? nil : "[" + l.map { PolicyJSON.text($0) }.joined(separator: ", ") + "]" }
        return [("name", PolicyJSON.text(name)), ("connectors", list(connectors)), ("presetAppID", preset.isEmpty ? nil : PolicyJSON.text(preset)),
                ("domains", preset.isEmpty ? list(domains) : nil), ("routes", list(routes))]
    }

    /// The file with this app in place of old, or added. Its connectors need
    /// their tags, and with approve their routes too.
    func saved(in file: PolicyFile, old: PolicyApp?, approve: Bool, editor: PolicyFile.Editor = PolicyFile.core) throws -> PolicyFile {
        var file = file
        func edit(_ op: PolicyOp) throws { file = try file.applying([op], editor: editor) }
        if let old, let pointer {
            for (new, was) in zip(members, old.members) where new.1 != was.1 {
                let at = pointer + "/" + new.0
                try edit(new.1 == nil ? PolicyOp("remove", at) : PolicyOp(was.1 == nil ? "add" : "replace", at, new.1))
            }
        } else {
            let app = PolicyJSON.object(members.compactMap { m in m.1.map { (m.0, $0) } })
            if let first = Self.all(in: file).first?.pointer {
                try edit(PolicyOp("add", first[..<first.lastIndex(of: "/")!] + "/-", app))
            } else {
                let apps = PolicyJSON.object([("target", PolicyJSON.text(["*"])), ("app", PolicyJSON.object([(Self.key, "[\(app)]")]))])
                try edit(file.adding(apps, named: nil, to: ["nodeAttrs"]))
            }
        }
        for tag in connectors where tag.hasPrefix("tag:") {
            if (file.find(["tagOwners"]).value as? [String: Any])?[tag] == nil {
                try edit(file.adding(PolicyJSON.text(["autogroup:admin"]), named: tag, to: ["tagOwners"]))
            }
            guard approve else { continue }
            for route in ["0.0.0.0/0", "::/0"] {
                let (pointer, value) = file.find(["autoApprovers", "routes", route])
                if value == nil { try edit(file.adding(PolicyJSON.text([tag]), named: route, to: ["autoApprovers", "routes"])) }
                else if !PolicyJSON.list(value).contains(tag) { try edit(PolicyOp("add", pointer + "/-", PolicyJSON.text(tag))) }
            }
        }
        return file
    }

    /// Whether the connectors' routes work without an admin's approval.
    func approved(in file: PolicyFile) -> Bool {
        ["0.0.0.0/0", "::/0"].allSatisfy { r in
            let who = PolicyJSON.list(file.find(["autoApprovers", "routes", r]).value)
            return connectors.allSatisfy { $0 == "*" || who.contains($0) }
        }
    }

    /// Takes the app out, and what only held it.
    func removal(from file: PolicyFile) -> [PolicyOp] {
        guard let pointer else { return [] }
        let parts = pointer.components(separatedBy: "/") // "", nodeAttrs, i, app, key, j
        guard Self.all(in: file).filter({ $0.pointer?.hasPrefix(parts[..<5].joined(separator: "/") + "/") == true }).count == 1,
              let i = Int(parts[2]), let entry = (file.find(["nodeAttrs"]).value as? [[String: Any]])?[i] else { return [PolicyOp("remove", pointer)] }
        let apps = entry["app"] as? [String: Any] ?? [:]
        let depth = apps.count > 1 ? 5 : Set(entry.keys).isSubset(of: ["target", "app"]) ? 3 : 4
        return [PolicyOp("remove", parts[..<depth].joined(separator: "/"))]
    }
}
