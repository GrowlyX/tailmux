import SwiftUI

/// Auth keys, OAuth clients, federated identities and API tokens.
struct AdminKeys: View {
    @Environment(Admin.self) private var admin
    @State private var making: AdminKey.Kind?
    @State private var ended = false

    private var makes: [AdminKey.Kind] {
        switch admin.api.server {
        case .tailscale: [.auth, .client, .federated]
        case .headscale: [.auth, .client, .api]
        case .headscaleV1: [.auth, .api]
        }
    }

    var body: some View {
        AdminPage("Keys") {
            Load { try await $0.api.keys() } content: { all in
                let shown = all.filter { ended || $0.state == nil }
                ForEach(AdminKey.Kind.allCases, id: \.self) { kind in
                    let keys = shown.filter { $0.kind == kind }.sorted { $0.created ?? .distantPast > $1.created ?? .distantPast }
                    if !keys.isEmpty {
                        Pane(kind == .api && !admin.api.isTailscale ? "API keys" : kind.title) { Rows(keys.map(Keyed.init)) { row($0.key) } }
                    }
                }
                if shown.isEmpty { Pane { EmptyNote("No keys") } }
                let n = all.filter { $0.state != nil }.count
                if n > 0 { Pane { Card { FormSwitch("Show ended keys", "\(n) expired, used or revoked.", on: $ended) } } }
            }
            Pane("New") {
                Card {
                    ForEach(Array(makes.enumerated()), id: \.element) { i, kind in
                        if i > 0 { Hairline() }
                        Button { making = kind } label: { SettingLabel(name(kind), why(kind)).row() }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("new-\(kind.rawValue)")
                    }
                }
            }
        }
        .sheet(item: $making) { kind in
            Group {
                switch kind {
                case .auth: AuthKeyForm()
                case .api: APIKeyForm()
                case .client, .federated: CredentialForm(kind: kind)
                }
            }
            .environment(admin)
        }
    }

    /// Kinds count their IDs separately on Headscale.
    private struct Keyed: Identifiable {
        var key: AdminKey
        var id: String { key.kind.rawValue + key.id }
    }

    private func row(_ k: AdminKey) -> some View {
        AdminLink { AdminKeyView(key: k) } label: {
            TitleAndNote(title: k.title, note: note(k), value: admin.api.isOwn(k) ? "This app's" : k.state ?? k.expires?.known.map { "Ends \($0.ago)" })
        }
    }

    private func note(_ k: AdminKey) -> String {
        let c = k.create
        return ([c?.reusable == true ? "Reusable" : nil, c?.ephemeral == true ? "Ephemeral" : nil, k.owner] + k.allTags + (k.scopes ?? []))
            .compactMap { $0 }.joined(separator: ", ")
    }

    private func name(_ k: AdminKey.Kind) -> String {
        switch k {
        case .auth: "Auth key"
        case .client: "OAuth client"
        case .federated: "Federated identity"
        case .api: "API key"
        }
    }

    private func why(_ k: AdminKey.Kind) -> String {
        switch k {
        case .auth: "Adds devices without a login."
        case .client: "Lets a program use the API, within its scopes."
        case .federated: "The same without a stored secret, for CI and clouds."
        case .api: "Can do everything."
        }
    }
}

extension AdminKey.Kind: Identifiable { var id: String { rawValue } }

struct AdminKeyView: View {
    @Environment(Admin.self) private var admin
    var key: AdminKey
    @State private var editing = false

    var body: some View {
        AdminPage(key.title) {
            Pane {
                Card {
                    ValueRow("ID", key.id, mono: true)
                    if let s = key.state { Hairline(); ValueRow("State", s) }
                    if let o = key.owner, !o.isEmpty { Hairline(); ValueRow("User", o) }
                    if let o = owner { Hairline(); ValueRow("Made by", o) }
                    if let c = key.created?.known { Hairline(); ValueRow("Created", c.short) }
                    if let e = key.expires?.known { Hairline(); ValueRow("Expires", e.short) }
                    if let c = key.create {
                        Hairline()
                        ValueRow("Reusable", c.reusable == true ? "Yes" : "No")
                        Hairline()
                        ValueRow("Ephemeral devices", c.ephemeral == true ? "Yes" : "No")
                        if let p = c.preauthorized { Hairline(); ValueRow("Approves devices", p ? "Yes" : "No") }
                    }
                    if !key.allTags.isEmpty { Hairline(); ValueRow("Tags", key.allTags.joined(separator: "\n")) }
                    if let s = key.scopes, !s.isEmpty { Hairline(); ValueRow("Scopes", s.joined(separator: "\n")) }
                }
            }
            if key.kind == .federated {
                Pane("Trusts") {
                    Card {
                        ValueRow("Issuer", key.issuer ?? "")
                        Hairline()
                        ValueRow("Subject", key.subject ?? "")
                        Hairline()
                        ValueRow("Audience", key.audience ?? "")
                        ForEach((key.customClaimRules ?? [:]).sorted { $0.key < $1.key }, id: \.key) { Hairline(); ValueRow($0.key, $0.value) }
                    }
                }
            }
            if key.revoked?.known == nil { actions }
        }
        .sheet(isPresented: $editing) { CredentialForm(kind: key.kind, old: key).environment(admin) }
    }

