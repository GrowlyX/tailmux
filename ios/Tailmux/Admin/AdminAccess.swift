import SwiftUI
import TailmuxCore

extension PolicyFile {
    static func core(_ text: String, _ ops: String) -> String {
        let answer = text.withCString { t in
            ops.withCString { o in TailmuxEditPolicy(UnsafeMutablePointer(mutating: t), UnsafeMutablePointer(mutating: o)) }
        }
        guard let answer else { return "" }
        defer { free(answer) }
        return String(cString: answer)
    }
}

/// The policy file: in forms, or as text.
struct AdminAccess: View {
    @Environment(Admin.self) private var admin

    var body: some View {
        AdminPage("Access controls") {
            Pane {
                Card {
                    AdminLink("Policies", note: "Who can reach what.") { AdminPolicyPart(title: "Policies", sections: PolicyPart.policies) }
                    Hairline()
                    AdminLink("Tests", note: "Try it, and keep it from breaking.") { AdminPolicyTests() }
                    Hairline()
                    AdminLink("Definitions", note: "Groups, tags, hosts\(admin.api.isTailscale ? ", IP sets, postures" : "").") { AdminPolicyPart(title: "Definitions", sections: PolicyPart.definitions) }
                    Hairline()
                    AdminLink("JSON editor", note: "The whole file.") { AdminPolicyView() }
                }
                Footnote("They all change one policy file. The server checks it, runs its tests, and applies it to every device right away.")
            }
            Pane {
                Card {
                    Link(destination: URL(string: admin.api.isTailscale ? "https://tailscale.com/kb/1337/policy-syntax" : "https://headscale.net/stable/ref/policy/")!) {
                        HStack {
                            Text("How to write policies").font(.subheadline).foregroundStyle(Theme.fg)
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.caption2.weight(.semibold)).foregroundStyle(Theme.fg2)
                        }
                        .row()
                    }
                }
            }
        }
    }
}

/// Sections of the policy file, each in its own pane.
struct AdminPolicyPart: View {
    @Environment(Admin.self) private var admin
    var title: String
    var sections: [PolicyPart]

    var body: some View {
        AdminPage(title) { PolicySections(sections: PolicyPart.all(sections, admin.api)) { _ in EmptyView() } }
    }
}

/// The entries of some sections, a form for each, and a menu to add more.
struct PolicySections<Top: View>: View {
    @Environment(Admin.self) private var admin
    var sections: [PolicyPart]
    var none = "Nothing here yet"
    @ViewBuilder var top: (PolicyFile) -> Top
    @State private var editing: Edit?

    private struct Edit: Identifiable {
        let id = UUID()
        var entry: PolicyEntry
        var file: PolicyFile
    }

    var body: some View {
        Load { try await $0.api.policyFile() } content: { file in
            top(file)
            let found = sections.map { ($0, PolicyEntry.all($0, in: file)) }.filter { !$0.1.isEmpty }
            if found.isEmpty { Pane { EmptyNote(none) } }
            ForEach(found, id: \.0.id) { section, entries in
                Pane(section.title) {
                    Rows(entries) { e in
                        Button { editing = Edit(entry: e, file: file) } label: { row(e) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("entry-\(section.id)-\(e.title)")
                    }
                    if let hint = section.hint { Footnote(hint) }
                }
            }
            Menu {
                ForEach(sections.filter { s in if case .single = s.shape { !found.contains { $0.0.id == s.id } } else { true } }) { s in
                    Button(s.one.prefix(1).uppercased() + s.one.dropFirst()) { editing = Edit(entry: PolicyEntry(s), file: file) }
                }
            } label: {
                Text("Add")
            }
            .menuStyle(.button)
            .buttonStyle(PillButtonStyle(prominent: true, size: .wide))
            .accessibilityIdentifier("policy-add")
        }
        .sheet(item: $editing) { PolicyEntryForm(old: $0.entry, file: $0.file).environment(admin) }
        .task { if admin.users.isEmpty { await admin.loadNames() } }
    }

    private func row(_ e: PolicyEntry) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                if !e.note.isEmpty { Text(e.note).font(.caption).foregroundStyle(Theme.fg2).lineLimit(2) }
                Text(e.title.isEmpty ? "Nobody" : e.title).font(.subheadline).foregroundStyle(Theme.fg)
                if !e.summary.isEmpty { Text(e.summary).font(.caption).foregroundStyle(Theme.fg2).lineLimit(3) }
            }
            Spacer(minLength: 6)
            Chevron()
        }
        .row()
        .accessibilityElement(children: .combine)
    }
}

private struct PolicyEntryForm: View {
    @Environment(Admin.self) private var admin
    var old: PolicyEntry
    var file: PolicyFile
    @State private var entry: PolicyEntry

    init(old: PolicyEntry, file: PolicyFile) {
        self.old = old
        self.file = file
        _entry = State(initialValue: old)
    }

    private var new: Bool { old.pointer == nil }

