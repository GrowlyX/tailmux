import SwiftUI

/// Manages a tailnet through its server's API: what Tailscale's admin console
/// does, and what Headscale can do. Asks for a key the first time.
struct AdminGate: View {
    @Environment(Store.self) private var store
    var tailnet: String
    @State private var account: AdminAccount?
    @State private var admin: Admin?
    @State private var error: String?
    @State private var tries = 0
    @State private var loaded = false

    var body: some View {
        Group {
            if let admin {
                AdminHome(forget: forget).environment(admin)
            } else if account == nil && loaded {
                AdminConnect(tailnet: tailnet) { a, api in
                    account = a
                    admin = Admin(tailnet: tailnet, api: api)
                }
            } else {
                Page(title: "Manage", pushed: true) {
                    if let error {
                        Pane {
                            Card {
                                Notice(text: error)
                                Hairline()
                                Button { self.error = nil; tries += 1 } label: { Text("Try again").font(.subheadline).foregroundStyle(Theme.fg).row() }
                                Hairline()
                                Button(action: forget) { Text("Use another key").font(.subheadline).foregroundStyle(Theme.red).row() }
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(40)
                    }
                }
            }
        }
        .task(id: tries) {
            guard admin == nil else { return }
            account = AdminAccount.load(tailnet)
            loaded = true
            guard let account else { return }
            do {
                let suffix = store.suffix(tailnet)
                if let suffix, let old = account.suffix, suffix != old {
                    error = "This key is for \(old). \(tailnet) is logged in to \(suffix) now."
                    return
                }
                let api = try await AdminAPI.connect(base: account.url, secret: account.secret, tailscale: account.tailscale)
                if let other = await api.otherTailnet(than: suffix) {
                    error = "This key is for \(other), not for \(tailnet)."
                    return
                }
                if Task.isCancelled { return }
                admin = Admin(tailnet: tailnet, api: api)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func forget() {
        AdminAccount.remove(tailnet)
        account = nil
        admin = nil
        error = nil
    }
}

/// Asks for the key.
struct AdminConnect: View {
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    var tailnet: String
    var done: (AdminAccount, AdminAPI) -> Void
    @State private var tailscale = true
    @State private var server = ""
    @State private var key = ""
    @State private var busy = false
    @State private var error: String?
    @State private var askPlain = false

    private var url: URL? {
        if tailscale { return Self.tailscaleURL }
        var s = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty && !s.contains("://") { s = "https://" + s }
        guard let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased()), u.host?.isEmpty == false else { return nil }
        return u
    }

    private var secret: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Page(title: "Manage \(tailnet)", pushed: true) {
            Pane {
                Card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Server").font(.footnote.weight(.medium)).foregroundStyle(Theme.fg)
                        Picker("Server", selection: $tailscale) {
                            Text("Tailscale").tag(true)
                            Text("Headscale").tag(false)
                        }
                        .pickerStyle(.segmented)
                        if !tailscale {
                            TextField("https://headscale.example.com", text: $server)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .textContentType(.URL)
                                .accessibilityIdentifier("admin-server")
                                .field()
                        }
                    }
                    .padding(12)
                    Hairline()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Key").font(.footnote.weight(.medium)).foregroundStyle(Theme.fg)
                        HStack(spacing: 6) {
                            SecretField(tailscale ? "tskey-api-… or tskey-client-…" : "hskey-api-…", text: $key)
                                .onSubmit(ask)
                                .accessibilityIdentifier("admin-key")
                                .field()
                            PasteButton(payloadType: String.self) { s in Task { @MainActor in key = s.first ?? "" } }
                                .labelStyle(.iconOnly).buttonBorderShape(.capsule).tint(Theme.fg2)
                        }
                        Text(tailscale
                             ? "An API access token can do all you can, for up to 90 days. An OAuth client does only what its scopes allow, and doesn't expire."
                             : "On the server, run: headscale apikeys create. On Headscale 0.30 and later: headscale api keys create.")
                            .font(.caption).foregroundStyle(Theme.fg2)
                            .textSelection(.enabled)
                    }
                    .padding(12)
                    if tailscale {
                        Hairline()
                        Button { openURL(URL(string: "https://login.tailscale.com/admin/settings/keys")!) } label: {
                            HStack {
                                Text("Make a key").font(.subheadline).foregroundStyle(Theme.fg)
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.caption2.weight(.semibold)).foregroundStyle(Theme.fg2)
                            }
                            .row()
                        }
                        .buttonStyle(.plain)
                    }
                }
                Footnote("The key stays in this iPhone's Keychain and goes only to \(url?.host ?? "your server"). The VPN can't read it.")
            }
            if let error { Pane { Card { Notice(text: error, color: Theme.red) } } }
            Button(action: ask) { if busy { ProgressView().tint(Theme.bg) } else { Text("Connect") } }
                .buttonStyle(PillButtonStyle(prominent: true, size: .wide))
                .disabled(busy || url == nil || secret.isEmpty)
                .accessibilityIdentifier("admin-connect")
        }
        .confirmationDialog("Connect without HTTPS?", isPresented: $askPlain, titleVisibility: .visible) {
            Button("Connect", role: .destructive, action: connect)
        } message: {
            Text("Anyone on the way can read the key and control the server with it. Do this only on your own network, or through a VPN.")
        }
        .onAppear {
            guard server.isEmpty, let u = PhoneConfig.record(tailnet)["control_url"] as? String, !u.isEmpty else { return }
            server = u
            tailscale = URL(string: u)?.host?.hasSuffix("tailscale.com") ?? false
        }
    }

    #if targetEnvironment(simulator)
    private static let simulator = true
    #else
    private static let simulator = false
    #endif

    static var tailscaleURL: URL {
        #if targetEnvironment(simulator)
        // A stand-in server, for the UI tests.
        if let s = ProcessInfo.processInfo.environment["TAILMUX_ADMIN_API"], let u = URL(string: s) { return u }
        #endif
        return AdminAPI.tailscaleURL
    }

    private func ask() {
        guard !busy, let url, !secret.isEmpty else { return }
        if url.scheme?.lowercased() == "http" && !Self.simulator { askPlain = true } else { connect() }
    }

    private func connect() {
        guard !busy, let url, !secret.isEmpty else { return }
        busy = true
        error = nil
        let account = AdminAccount(url: url, tailscale: tailscale, secret: secret, suffix: store.suffix(tailnet))
        Task {
            defer { busy = false }
            do {
                let api = try await AdminAPI.connect(base: url, secret: account.secret, tailscale: tailscale)
                if let other = await api.otherTailnet(than: account.suffix) {
                    error = "This key is for \(other), not for \(tailnet)."
                    return
                }
                // It may have been removed in the meantime, and its key with it.
                guard store.tailnets.contains(where: { $0.name == tailnet }), store.suffix(tailnet) == account.suffix else {
                    error = "\(tailnet) changed in the meantime. Try again."
                    return
                }
                try account.save(tailnet)
                // iOS offers to save a key that is still in the field when it goes away.
                key = ""
                try? await Task.sleep(for: .milliseconds(50))
                done(account, api)
            } catch { self.error = Admin.explain(error, api(for: account)) }
        }
    }

    private func api(for a: AdminAccount) -> AdminAPI {
        AdminAPI(http: AdminHTTP(base: a.url, secret: a.secret), server: a.tailscale ? .tailscale : .headscale)
    }
}

