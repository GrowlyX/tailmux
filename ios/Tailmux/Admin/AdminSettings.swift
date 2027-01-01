import SwiftUI

struct AdminSettingsView: View {
    @Environment(Admin.self) private var admin

    var body: some View {
        AdminPage("General") {
            Load { try await $0.api.settings() } content: { s in
                Pane("Devices") {
                    Card {
                        flag("Approve new devices", "An admin lets each one in.", "devicesApprovalOn", s.devicesApprovalOn)
                        flag("Update Tailscale on them", "Applies to devices that join from now on.", "devicesAutoUpdatesOn", s.devicesAutoUpdatesOn)
                        if let d = s.devicesKeyDurationDays {
                            AdminText(title: "Key expiry", value: "\(d)", message: "Days until a device has to log in again, 1 to 180.", keyboard: .numberPad, shown: "\(d) days") {
                                try await $0.setSetting("devicesKeyDurationDays", try number($1))
                            }
                        }
                    }
                }
                Pane("Users") {
                    Card {
                        flag("Approve new users", "An admin lets each one in.", "usersApprovalOn", s.usersApprovalOn)
                        if let r = s.usersRoleAllowedToJoinExternalTailnets {
                            AdminChoice(title: "May join other tailnets", value: r, options: ["none", "admin", "member"], name: { ["none": "Nobody", "admin": "Admins", "member": "Everyone"][$0] ?? $0 }) {
                                try await $0.setSetting("usersRoleAllowedToJoinExternalTailnets", $1)
                            }
                            Hairline()
                        }
                        if let m = s.adminConsoleSessionTimeoutMinutes {
                            AdminText(title: "Admin console logs out after", value: "\(m)", message: "Minutes without use. 0 turns it off.", keyboard: .numberPad, shown: m == 0 ? "Never" : "\(m) min") {
                                try await $0.setSetting("adminConsoleSessionTimeoutMinutes", try number($1))
                            }
                        }
                    }
                }
                Pane("Network") {
                    Card {
                        flag("HTTPS certificates", "Devices can get one for their MagicDNS name. Those names become public.", "httpsEnabled", s.httpsEnabled)
                        flag("Network flow logs", "Records which devices talk to each other.", "networkFlowLoggingOn", s.networkFlowLoggingOn)
                        flag("Collect device identity", "Serial numbers, for device posture.", "postureIdentityCollectionOn", s.postureIdentityCollectionOn)
                        if let r = s.routeSelection {
                            AdminChoice(title: "Route selection", value: r, options: AdminChoices.routeSelections) { try await $0.setSetting("routeSelection", $1) }
                        }
                    }
                }
                Pane("Policy file") {
                    Card {
                        flag("Managed somewhere else", "The admin console doesn't let anyone edit it.", "aclsExternallyManagedOn", s.aclsExternallyManagedOn)
                        AdminText(title: "Link", value: s.aclsExternalLink ?? "", message: "Where it's managed, such as a repository.", keyboard: .URL) { try await $0.setSetting("aclsExternalLink", $1) }
                    }
                }
            }
        }
    }

    /// A setting this key can't see is left out.
    @ViewBuilder private func flag(_ title: String, _ why: String, _ key: String, _ on: Bool?) -> some View {
        if let on {
            AdminSwitch(title, why, on: on) { try await $0.setSetting(key, $1) }
            Hairline()
        }
    }

    private func number(_ s: String) throws -> Int {
        guard let n = Int(s), n >= 0 else { throw AdminError(status: 0, message: "Enter a whole number.") }
        return n
    }
}

struct AdminContacts: View {
    private static let kinds = [("account", "Account", "Changes to the tailnet and its plan."),
                                ("support", "Support", "Problems with its configuration."),
                                ("security", "Security", "Security issues that affect it.")]

    var body: some View {
        AdminPage("Contacts") {
            Load { try await $0.api.contacts() } content: { all in
                ForEach(Self.kinds, id: \.0) { kind, name, why in
                    let c = all[kind]
                    Pane(name) {
                        Card {
                            AdminText(title: "Email", value: c?.email ?? "", message: why, keyboard: .emailAddress) { try await $0.setContact(kind, $1) }
                            if c?.needsVerification == true {
                                Hairline()
                                Notice(text: "Not verified yet." + (c?.fallbackEmail.flatMap { $0.isEmpty ? nil : " Until then, Tailscale writes to \($0)." } ?? ""))
                                Hairline()
                                AdminAction("Send the verification again") { try await $0.resendContact(kind) }
                            }
                        }
                        Footnote(why)
                    }
                }
            }
        }
    }
}

// MARK: webhooks

struct AdminWebhooks: View {
    @Environment(Admin.self) private var admin
    @State private var adding = false

