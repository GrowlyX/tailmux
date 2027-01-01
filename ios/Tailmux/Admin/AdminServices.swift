import SwiftUI

/// Tailscale Services: names and addresses that several devices can serve.
struct AdminServices: View {
    @Environment(Admin.self) private var admin
    @State private var adding = false

    var body: some View {
        AdminPage("Services") {
            Load { try await $0.api.services() } content: { list in
                Pane {
                    if list.isEmpty { EmptyNote("No services") } else {
                        Rows(list.sorted { $0.label < $1.label }) { s in
                            AdminLink(s.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? s.label, note: (s.ports ?? []).joined(separator: ", "), value: s.addrs?.first) { AdminServiceView(name: s.name) }
                        }
                    }
                }
            }
            Button("Add service") { adding = true }.buttonStyle(PillButtonStyle(prominent: true, size: .wide))
        }
        .sheet(isPresented: $adding) { ServiceForm().environment(admin) }
    }
}

struct AdminServiceView: View {
    @Environment(Admin.self) private var admin
    @Environment(\.dismiss) private var dismiss
    @State var name: String
    @State private var editing: AdminService?

    var body: some View {
        AdminPage(name.replacingOccurrences(of: "svc:", with: "")) {
            Load { try await $0.api.service(name) } content: { s in
                Pane {
                    Card {
                        ValueRow("Name", s.name)
                        if let d = s.displayName, !d.isEmpty { Hairline(); ValueRow("Shown as", d) }
                        ForEach(s.addrs ?? [], id: \.self) { a in Hairline(); ValueRow(a.contains(":") ? "IPv6" : "IPv4", a, mono: true) }
                        Hairline()
                        ValueRow("Ports", (s.ports ?? []).joined(separator: "\n"))
                        if let t = s.tags, !t.isEmpty { Hairline(); ValueRow("Tags", t.joined(separator: "\n")) }
                        if let c = s.comment, !c.isEmpty { Hairline(); ValueRow("Comment", c) }
                        Hairline()
                        Button { editing = s } label: { Text("Edit").font(.subheadline).foregroundStyle(Theme.fg).row() }.buttonStyle(.plain)
                    }
                }
            }
            Load { a -> [AdminServiceHost] in
                if a.devices.isEmpty { _ = try? await a.loadDevices() }
                return try await a.api.serviceHosts(name)
            } content: { hosts in
                Pane("Served by") {
                    if hosts.isEmpty { EmptyNote("No device serves it yet") } else {
                        Rows(hosts) { h in
                            AdminSwitch(admin.deviceName(h.stableNodeID) ?? h.stableNodeID,
                                        h.approvalLevel == "approved:auto" ? "Approved by the policy file" : h.configured.map { "Setup: \($0)" } ?? "", on: h.approved) {
                                try await $0.approveHost(name, h.stableNodeID, $1)
                            }
                        }
                    }
                }
            }
            Pane { Card { AdminAction("Delete", ask: ("Delete \(name)?", "Its name and addresses stop working."), destructive: true, leaves: true) { try await $0.deleteService(name) } } }
        }
        .sheet(item: $editing) { s in ServiceForm(old: s) { name = $0 }.environment(admin) }
    }
}

private struct ServiceForm: View {
    @Environment(Admin.self) private var admin
    var old: AdminService?
    var renamed: (String) -> Void = { _ in }
    @State private var s: AdminService
    @State private var label: String
    @State private var display: String
    @State private var comment: String
    @State private var ports: [String]
    @State private var tags: [String]

    init(old: AdminService? = nil, renamed: @escaping (String) -> Void = { _ in }) {
        self.old = old
        self.renamed = renamed
        _s = State(initialValue: old ?? AdminService(name: ""))
        _label = State(initialValue: old?.label ?? "")
        _display = State(initialValue: old?.displayName ?? "")
        _comment = State(initialValue: old?.comment ?? "")
        _ports = State(initialValue: old?.ports ?? [])
        _tags = State(initialValue: old?.tags ?? [])
    }

    private var name: String {
        let l = label.trimmingCharacters(in: .whitespaces).lowercased()
        return l.hasPrefix("svc:") ? l : "svc:" + l
    }

    var body: some View {
        AdminForm(title: old == nil ? "New service" : "Edit service", valid: name != "svc:" && !ports.isEmpty, save: { admin in
            var new = s
            new.name = name
            new.displayName = display
            new.comment = comment
            new.ports = ports
            new.tags = tags
            try await admin.api.putService(new, old: old)
            renamed(name)
        }) {
            Pane {
                Card {
                    FormText("Name", prompt: "wiki", hint: "Its MagicDNS name. No device can have the same one.", text: $label)
                    Hairline()
                    FormText("Shown as", prompt: "Team wiki", text: $display)
                    Hairline()
                    FormText("Comment", text: $comment)
                }
            }
            FormList(title: "Ports", prompt: "tcp:443", hint: "Protocol and port. \"do-not-validate\" skips the check of what devices serve.", items: $ports)
            FormList(title: "Tags", prompt: "tag:web", prefix: "tag:", known: admin.knownTags, items: $tags)
        }
    }
}