/// The panel's first page.
struct AdminHome: View {
    @Environment(Admin.self) private var admin
    var forget: () -> Void
    @State private var confirmForget = false

    private var waitingDevices: Int { admin.devices.filter(\.needsApproval).count }
    private var waitingUsers: Int { admin.users.filter { $0.status == "needs-approval" }.count }

    var body: some View {
        let api = admin.api
        AdminPage("Manage \(admin.tailnet)") {
            Pane {
                Card {
                    AdminLink("Devices", value: waitingDevices > 0 ? "\(waitingDevices) to approve" : count(admin.devices.count), warn: waitingDevices > 0) { AdminDevices() }
                    Hairline()
                    AdminLink("Users", value: waitingUsers > 0 ? "\(waitingUsers) to approve" : count(admin.users.count), warn: waitingUsers > 0) { AdminUsers() }
                    Hairline()
                    AdminLink("Keys") { AdminKeys() }
                    if api.isTailscale {
                        Hairline()
                        AdminLink("Apps") { AdminApps() }
                        Hairline()
                        AdminLink("Services") { AdminServices() }
                    } else {
                        Hairline()
                        AdminLink("Log in a device") { AdminRegister() }
                    }
                }
            }
            Pane {
                Card {
                    AdminLink("Access controls") { AdminAccess() }
                    if api.isTailscale {
                        Hairline()
                        AdminLink("DNS") { AdminDNSView() }
                        Hairline()
                        AdminLink("Logs") { AdminLogs() }
                    }
                }
            }
            if api.isTailscale {
                Pane("Settings") {
                    Card {
                        AdminLink("General") { AdminSettingsView() }
                        Hairline()
                        AdminLink("Contacts") { AdminContacts() }
                        Hairline()
                        AdminLink("Webhooks") { AdminWebhooks() }
                        Hairline()
                        AdminLink("Device posture") { AdminPostures() }
                        Hairline()
                        AdminLink("OAuth apps") { AdminOAuthApps() }
                        Hairline()
                        AdminLink("Organization") { AdminOrganization() }
                    }
                }
            } else {
                Pane { Card { AdminLink("Server") { AdminServer() } } }
            }
            Pane { Card { AdminLink("API", note: "Send any request to the server.") { AdminRaw() } } }
            Pane {
                Card {
                    ValueRow("Server", api.http.base.host ?? "")
                    Hairline()
                    ValueRow("Signed in with", api.http.isClient ? "OAuth client" : api.isTailscale ? "API access token" : "API key")
                    Hairline()
                    Button { confirmForget = true } label: { Text("Forget key").font(.subheadline).foregroundStyle(Theme.red).row() }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("admin-forget")
                }
            }
        }
        .task(id: admin.revision) { await admin.loadNames() }
        .confirmationDialog("Forget this key?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget key", role: .destructive, action: forget)
        } message: {
            Text("It's removed from this iPhone. It works until you revoke it or it expires.")
        }
    }

    private func count(_ n: Int) -> String? { n == 0 ? nil : "\(n)" }
}