    var body: some View {
        AdminPage("Webhooks") {
            Load { try await $0.api.webhooks() } content: { list in
                Pane {
                    if list.isEmpty { EmptyNote("No webhooks") } else {
                        Rows(list) { w in
                            AdminLink(URL(string: w.endpointUrl ?? "")?.host ?? w.id, note: w.endpointUrl, value: "\(w.subscriptions?.count ?? 0) events") { AdminWebhookView(id: w.id) }
                        }
                    }
                }
            }
            Button("Add webhook") { adding = true }.buttonStyle(PillButtonStyle(prominent: true, size: .wide))
        }
        .sheet(isPresented: $adding) { WebhookForm().environment(admin) }
    }
}

struct AdminWebhookView: View {
    @Environment(Admin.self) private var admin
    var id: String
    @State private var editing: AdminWebhook?
    @State private var tested = false

    var body: some View {
        AdminPage("Webhook") {
            Load { try await $0.api.webhook(id) } content: { w in
                Pane {
                    Card {
                        ValueRow("Address", w.endpointUrl ?? "")
                        if let p = w.providerType, !p.isEmpty { Hairline(); ValueRow("Format", AdminChoices.words(p)) }
                        if let c = w.creatorLoginName, !c.isEmpty { Hairline(); ValueRow("Made by", c) }
                        if let c = w.created?.known { Hairline(); ValueRow("Created", c.short) }
                    }
                }
                Pane("Events") {
                    Card {
                        ForEach(w.subscriptions ?? [], id: \.self) { Text(AdminChoices.words($0)).font(.footnote).foregroundStyle(Theme.fg).row(minHeight: 34); Hairline() }
                        Button { editing = w } label: { Text("Change events").font(.subheadline).foregroundStyle(Theme.fg).row() }.buttonStyle(.plain)
                    }
                }
                Pane {
                    Card {
                        AdminAction(tested ? "Test event sent" : "Send a test event") { try await $0.testWebhook(id); tested = true }
                        Hairline()
                        AdminAction("New secret", ask: ("Make a new secret?", "Events are signed with it right away. The old one stops working."), destructive: true) { api in
                            if let s = try await api.rotateWebhook(id).secret { admin.secret = .init(title: "Webhook secret", value: s, note: "Copy it now. Tailscale won't show it again.") }
                        }
                        Hairline()
                        AdminAction("Delete", ask: ("Delete this webhook?", "Its address gets no more events."), destructive: true, leaves: true) { try await $0.deleteWebhook(id) }
                    }
                }
            }
        }
        .sheet(item: $editing) { WebhookForm(old: $0).environment(admin) }
    }
}

private struct WebhookForm: View {
    var old: AdminWebhook?
    @State private var url = ""
    @State private var provider = ""
    @State private var events: Set<String>

    init(old: AdminWebhook? = nil) {
        self.old = old
        _events = State(initialValue: Set(old?.subscriptions ?? []))
    }

    var body: some View {
        let known = AdminChoices.webhookEvents
        let others = events.subtracting(known.flatMap(\.events)).sorted()
        AdminForm(title: old == nil ? "New webhook" : "Events", valid: !events.isEmpty && (old != nil || url.hasPrefix("https://")), save: { admin in
            if let old { return try await admin.api.setWebhook(old.id, events: events.sorted()) }
            if let s = try await admin.api.createWebhook(url: url, provider: provider, events: events.sorted()).secret {
                admin.made = .init(title: "Webhook secret", value: s, note: "Checks that events come from Tailscale. Copy it now, it won't be shown again.")
            }
        }) {
            if old == nil {
                Pane {
                    Card {
                        FormText("Address", prompt: "https://", keyboard: .URL, text: $url)
                        Hairline()
                        MenuRow(title: "Format", options: AdminChoices.webhookProviders, name: { $0.isEmpty ? "Tailscale's own" : AdminChoices.words($0) }, selection: $provider)
                    }
                }
            }
            ForEach(known, id: \.group) { g in Pane(g.group) { CheckRows(items: g.events, chosen: $events) } }
            if !others.isEmpty { Pane("Other") { CheckRows(items: others, chosen: $events) } }
        }
    }
}

// MARK: device posture

struct AdminPostures: View {
    @Environment(Admin.self) private var admin
    @State private var editing: Edit?

    private struct Edit: Identifiable {
        let id = UUID()
        var old: AdminPosture?
        var free: [String]
    }

