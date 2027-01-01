import SwiftUI

/// The apps behind app connectors.
struct AdminApps: View {
    @Environment(Admin.self) private var admin
    @State private var editing: Edit?

    private struct Edit: Identifiable {
        let id = UUID()
        var app: PolicyApp
        var file: PolicyFile
    }

    var body: some View {
        AdminPage("Apps") {
            Load { a in
                _ = try? await a.loadDevices()
                return try await a.api.policyFile()
            } content: { file in
                let apps = PolicyApp.all(in: file)
                Pane {
                    if apps.isEmpty { EmptyNote("No apps") } else {
                        Rows(apps) { a in
                            Button { editing = Edit(app: a, file: file) } label: {
                                HStack(spacing: 8) {
                                    TitleAndNote(title: a.name.isEmpty ? "No name" : a.name, note: a.preset.isEmpty ? (a.domains + a.routes).joined(separator: ", ") : PolicyApp.name(a.preset),
                                                 value: state(a), warn: online(a) == 0)
                                    Chevron()
                                }
                                .row()
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("app-\(a.name)")
                        }
                    }
                    Footnote("Sends the traffic for an app's domains through a connector, a device of yours, so the app sees that device's address.")
                }
                Button("Add app") { editing = Edit(app: PolicyApp(), file: file) }
                    .buttonStyle(PillButtonStyle(prominent: true, size: .wide))
                Pane("Connectors") {
                    Card {
                        Text("sudo tailscale up --advertise-connector --advertise-tags=tag:connector").font(.caption.monospaced()).foregroundStyle(Theme.fg)
                            .textSelection(.enabled).row()
                    }
                    Footnote("Makes a Linux device a connector for apps with that tag. People also need a grant to autogroup:internet, and to the connector on tcp:53 and udp:53. The default policy allows both.")
                }
            }
        }
        .sheet(item: $editing) { AppForm(old: $0.app, file: $0.file).environment(admin) }
    }

    private func devices(_ a: PolicyApp) -> [AdminDevice] {
        admin.devices.filter { d in a.connectors.contains { $0 == "*" || (d.tags ?? []).contains($0) } }
    }

    private func online(_ a: PolicyApp) -> Int { devices(a).filter { $0.online }.count }

    private func state(_ a: PolicyApp) -> String {
        let n = devices(a).count
        return n == 0 ? "No connector" : "\(online(a)) of \(n) online"
    }
}

private struct AppForm: View {
    @Environment(Admin.self) private var admin
    var old: PolicyApp
    var file: PolicyFile
    @State private var app: PolicyApp
    @State private var kind: String
    @State private var approve = true

    private static let other = "another"

    init(old: PolicyApp, file: PolicyFile) {
        self.old = old
        self.file = file
        _app = State(initialValue: old)
        _kind = State(initialValue: old.preset.isEmpty || PolicyApp.presets.contains(old.preset) ? old.preset : Self.other)
    }

    private var new: Bool { old.pointer == nil }
    private var valid: Bool {
        !app.name.isEmpty && !app.connectors.isEmpty && (kind.isEmpty ? !app.domains.isEmpty || !app.routes.isEmpty : !app.preset.isEmpty)
    }

    var body: some View {
        let approved = app.approved(in: file)
        AdminForm(title: new ? "New app" : "App", valid: valid, save: {
            try await $0.api.save(try app.saved(in: file, old: new ? nil : old, approve: approve && !approved))
        }, remove: new ? nil : ("Delete this app?", { try await $0.api.change(file, old.removal(from: file)) })) {
            Pane {
                Card {
                    FormText("Name", prompt: "GitHub", text: $app.name)
                    Hairline()
                    MenuRow(title: "App", options: [""] + PolicyApp.presets + [Self.other], name: { $0 == Self.other ? "Another preset" : PolicyApp.name($0) }, selection: Binding(get: { kind }, set: { k in
                        kind = k
                        app.preset = k == Self.other ? "" : k
                        if app.name.isEmpty, k != Self.other, !k.isEmpty { app.name = PolicyApp.name(k) }
                    }))
                    if kind == Self.other { Hairline(); FormText("Preset ID", prompt: "aws-s3-eu-central-1", text: $app.preset) }
                }
                if !kind.isEmpty { Footnote("Tailscale keeps its list of domains up to date.") }
            }
            if kind.isEmpty {
                FormList(title: "Domains", prompt: "example.com", hint: "*.example.com covers its subdomains.", items: $app.domains)
            }
            FormList(title: "Connectors", prompt: "tag:connector", prefix: app.connectors.contains("*") ? "" : "tag:", hint: "The devices that carry the traffic. A new tag is added to the policy, owned by the admins.",
                     known: (file.find(["tagOwners"]).value as? [String: Any] ?? [:]).keys.sorted(), items: $app.connectors)
            FormList(title: "Routes", prompt: "203.0.113.0/24", hint: "Only if the app needs addresses too.", items: $app.routes)
            if !app.connectors.isEmpty && !approved {
                Pane {
                    Card { FormSwitch("Approve its routes", "A connector advertises a route for each address it finds. Without this, an admin has to approve each one.", on: $approve) }
                }
            }
        }
    }
}