/// Headscale: lets in a device that waits at its login page.
struct AdminRegister: View {
    @Environment(Admin.self) private var admin
    @State private var link = ""
    @State private var user = ""
    @State private var done: String?

    private var id: String { AdminAPI.authID(link) }

    var body: some View {
        AdminPage("Log in a device") {
            Pane {
                Card {
                    FormText("Login link", prompt: "https://headscale.example.com/register/…",
                             hint: "What a device shows when it logs in, or the key in that link. An SSH check has one too.", keyboard: .URL, text: $link)
                    Hairline()
                    MenuRow(title: "User", options: admin.users.map(\.id), name: { i in admin.users.first { $0.id == i }?.title ?? "Pick one" }, selection: $user)
                }
            }
            Pane {
                Card {
                    AdminAction("Add device") { api in
                        guard let u = admin.users.first(where: { $0.id == user }) else { return }
                        try await api.register(id, user: u)
                        done = "Added for \(u.title)."
                        link = ""
                    }
                    .disabled(id.isEmpty || user.isEmpty)
                }
            }
            Pane("SSH check") {
                Card {
                    AdminAction("Approve") { try await $0.answerCheck(id, approve: true); done = "Approved."; link = "" }
                    Hairline()
                    AdminAction("Reject", destructive: true) { try await $0.answerCheck(id, approve: false); done = "Rejected."; link = "" }
                }
                .disabled(id.isEmpty)
                Footnote("When the policy asks for a check before an SSH session.")
            }
            if let done { Pane { Card { Notice(text: done, color: Theme.green) } } }
        }
        .task(id: admin.revision) { if admin.users.isEmpty { _ = try? await admin.loadUsers() } }
        .onChange(of: link) { if !link.isEmpty { done = nil } }
    }
}

/// Headscale: the server itself.
struct AdminServer: View {
    var body: some View {
        AdminPage("Server") {
            Load { try await $0.api.serverInfo() } content: { info in
                Pane {
                    Card {
                        ValueRow("Version", info.version ?? "Unknown")
                        Hairline()
                        ValueRow("Health", info.healthy == true ? "OK" : info.healthy == false ? "Not healthy" : "Unknown")
                        ForEach(info.problems, id: \.self) { Hairline(); Notice(text: $0) }
                    }
                }
                if let config = info.config {
                    Pane("Config") {
                        Card { AdminLink("Show config", note: "Changed on the server only.") { TextPage(title: "Config", text: config) } }
                    }
                }
            }
        }
    }
}

/// Long text to read, search and copy.
struct TextPage: View {
    var title: String
    var text: String

    var body: some View {
        CodeEditor(text: .constant(text), editable: false)
            .background(Theme.pane, in: RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous))
            .padding(.horizontal, 10).padding(.bottom, 8)
            .background(Theme.bg)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ShareLink(item: text) }
    }
}