    var body: some View {
        AdminPage("Device posture") {
            Load { try await $0.api.postures() } content: { list in
                if list.isEmpty { Pane { EmptyNote("No integrations") } }
                ForEach(list) { p in
                    Pane(AdminChoices.words(p.provider ?? "")) {
                        Card {
                            if let s = p.status {
                                ValueRow("Matched devices", "\(s.matchedCount ?? 0) of \(s.providerHostCount ?? 0)")
                                Hairline()
                                if let n = s.possibleMatchedCount, n > 0 { ValueRow("Possible matches", "\(n)"); Hairline() }
                                if let d = s.lastSync?.known { ValueRow("Last sync", d.ago); Hairline() }
                                if let e = s.error, !e.isEmpty { Notice(text: e); Hairline() }
                            }
                            Button { editing = Edit(old: p, free: []) } label: { Text("Edit").font(.subheadline).foregroundStyle(Theme.fg).row() }.buttonStyle(.plain)
                            Hairline()
                            AdminAction("Delete", ask: ("Delete this integration?", "Devices lose the attributes it sets."), destructive: true) { try await $0.deletePosture(p.id) }
                        }
                    }
                }
                let free = AdminChoices.postureProviders.filter { n in !list.contains { $0.provider == n } } // one each
                if !free.isEmpty { Button("Add integration") { editing = Edit(free: free) }.buttonStyle(PillButtonStyle(prominent: true, size: .wide)) }
            }
        }
        .sheet(item: $editing) { PostureForm(old: $0.old, free: $0.free).environment(admin) }
    }
}

private struct PostureForm: View {
    var old: AdminPosture?
    var free: [String]
    @State private var provider: String
    @State private var cloud: String
    @State private var client: String
    @State private var tenant: String
    @State private var secret = ""

    init(old: AdminPosture?, free: [String]) {
        self.old = old
        self.free = free
        _provider = State(initialValue: old?.provider ?? free.first ?? "")
        _cloud = State(initialValue: old?.cloudId ?? "")
        _client = State(initialValue: old?.clientId ?? "")
        _tenant = State(initialValue: old?.tenantId ?? "")
    }

    private var clouds: [String]? { ["falcon": ["us-1", "us-2", "eu-1", "us-gov"], "intune": ["global", "us-gov"]][provider] }
    /// Of a provider this app doesn't know, only the secret can be changed.
    private var known: Bool { AdminChoices.postureProviders.contains(provider) }
    private var wantsHost: Bool { ["jamfpro", "kandji", "sentinelone"].contains(provider) }
    private var wantsClient: Bool { ["intune", "falcon", "jamfpro"].contains(provider) }
    private var cloudID: String { clouds.map { $0.contains(cloud) ? cloud : $0[0] } ?? (wantsHost ? cloud : "") }

    private var valid: Bool {
        (old != nil || !secret.isEmpty) && (!wantsHost || !cloud.isEmpty) && (!wantsClient || !client.isEmpty) && (provider != "intune" || !tenant.isEmpty)
    }

    var body: some View {
        AdminForm(title: old == nil ? "New integration" : "Edit integration", valid: valid, save: {
            try await $0.api.setPosture(old?.id, provider: provider, cloudId: known ? cloudID : nil, clientId: wantsClient ? client : known ? "" : nil,
                                         tenantId: provider == "intune" ? tenant : known ? "" : nil, secret: secret)
        }) {
            Pane {
                Card {
                    if old == nil { MenuRow(title: "Service", options: free, selection: $provider); Hairline() }
                    if let clouds {
                        MenuRow(title: "Cloud", options: clouds, name: { $0 }, selection: Binding(get: { cloudID }, set: { cloud = $0 }))
                        Hairline()
                    }
                    if wantsHost { FormText("Address", prompt: "example.sentinelone.net", keyboard: .URL, text: $cloud); Hairline() }
                    if provider == "intune" { FormText("Tenant ID", text: $tenant); Hairline() }
                    if wantsClient { FormText(provider == "intune" ? "Application ID" : "Client ID", text: $client); Hairline() }
                    FormText("Secret", hint: old == nil ? "The service's API token or client secret." : "Leave it empty to keep the saved one.", secure: true, text: $secret)
                }
            }
        }
    }
}

// MARK: OAuth apps

struct AdminOAuthApps: View {
    @Environment(Admin.self) private var admin
    @State private var editing: Edit?

    private struct Edit: Identifiable {
        let id = UUID()
        var old: AdminOAuthApp?
    }