    private var owner: String? { key.userId.flatMap { id in admin.users.first { $0.id == id }?.loginName } }

    private var actions: some View {
        let own = admin.api.isOwn(key)
        return Pane {
            Card {
                if admin.api.isTailscale && (key.kind == .client || key.kind == .federated) {
                    Button { editing = true } label: { Text("Edit").font(.subheadline).foregroundStyle(Theme.fg).row() }.buttonStyle(.plain)
                    Hairline()
                }
                if admin.api.server == .headscaleV1 && key.state == nil {
                    AdminAction("Expire now", ask: ("Expire this key?", "It stays in the list."), destructive: true, leaves: true) { try await $0.expire(key) }
                    Hairline()
                }
                AdminAction("Revoke", ask: ("Revoke \(key.title)?", own ? "This app uses this key. You'll need another one to manage \(admin.tailnet) here."
                    : key.kind == .auth ? "It adds no more devices. The ones it added stay." : "What uses it loses access right away."),
                    destructive: true, leaves: true) { try await $0.revoke(key) }
            }
        }
    }
}

private struct AuthKeyForm: View {
    @Environment(Admin.self) private var admin
    @State private var k = AdminAPI.NewAuthKey()
    @State private var days = "90"
    @State private var user = ""

    private var headscale: Bool { !admin.api.isTailscale }
    private var lifetime: Int? { Int(days).flatMap { $0 > 0 && (headscale || $0 <= 90) ? $0 : nil } }

    var body: some View {
        AdminForm(title: "New auth key", button: "Create", valid: lifetime != nil && (!headscale || !k.tags.isEmpty || !user.isEmpty), save: { admin in
            var new = k
            new.days = lifetime ?? 90
            new.user = k.tags.isEmpty ? admin.users.first { $0.id == user } : nil
            if let s = try await admin.api.createAuthKey(new).key {
                admin.made = .init(title: "Auth key", value: s, note: "Copy it now. The server won't show it again.")
            }
        }) {
            Pane {
                Card {
                    if admin.api.server != .headscaleV1 { FormText("Description", prompt: "laptop setup", text: $k.description); Hairline() }
                    FormText("Days until it expires", hint: headscale ? nil : "1 to 90.", keyboard: .numberPad, text: $days)
                    if headscale {
                        Hairline()
                        MenuRow(title: "User", options: admin.users.map(\.id), name: { i in admin.users.first { $0.id == i }?.title ?? "Pick one" }, selection: $user)
                            .disabled(!k.tags.isEmpty)
                    }
                }
                Card {
                    FormSwitch("Reusable", "Adds more than one device.", on: $k.reusable)
                    Hairline()
                    FormSwitch("Ephemeral", "Its devices are removed when they go offline.", on: $k.ephemeral)
                    if admin.api.server != .headscaleV1 {
                        Hairline()
                        FormSwitch("Pre-approved", "Its devices need no approval.", on: $k.preapproved)
                    }
                }
            }
            FormList(title: "Tags", prompt: "tag:server", prefix: "tag:", hint: "Optional. Devices it adds get these tags instead of a user.", known: admin.knownTags, items: $k.tags)
        }
        .task { if headscale && admin.users.isEmpty { _ = try? await admin.loadUsers() } }
    }
}

private struct APIKeyForm: View {
    @State private var days = "90"

    var body: some View {
        AdminForm(title: "New API key", button: "Create", valid: Int(days).map { $0 > 0 } ?? false, save: { admin in
            if let s = try await admin.api.createAPIKey(days: Int(days) ?? 90).key {
                admin.made = .init(title: "API key", value: s, note: "Copy it now. The server won't show it again.")
            }
        }) {
            Pane { Card { FormText("Days until it expires", hint: "Whoever has it can change everything on this server.", keyboard: .numberPad, text: $days) } }
        }
    }
}