    var body: some View {
        AdminForm(title: new ? "New \(entry.section.one)" : entry.section.one.prefix(1).uppercased() + entry.section.one.dropFirst(), valid: entry.complete && entry.broken == nil, save: {
            try await $0.api.change(file, entry.edits(from: new ? nil : old, in: file))
        }, remove: new ? nil : ("Delete this?", { try await $0.api.change(file, old.removal) })) {
            if case .named(let prefix, let label, _) = entry.section.shape {
                Pane {
                    Card {
                        FormText(label, prompt: prefix.isEmpty ? (label == "Route" ? "10.0.0.0/16" : "web") : "", hint: new ? nil : "Rules that use the old name have to be changed too.", text: Binding(
                            get: { String(entry.name.dropFirst(entry.name.hasPrefix(prefix) ? prefix.count : 0)) },
                            set: { entry.name = prefix + $0.trimmingCharacters(in: .whitespaces) }
                        ))
                    }
                }
            }
            ForEach(entry.section.fields.filter { admin.api.isTailscale || !$0.tailscaleOnly }) { f in field(f) }
            if case .single = entry.section.shape {} else {
                Pane { Card { FormText("Note", hint: "A comment above it in the file.", text: $entry.note) } }
            }
        }
    }

    @ViewBuilder private func field(_ f: PolicyPart.Field) -> some View {
        switch f.kind {
        case .list: FormList(title: f.title, prompt: f.prompt, hint: f.hint, known: known(f), items: bind(\.lists, f.id, []))
        case .text: Pane { Card { FormText(f.title, prompt: f.prompt, hint: f.hint, text: bind(\.texts, f.id, "")) } }
        case .flag: Pane { Card { FormSwitch(f.title, f.hint, on: bind(\.flags, f.id, false)) } }
        case .choice(let options):
            // ACLs only have "accept".
            if options.count > 1 {
                Pane {
                    Card { MenuRow(title: f.title, options: options, selection: bind(\.texts, f.id, "")) }
                    if let h = f.hint { Footnote(h) }
                }
            }
        case .json:
            Pane(f.title) {
                CodeEditor(text: bind(\.texts, f.id, ""), numbers: false)
                    .frame(height: 130)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
                if entry.broken == f.title { Notice(text: "This isn't a JSON object yet.") }
                if let h = f.hint { Footnote(h) }
            }
        }
    }

    private func bind<V>(_ values: WritableKeyPath<PolicyEntry, [String: V]>, _ key: String, _ empty: V) -> Binding<V> {
        Binding(get: { entry[keyPath: values][key] ?? empty }, set: { entry[keyPath: values][key] = $0 })
    }

    private func known(_ f: PolicyPart.Field) -> [String] {
        guard f.names != .none else { return f.known }
        // ACLs and tests name ports too. Those are typed.
        let ports = f.prompt.split(separator: ":").count > 2
        let users = admin.users.compactMap(\.loginName).filter { $0.contains("@") }
        if f.names == .users { return users }
        return f.known + (ports ? file.names.map { $0 + ":*" } : file.names + users)
    }
}

/// Tests in the file, and one to try without saving it.
struct AdminPolicyTests: View {
    @Environment(Admin.self) private var admin
    @State private var from = ""
    @State private var to = ""
    @State private var proto = "tcp"
    @State private var answer: PolicyTrial.Answer?
    @State private var results: String??
    @State private var busy = false

    var body: some View {
        AdminPage("Tests") {
            PolicySections(sections: PolicyPart.tests, none: "No saved tests") { file in
                Pane("Can it connect?") {
                    Card {
                        FormText("From", prompt: "ann@example.com", hint: "A user, group, tag, host or IP address.", keyboard: .emailAddress, text: $from)
                        Hairline()
                        FormText("To", prompt: "tag:server:443", hint: "With a port.", keyboard: .emailAddress, text: $to)
                        Hairline()
                        MenuRow(title: "Protocol", options: ["tcp", "udp"], name: { $0.uppercased() }, selection: $proto)
                        Hairline()
                        action("Try it") {
                            let asked = [from, to, proto]
                            let a = try await admin.api.canReach(file, from: clean(from), to: clean(to), proto: proto)
                            if asked == [from, to, proto] { answer = a }
                        }
                            .disabled(clean(from).isEmpty || clean(to).isEmpty)
                        if let answer {
                            Hairline()
                            switch answer {
                            case .yes: Notice(text: "Yes, the policy allows it.", color: Theme.green)
                            case .no: Notice(text: "No, the policy doesn't allow it.", color: Theme.red)
                            case .unclear(let why): Notice(text: why)
                            }
                        }
                    }
                    Footnote("Asks the server about the saved policy. Nothing is changed or sent to the devices.")
                }
                Pane {
                    Card {
                        action("Run the saved tests") { results = .some(try await admin.api.checkPolicy(file.text)) }
                        if let results {
                            Hairline()
                            Notice(text: results ?? "They all pass.", color: results == nil ? Theme.green : Theme.red)
                        }
                    }
                }
            }
        }
        .onChange(of: [from, to, proto]) { answer = nil }
        .onChange(of: admin.revision) { answer = nil; results = nil }
    }

    private func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func action(_ title: String, _ go: @escaping () async throws -> Void) -> some View {
        Button {
            busy = true
            Task {
                do { try await go() } catch { admin.error = Admin.explain(error, admin.api) }
                busy = false
            }
        } label: {
            HStack { Text(title).font(.subheadline).foregroundStyle(Theme.fg); Spacer(); if busy { ProgressView().controlSize(.mini) } }.row()
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }
}