    var body: some View {
        AdminPage("OAuth apps") {
            Load { try await $0.api.oauthApps() } content: { list in
                if list.isEmpty { Pane { EmptyNote("No OAuth apps") } }
                ForEach(list) { a in
                    Pane(a.name ?? a.id) {
                        Card {
                            if let d = a.description, !d.isEmpty { Text(d).font(.footnote).foregroundStyle(Theme.fg2).row(minHeight: 36); Hairline() }
                            ValueRow("ID", a.id, mono: true)
                            Hairline()
                            ValueRow("Scopes", (a.scopes ?? []).joined(separator: "\n"))
                            Hairline()
                            ValueRow("Redirects to", (a.redirectURIs ?? []).joined(separator: "\n"))
                            Hairline()
                            Button { editing = Edit(old: a) } label: { Text("Edit").font(.subheadline).foregroundStyle(Theme.fg).row() }.buttonStyle(.plain)
                            Hairline()
                            AdminAction("Delete", ask: ("Delete \(a.name ?? "this app")?", "Nobody can use it anymore."), destructive: true) { try await $0.deleteOAuthApp(a.id) }
                        }
                    }
                }
            }
            Button("Add OAuth app") { editing = Edit() }.buttonStyle(PillButtonStyle(prominent: true, size: .wide))
            Footnote("They let a tool of yours add devices in a user's name, after the user agrees.")
        }
        .sheet(item: $editing) { OAuthAppForm(old: $0.old).environment(admin) }
    }
}

private struct OAuthAppForm: View {
    var old: AdminOAuthApp?
    @State private var name: String
    @State private var description: String
    @State private var redirects: [String]
    @State private var scopes: [String]
    @State private var attributes: [String]

    init(old: AdminOAuthApp?) {
        self.old = old
        _name = State(initialValue: old?.name ?? "")
        _description = State(initialValue: old?.description ?? "")
        _redirects = State(initialValue: old?.redirectURIs ?? [])
        _scopes = State(initialValue: old?.scopes ?? ["auth_keys:create:once"])
        _attributes = State(initialValue: old?.allowedNodeAttributes ?? [])
    }

    var body: some View {
        AdminForm(title: old == nil ? "New OAuth app" : "Edit OAuth app", valid: name.count >= 3 && !redirects.isEmpty && !scopes.isEmpty, save: { admin in
            let a = try await admin.api.setOAuthApp(old?.id, name: name, description: description, redirects: redirects, scopes: scopes, attributes: attributes)
            if let s = a.clientSecret { admin.made = .init(title: "Client secret", value: s, note: "Copy it now. Tailscale won't show it again.") }
        }) {
            Pane {
                Card {
                    FormText("Name", prompt: "device-provisioner", hint: "3 to 50 letters, digits, dashes, periods and underscores.", text: $name)
                    Hairline()
                    FormText("Description", text: $description)
                }
            }
            FormList(title: "Redirect addresses", prompt: "https://tool.example.com/callback", items: $redirects)
            FormList(title: "Scopes", prompt: "auth_keys:create:once", items: $scopes)
            FormList(title: "Attributes it may set", prompt: "custom:provisioned", prefix: "custom:", hint: "Optional.", items: $attributes)
        }
    }
}

// MARK: organization

struct AdminOrganization: View {
    @Environment(Admin.self) private var admin
    @State private var adding = false
    @State private var confirm = ""
    @State private var deleting = false

    var body: some View {
        AdminPage("Organization") {
            Load { try await $0.api.orgTailnets() } content: { list in
                Pane("Tailnets") {
                    if list.isEmpty { EmptyNote("No tailnets") } else {
                        Rows(list) { t in TitleAndNote(title: t.displayName ?? t.id, note: t.id, value: t.createdAt?.known?.formatted(date: .abbreviated, time: .omitted)).row() }
                    }
                }
            }
            Button("Add tailnet") { adding = true }.buttonStyle(PillButtonStyle(prominent: true, size: .wide))
            Footnote("A tailnet made here has no users and isn't in the admin console. Its own key manages it.")
            Pane {
                Card {
                    Button { confirm = ""; deleting = true } label: { Text("Delete \(admin.tailnet)").font(.subheadline).foregroundStyle(Theme.red).row() }.buttonStyle(.plain)
                }
                Footnote("Works for tailnets made through the API.")
            }
        }
        .sheet(isPresented: $adding) { TailnetForm().environment(admin) }
        .alert("Delete \(admin.tailnet)?", isPresented: $deleting) {
            TextField(admin.tailnet, text: $confirm).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                if confirm == admin.tailnet { Task { await admin.run { try await $0.deleteTailnet() } } }
                else { admin.error = "The name didn't match, so nothing was deleted." }
            }
        } message: {
            Text("All its devices, users and settings are gone for good. Type its name to go on.")
        }
    }
}

private struct TailnetForm: View {
    @State private var name = ""

    var body: some View {
        AdminForm(title: "New tailnet", button: "Create", valid: !name.isEmpty, save: { admin in
            let t = try await admin.api.createTailnet(name)
            if let s = t.oauthClient?.secret {
                admin.made = .init(title: "Client secret", value: s, note: "The only key to \(t.dnsName ?? name). Copy it now, it won't be shown again.")
            }
        }) { Pane { Card { FormText("Name", text: $name) } } }
    }
}