/// An OAuth client or a federated identity, new or changed.
private struct CredentialForm: View {
    @Environment(Admin.self) private var admin
    var kind: AdminKey.Kind
    var old: AdminKey?
    @State private var c: AdminAPI.Credential
    @State private var scopes: [String: String]
    @State private var claims: [String]

    init(kind: AdminKey.Kind, old: AdminKey? = nil) {
        self.kind = kind
        self.old = old
        _c = State(initialValue: .init(description: old?.description ?? "", tags: old?.tags ?? [], issuer: old?.issuer ?? "",
                                       subject: old?.subject ?? "", audience: old?.audience ?? ""))
        // "dns:read" is the scope dns with the level read.
        _scopes = State(initialValue: Dictionary((old?.scopes ?? []).map { s in
            s.hasSuffix(":read") ? (String(s.dropLast(5)), "read") : (s, "write")
        }, uniquingKeysWith: { a, b in a == "write" ? a : b }))
        _claims = State(initialValue: (old?.customClaimRules ?? [:]).map { $0.key + "=" + $0.value }.sorted())
    }

    private var chosen: [String] { scopes.filter { $0.value != "none" }.map { $0.value == "read" ? $0.key + ":read" : $0.key }.sorted() }
    private var needsTags: Bool { c.tags.isEmpty && chosen.contains { AdminChoices.taggedScopes.contains($0) } }
    private var valid: Bool {
        !chosen.isEmpty && !needsTags && (kind == .client || c.issuer.hasPrefix("https://") && !c.subject.isEmpty)
            && claims.allSatisfy { $0.contains("=") }
    }

    /// What it has and this list doesn't know is kept, and shown.
    private var names: [String] {
        let known = admin.api.isTailscale ? AdminChoices.scopes : AdminChoices.headscaleScopes
        return known + scopes.keys.filter { !known.contains($0) }.sorted()
    }

    var body: some View {
        AdminForm(title: old == nil ? (kind == .client ? "New OAuth client" : "New identity") : "Edit", button: old == nil ? "Create" : "Save", valid: valid, save: save) {
            Pane { Card { FormText("Description", prompt: "terraform", text: $c.description) } }
            if kind == .federated {
                Pane("Trusts") {
                    Card {
                        FormText("Issuer", prompt: "https://token.actions.githubusercontent.com", keyboard: .URL, text: $c.issuer)
                        Hairline()
                        FormText("Subject", prompt: "repo:example/*", hint: "* stands for any text.", text: $c.subject)
                        Hairline()
                        FormText("Audience", hint: "Leave it empty to let Tailscale make one.", text: $c.audience)
                    }
                }
                FormList(title: "Claims", prompt: "ref=refs/heads/main", hint: "Optional. Other claims a token has to have, as name=value.", items: $claims)
            }
            Pane("Scopes") {
                Card {
                    ForEach(Array(names.enumerated()), id: \.element) { i, s in
                        if i > 0 { Hairline() }
                        MenuRow(title: s == "all" ? "Everything" : s, options: AdminChoices.readOnlyScopes.contains(s) ? ["none", "read"] : ["none", "read", "write"],
                                selection: Binding(get: { scopes[s] ?? "none" }, set: { scopes[s] = $0 }))
                    }
                }
            }
            FormList(title: "Tags", prompt: "tag:ci", prefix: "tag:",
                     hint: needsTags ? "devices:core and auth_keys need at least one tag." : "The tags it may give to devices and keys.", known: admin.knownTags, items: $c.tags)
        }
    }

    private func save(_ admin: Admin) async throws {
        var new = c
        new.scopes = chosen
        new.claims = Dictionary(claims.compactMap { s in
            s.firstIndex(of: "=").map { (String(s[..<$0]), String(s[s.index(after: $0)...])) }
        }, uniquingKeysWith: { $1 })
        if let old { return try await admin.api.update(old.id, new, kind) }
        let k = try await admin.api.create(new, kind)
        if let s = k.key {
            admin.made = .init(title: "Client secret", value: s, note: "Copy it now. The server won't show it again. The client's ID is \(k.id).")
        } else if kind == .federated {
            admin.made = .init(title: "Identity", value: k.audience ?? k.id, note: "Not a secret. Its tokens need this audience, and its client ID is \(k.id).")
        }
    }
}
