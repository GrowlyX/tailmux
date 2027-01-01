import Foundation

/// The policy file, read into data. Edits change its text in place, so its
/// comments and layout stay.
struct PolicyFile {
    var text: String
    /// What the server has. It can be empty.
    private(set) var saved: AdminPolicy
    private(set) var json: [String: Any] = [:]
    /// The comment right above an entry, by the entry's JSON Pointer.
    private(set) var notes: [String: String] = [:]

    /// Applies edits to the text of a policy file. The app's is tailmux's Go core.
    typealias Editor = (_ text: String, _ ops: String) -> String

    init(_ p: AdminPolicy, editor: Editor = PolicyFile.core) throws {
        self = try Self.edited(p.text, p, [], editor)
    }

    private init(text: String, saved: AdminPolicy) {
        self.text = text
        self.saved = saved
    }

    func applying(_ ops: [PolicyOp], editor: Editor = PolicyFile.core) throws -> PolicyFile {
        try Self.edited(text, saved, ops, editor)
    }

    private static func edited(_ text: String, _ saved: AdminPolicy, _ ops: [PolicyOp], _ editor: Editor) throws -> PolicyFile {
        let answer = editor(text, "[" + ops.map(\.json).joined(separator: ",") + "]")
        let o = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [String: Any] ?? [:]
        if let e = o["error"] as? String { throw AdminError(status: 0, message: ops.isEmpty ? "The policy file can't be read: \(e)" : "That doesn't work: \(e)") }
        guard let new = o["text"] as? String, let json = o["json"] as? [String: Any] else {
            throw AdminError(status: 0, message: "The policy file isn't a JSON object.")
        }
        var f = PolicyFile(text: new, saved: saved)
        f.json = json
        f.notes = o["notes"] as? [String: String] ?? [:]
        return f
    }

    /// Where a part of the file is. Old files write "ACLs" for "acls", and
    /// the servers take both.
    func find(_ keys: [String]) -> (pointer: String, value: Any?) {
        var pointer = "", value: Any? = json
        for k in keys {
            let o = value as? [String: Any] ?? [:]
            let key = o[k] != nil ? k : o.keys.first { $0.lowercased() == k.lowercased() } ?? k
            pointer += "/" + PolicyOp.escape(key)
            value = o[key]
        }
        return (pointer, value)
    }

    /// Adds to a list, or a named value, and makes what's missing on the way.
    func adding(_ value: String, named name: String?, to path: [String], note: String = "") -> PolicyOp {
        for depth in stride(from: path.count, through: 0, by: -1) {
            let here = find(Array(path.prefix(depth)))
            guard here.value != nil else { continue }
            if depth == path.count {
                return PolicyOp("add", here.pointer + "/" + (name.map(PolicyOp.escape) ?? "-"), value, note: note.isEmpty ? nil : note)
            }
            var v = name.map { PolicyJSON.object([($0, value)]) } ?? "[\(value)]"
            for k in path[(depth + 1)...].reversed() { v = PolicyJSON.object([(k, v)]) }
            return PolicyOp("add", here.pointer + "/" + PolicyOp.escape(path[depth]), v)
        }
        return PolicyOp("add", "", value) // not reached, the file is an object
    }

    /// The names a rule can use.
    var names: [String] {
        func keys(_ k: String) -> [String] { (find([k]).value as? [String: Any] ?? [:]).keys.sorted() }
        return keys("groups") + keys("tagOwners") + keys("hosts") + keys("ipsets")
    }
}

/// One edit, see EditPolicy in ios/core.
struct PolicyOp: Equatable {
    var json: String

    init(_ op: String, _ path: String, _ value: String? = nil, note: String? = nil) {
        var members = [("op", PolicyJSON.text(op)), ("path", PolicyJSON.text(path))]
        if let value { members.append(("value", value)) }
        if let note { members.append(("note", PolicyJSON.text(note))) }
        json = PolicyJSON.object(members)
    }

    static func escape(_ key: String) -> String {
        key.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
    }
}

/// JSON with its keys in the order given. JSONSerialization shuffles them.
enum PolicyJSON {
    static func text(_ v: Any, pretty: Bool = false) -> String {
        var o: JSONSerialization.WritingOptions = [.fragmentsAllowed, .withoutEscapingSlashes, .sortedKeys]
        if pretty { o.insert(.prettyPrinted) }
        return (try? JSONSerialization.data(withJSONObject: v, options: o)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    static func object(_ members: [(String, String)]) -> String {
        "{" + members.map { text($0.0) + ": " + $0.1 }.joined(separator: ", ") + "}"
    }

    /// A list, also where the file has one text instead of a list of one.
    static func list(_ v: Any?) -> [String] { v as? [String] ?? (v as? String).map { [$0] } ?? [] }
}

/// A part of the policy file that has a form.
struct PolicyPart: Identifiable {
    struct Field: Identifiable {
        enum Names { case none, users, all }
        enum Kind { case list, text, flag, json, choice([String]) }

        /// The key in the file.
        var id: String
        var title: String
        var kind = Kind.list
        var prompt = ""
        var hint: String?
        var required = false
        /// What it offers from the file and the server.
        var names = Names.none
        var known: [String] = []
        /// The key's name in old files.
        var old: String?
        var tailscaleOnly = false
    }

    enum Shape {
        /// A list of rules with these fields.
        case rules([Field])
        /// Names, each with a list or a single value.
        case named(prefix: String, label: String, value: Field)
        /// One list.
        case single(Field)
    }

    var path: [String]
    var title: String
    /// What the Add menu and the form say. Lowercase, unless it's a name.
    var one: String
    var shape: Shape
    var hint: String?
    var tailscaleOnly = false

    var id: String { path.joined(separator: "/") }

    var fields: [Field] {
        switch shape {
        case .rules(let f): f
        case .named(_, _, let v), .single(let v): [v]
        }
    }

    static func all(_ list: [PolicyPart], _ api: AdminAPI) -> [PolicyPart] { list.filter { !$0.tailscaleOnly || api.isTailscale } }

    private static let from = Field(id: "src", title: "From", prompt: "group:dev", hint: "Users, groups, tags, hosts or IP ranges.", required: true, names: .all, known: ["*", "autogroup:member", "autogroup:admin", "autogroup:tagged"], old: "users")
    private static let posture = Field(id: "srcPosture", title: "Only from devices that match", prompt: "posture:latest", hint: "Device postures, from Definitions.", tailscaleOnly: true)

    static let policies: [PolicyPart] = [
        .init(path: ["grants"], title: "Grants", one: "grant", shape: .rules([
            from,
            .init(id: "dst", title: "To", prompt: "tag:server", required: true, names: .all, known: ["*", "autogroup:self", "autogroup:internet"]),
            .init(id: "ip", title: "Ports", prompt: "tcp:443", hint: "* for all. 443, tcp:443, or tcp:8000-8100 for some.", known: ["*", "tcp:443", "tcp:22", "icmp:*"]),
            .init(id: "via", title: "Through these routers", prompt: "tag:router"),
            posture,
            .init(id: "app", title: "App capabilities", kind: .json, hint: "JSON. What the source may do in an app on the destination."),
        ])),
        .init(path: ["acls"], title: "ACLs", one: "ACL rule", shape: .rules([
            .init(id: "action", title: "Action", kind: .choice(["accept"]), required: true),
            from,
            .init(id: "dst", title: "To", prompt: "tag:server:443", hint: "With ports, or :* for all.", required: true, names: .all, known: ["*:*", "autogroup:self:*", "autogroup:internet:*"], old: "ports"),
            .init(id: "proto", title: "Protocol", kind: .text, prompt: "tcp", hint: "Empty for TCP, UDP and ICMP."),
            posture,
        ])),
        .init(path: ["ssh"], title: "Tailscale SSH", one: "SSH rule", shape: .rules([
            .init(id: "action", title: "Action", kind: .choice(["accept", "check"]), hint: "Check asks the user to log in again first.", required: true),
            .init(id: "src", title: "From", prompt: "group:dev", required: true, names: .all, known: ["autogroup:member", "autogroup:admin"]),
            .init(id: "dst", title: "To", prompt: "tag:server", required: true, names: .all, known: ["autogroup:self"]),
            .init(id: "users", title: "Log in as", prompt: "root", required: true, known: ["autogroup:nonroot", "root"]),
            .init(id: "checkPeriod", title: "Ask again after", kind: .text, prompt: "12h", hint: "For Check. Empty for 12 hours."),
            .init(id: "acceptEnv", title: "Environment variables", prompt: "GIT_*"),
            .init(id: "recorder", title: "Record sessions on", prompt: "tag:recorder"),
            .init(id: "enforceRecorder", title: "Only when they can be recorded", kind: .flag),
            posture,
        ])),
        .init(path: ["nodeAttrs"], title: "Node attributes", one: "node attribute", shape: .rules([
            .init(id: "target", title: "Devices", prompt: "tag:server", required: true, names: .all, known: ["*", "autogroup:member"]),
            .init(id: "attr", title: "Attributes", prompt: "funnel", known: ["funnel", "mullvad", "drive:share", "drive:access"]),
            .init(id: "app", title: "Apps", kind: .json, hint: "JSON."),
        ]), hint: "Turns on features for some devices, such as Funnel."),
        .init(path: ["autoApprovers", "routes"], title: "Approved routes", one: "approved route", shape: .named(
            prefix: "", label: "Route", value: .init(id: "", title: "Advertised by", prompt: "tag:router", required: true, names: .all)
        ), hint: "Routes that nobody has to approve, when these devices advertise them."),
        .init(path: ["autoApprovers", "exitNode"], title: "Approved exit nodes", one: "approved exit nodes", shape: .single(
            .init(id: "", title: "Exit nodes", prompt: "tag:exit", names: .all)
        )),
        .init(path: ["autoApprovers", "services"], title: "Approved services", one: "approved service", shape: .named(
            prefix: "svc:", label: "Service", value: .init(id: "", title: "Served by", prompt: "tag:web", required: true, names: .all)
        ), hint: "Hosts of a service that nobody has to approve.", tailscaleOnly: true),
    ]

    static let definitions: [PolicyPart] = [
        .init(path: ["groups"], title: "Groups", one: "group", shape: .named(
            prefix: "group:", label: "Name", value: .init(id: "", title: "Members", prompt: "ann@example.com", names: .users))),
        .init(path: ["tagOwners"], title: "Tags", one: "tag", shape: .named(
            prefix: "tag:", label: "Name", value: .init(id: "", title: "Owners", prompt: "group:dev", hint: "They can put the tag on devices. Admins always can.", names: .all, known: ["autogroup:admin", "autogroup:member"]))),
        .init(path: ["hosts"], title: "Hosts", one: "host", shape: .named(
            prefix: "", label: "Name", value: .init(id: "", title: "IP address or range", kind: .text, prompt: "100.64.0.5", required: true))),
        .init(path: ["ipsets"], title: "IP sets", one: "IP set", shape: .named(
            prefix: "ipset:", label: "Name", value: .init(id: "", title: "Addresses", prompt: "add 10.0.0.0/16", hint: "Each can start with add or remove.", required: true)), tailscaleOnly: true),
        .init(path: ["postures"], title: "Device postures", one: "device posture", shape: .named(
            prefix: "posture:", label: "Name", value: .init(id: "", title: "Rules", prompt: "node:os == 'macos'", hint: "A device has to meet all of them.", required: true)), tailscaleOnly: true),
        .init(path: ["defaultSrcPosture"], title: "Default posture", one: "default posture", shape: .single(
            .init(id: "", title: "Every source must match", prompt: "posture:latest")), hint: "For rules that don't name a posture.", tailscaleOnly: true),
    ]

    static let tests: [PolicyPart] = [
        .init(path: ["tests"], title: "Tests", one: "test", shape: .rules([
            .init(id: "src", title: "From", kind: .text, prompt: "ann@example.com", required: true, old: "user"),
            .init(id: "proto", title: "Protocol", kind: .text, prompt: "tcp", hint: "Empty for TCP or UDP."),
            .init(id: "accept", title: "Must reach", prompt: "tag:server:22", old: "allow"),
            .init(id: "deny", title: "Must not reach", prompt: "tag:prod:5432"),
            .init(id: "srcPostureAttrs", title: "With these attributes", kind: .json, hint: "JSON, such as {\"node:os\": \"macos\"}."),
        ])),
        .init(path: ["sshTests"], title: "SSH tests", one: "SSH test", shape: .rules([
            .init(id: "src", title: "From", kind: .text, prompt: "ann@example.com", required: true),
            .init(id: "dst", title: "To", prompt: "tag:server", required: true, names: .all),
            .init(id: "accept", title: "May log in as", prompt: "root"),
            .init(id: "check", title: "May after a check", prompt: "root"),
            .init(id: "deny", title: "May not log in as", prompt: "root"),
        ])),
    ]
}

/// What a form holds for one entry of a section.
struct PolicyEntry: Identifiable {
    var section: PolicyPart
    /// Nil for a new one.
    var pointer: String?
    var name = ""
    var note = ""
    var lists: [String: [String]] = [:]
    var texts: [String: String] = [:]
    var flags: [String: Bool] = [:]
    /// The fields' keys as the file has them.
    private var keys: [String: String] = [:]

    var id: String { pointer ?? "new " + section.id }

    /// A new entry.
    init(_ s: PolicyPart) {
        section = s
        for f in s.fields { if case .choice(let c) = f.kind { texts[f.id] = c[0] } }
    }

    private init(_ s: PolicyPart, _ pointer: String, _ file: PolicyFile, _ value: Any) {
        section = s
        self.pointer = pointer
        note = file.notes[pointer] ?? ""
        let o = value as? [String: Any] ?? [:]
        for f in s.fields {
            var v: Any? = value
            if case .rules = s.shape {
                let key = [f.id, f.old].compactMap { k in k.flatMap { k in o.keys.first { $0.lowercased() == k.lowercased() } } }.first
                keys[f.id] = key
                v = key.flatMap { o[$0] }
            }
            switch f.kind {
            case .list: lists[f.id] = PolicyJSON.list(v)
            case .text, .choice: texts[f.id] = v.map { $0 as? String ?? PolicyJSON.text($0) } ?? ""
            case .flag: flags[f.id] = v as? Bool ?? false
            case .json: texts[f.id] = v.map { PolicyJSON.text($0, pretty: true) } ?? ""
            }
        }
    }

    /// A section's entries, in the file's order. Names come sorted.
    static func all(_ s: PolicyPart, in file: PolicyFile) -> [PolicyEntry] {
        let (pointer, value) = file.find(s.path)
        switch s.shape {
        case .rules:
            return (value as? [Any] ?? []).enumerated().map { PolicyEntry(s, "\(pointer)/\($0)", file, $1) }
        case .named:
            return (value as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map {
                var e = PolicyEntry(s, pointer + "/" + PolicyOp.escape($0.key), file, $0.value)
                e.name = $0.key
                return e
            }
        case .single:
            let e = value.map { PolicyEntry(s, pointer, file, $0) }
            return [e].compactMap { $0 }.filter { !($0.lists[""] ?? []).isEmpty }
        }
    }

    var complete: Bool {
        if case .named(let prefix, _, _) = section.shape, name.count <= prefix.count { return false }
        return section.fields.allSatisfy { f in !f.required || !(lists[f.id] ?? []).isEmpty || !(texts[f.id] ?? "").isEmpty }
    }

    /// The name of a field whose text isn't JSON.
    var broken: String? {
        section.fields.first { f in
            guard case .json = f.kind, let v = value(f) else { return false }
            return (try? JSONSerialization.jsonObject(with: Data(v.utf8))) == nil
        }?.title
    }

    /// A field as JSON, or nil when it's empty.
    private func value(_ f: PolicyPart.Field) -> String? {
        switch f.kind {
        case .list:
            let l = lists[f.id] ?? []
            return l.isEmpty ? nil : "[" + l.map { PolicyJSON.text($0) }.joined(separator: ", ") + "]"
        case .text, .choice: return (texts[f.id]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : PolicyJSON.text($0) }
        case .flag: return flags[f.id] == true ? "true" : nil
        case .json: return (texts[f.id]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// The edits that turn old into this. Without old, those that add it.
    func edits(from old: PolicyEntry?, in file: PolicyFile) -> [PolicyOp] {
        let f = section.fields
        guard let old, let pointer else {
            switch section.shape {
            case .rules: return added(PolicyJSON.object(f.compactMap { f in value(f).map { (f.id, $0) } }), nil, file)
            case .named: return added(value(f[0]) ?? "[]", name, file)
            case .single(let only):
                let (p, v) = file.find(section.path)
                if v != nil { return [PolicyOp("replace", p, value(only) ?? "[]")] }
                return [file.adding(value(only) ?? "[]", named: section.path.last, to: section.path.dropLast())]
            }
        }
        var ops: [PolicyOp] = []
        for f in f where value(f) != old.value(f) {
            if case .rules = section.shape {
                let at = pointer + "/" + PolicyOp.escape(keys[f.id] ?? f.id)
                if let v = value(f) { ops.append(PolicyOp(keys[f.id] == nil ? "add" : "replace", at, v)) }
                else { ops.append(PolicyOp("remove", at)) }
            } else {
                ops.append(PolicyOp("replace", pointer, value(f) ?? "[]"))
            }
        }
        if note != old.note { ops.append(PolicyOp("note", pointer, note: note)) }
        if name != old.name { ops.append(PolicyOp("rename", pointer, PolicyJSON.text(name))) }
        return ops
    }

    private func added(_ value: String, _ name: String?, _ file: PolicyFile) -> [PolicyOp] {
        let op = file.adding(value, named: name, to: section.path, note: note)
        // The first one comes with its section, and the comment after it.
        let (pointer, old) = file.find(section.path)
        guard old == nil, !note.isEmpty else { return [op] }
        return [op, PolicyOp("note", pointer + "/" + (name.map(PolicyOp.escape) ?? "0"), note: note)]
    }

    var removal: [PolicyOp] { pointer.map { [PolicyOp("remove", $0)] } ?? [] }

    // MARK: in a list

    var title: String {
        switch section.shape {
        case .named(let prefix, _, _): String(name.dropFirst(name.hasPrefix(prefix) ? prefix.count : 0))
        case .single(let f): (lists[f.id] ?? []).joined(separator: ", ")
        case .rules:
            (lists["src"] ?? lists["target"]).map { $0 == ["*"] ? "Everyone" : $0.joined(separator: ", ") } ?? texts["src"] ?? ""
        }
    }

    var summary: String {
        func words(_ k: String) -> String { (lists[k] ?? []).joined(separator: ", ") }
        let to = ["*": "everything", "*:*": "everything"][words("dst")] ?? words("dst")
        switch section.id {
        case "grants":
            let app = (texts["app"] ?? "").isEmpty ? nil : "app capabilities"
            return "to \(to) on " + [words("ip").isEmpty ? nil : words("ip") == "*" ? "all ports" : words("ip"), app].compactMap { $0 }.joined(separator: " and ")
        case "acls": return "to \(to)" + ((texts["proto"] ?? "").isEmpty ? "" : " over " + texts["proto"]!)
        case "ssh": return "to \(words("dst")) as \(words("users"))" + (texts["action"] == "check" ? ", with a check" : "")
        case "nodeAttrs": return [words("attr"), (texts["app"] ?? "").isEmpty ? "" : "apps"].filter { !$0.isEmpty }.joined(separator: ", ")
        case "tests": return [("reaches", "accept"), ("doesn't reach", "deny")].filter { !words($1).isEmpty }.map { "\($0) \(words($1))" }.joined(separator: ", ")
        case "sshTests":
            return "to \(words("dst")): " + [("as", "accept"), ("with a check as", "check"), ("not as", "deny")].filter { !words($1).isEmpty }.map { "\($0) \(words($1))" }.joined(separator: ", ")
        default:
            guard case .named = section.shape else { return "" }
            return [words(""), texts[""] ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }
}

/// Whether someone can reach something, tried against a policy file.
struct PolicyTrial {
    enum Answer: Equatable {
        case yes, no
        /// The server couldn't try it, and why.
        case unclear(String)
    }

    /// The file with this as its only test.
    static func file(_ f: PolicyFile, from: String, to: String, proto: String) throws -> (without: String, with: String) {
        try trial(f, from: from, to: to, proto: proto, editor: PolicyFile.core)
    }

    static func trial(_ f: PolicyFile, from: String, to: String, proto: String, editor: PolicyFile.Editor) throws -> (without: String, with: String) {
        let gone = ["tests", "sshTests"].map { f.find([$0]) }.filter { $0.value != nil }.map { PolicyOp("remove", $0.pointer) }
        let bare = try f.applying(gone, editor: editor)
        var test = [("src", PolicyJSON.text(from))]
        if !proto.isEmpty { test.append(("proto", PolicyJSON.text(proto))) }
        test.append(("accept", PolicyJSON.text([to])))
        return (bare.text, try bare.applying([bare.adding(PolicyJSON.object(test), named: nil, to: ["tests"])], editor: editor).text)
    }

    /// Reads the server's verdict on the file with the test.
    static func answer(_ problem: String?) -> Answer {
        guard let problem else { return .yes }
        let p = problem.lowercased() // Tailscale's words, and Headscale's
        return p.contains("got: drop") || p.contains("got denied") ? .no : .unclear(problem)
    }
}

/// The difference between two texts, with three lines around each change.
struct LineDiff: Identifiable {
    enum Kind { case same, added, removed, gap }
    var id: Int
    var kind: Kind
    /// In the new text, or for a removed line in the old one.
    var number: Int
    var text: String

    static func lines(from old: String, to new: String, around: Int = 3) -> [LineDiff] {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        let diff = b.difference(from: a)
        if diff.isEmpty { return [] }
        var removed: Set<Int> = [], added: Set<Int> = []
        for c in diff {
            switch c {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): added.insert(i)
            }
        }
        var all: [(Kind, Int, String)] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) { all.append((.removed, i + 1, a[i])); i += 1 }
            else if j < b.count, added.contains(j) { all.append((.added, j + 1, b[j])); j += 1 }
            else { all.append((.same, j + 1, b[j])); i += 1; j += 1 }
        }
        var keep = Set<Int>()
        for (n, l) in all.enumerated() where l.0 != .same { keep.formUnion(max(0, n - around)...min(all.count - 1, n + around)) }
        var out: [LineDiff] = [], last = -1
        for n in keep.sorted() {
            if n != last + 1 { out.append(LineDiff(id: -n - 1, kind: .gap, number: 0, text: "…")) }
            out.append(LineDiff(id: n, kind: all[n].0, number: all[n].1, text: all[n].2))
            last = n
        }
        if last < all.count - 1 { out.append(LineDiff(id: -all.count - 1, kind: .gap, number: 0, text: "…")) }
        return out
    }
}
