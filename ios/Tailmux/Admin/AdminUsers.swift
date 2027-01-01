import SwiftUI

struct AdminUsers: View {
    @Environment(Admin.self) private var admin
    @State private var query = ""
    @State private var adding = false

    var body: some View {
        let ts = admin.api.isTailscale
        AdminPage("Users") {
            SearchField(prompt: "Name or email", text: $query)
            Load({ try await $0.loadUsers() }) { all in
                let q = query.trimmingCharacters(in: .whitespaces).lowercased()
                let found = all.filter { u in q.isEmpty || [u.displayName, u.loginName, u.name, u.email].contains { $0?.lowercased().contains(q) ?? false } }
                    .sorted { ($0.status == "needs-approval" ? 0 : 1, $0.title.lowercased()) < ($1.status == "needs-approval" ? 0 : 1, $1.title.lowercased()) }
                Pane { if found.isEmpty { EmptyNote("No users") } else { Rows(found) { row($0) } } }
            }
            if ts { invites }
            Button(ts ? "Invite someone" : "Add user") { adding = true }
                .buttonStyle(PillButtonStyle(prominent: true, size: .wide))
                .accessibilityIdentifier("add-user")
        }
        .sheet(isPresented: $adding) { Group { if ts { InviteForm() } else { UserForm() } }.environment(admin) }
    }

    private func row(_ u: AdminUser) -> some View {
        AdminLink { AdminUserView(id: u.id, title: u.title) } label: {
            TitleAndNote(title: u.title, note: u.loginName == u.title ? nil : u.loginName, value: state(u), warn: u.status == "needs-approval")
        }
        .accessibilityIdentifier("admin-user-\(u.title)")
    }

    private func state(_ u: AdminUser) -> String? {
        if u.status == "needs-approval" { return "Approve" }
        if u.status == "suspended" { return "Suspended" }
        if u.type == "shared" { return "Shared" }
        if let r = u.role { return AdminChoices.words(r) }
        return u.devices.map { $0 == 1 ? "1 device" : "\($0) devices" }
    }

    private var invites: some View {
        Load { a in
            // An OAuth client can't read invites. That's no reason to complain here.
            a.api.http.isClient ? (try? await a.api.userInvites()) ?? [] : try await a.api.userInvites()
        } content: { list in
            if !list.isEmpty {
                Pane("Open invites") {
                    Rows(list) { i in
                        let email = i.email.flatMap { $0.isEmpty ? nil : $0 }
                        InviteRow(title: email ?? "Anyone with the link", note: AdminChoices.words(i.role ?? "member"), link: i.inviteUrl,
                                  resend: email == nil ? nil : { try await $0.resendUserInvite(i.id) }, remove: { try await $0.deleteUserInvite(i.id) })
                    }
                }
            }
        }
    }
}

struct AdminUserView: View {
    @Environment(Admin.self) private var admin
    var id: String
    var title: String

    var body: some View {
        AdminPage(title) {
            Load { a -> AdminUser in
                if a.devices.isEmpty { _ = try? await a.loadDevices() }
                guard let u = try await a.loadUsers().first(where: { $0.id == id }) else { throw AdminError(status: 404, message: "This user is gone.") }
                return u
            } content: { u in
                if u.status == "needs-approval" { Pane { Card { AdminAction("Approve user") { try await $0.user(id, .approve) } } } }
                Pane {
                    Card {
                        if admin.api.isTailscale { tailscale(u) } else { headscale(u) }
                        if let c = u.created?.known { Hairline(); ValueRow("Since", c.formatted(date: .abbreviated, time: .omitted)) }
                        if let s = u.lastSeen?.known { Hairline(); ValueRow("Last seen", u.currentlyConnected == true ? "Connected" : s.ago) }
                    }
                }
                let own = admin.devices.filter { !$0.isTagged && ($0.user == u.loginName || $0.user == u.name) && $0.user?.isEmpty == false }
                if !own.isEmpty { Pane("Devices") { Rows(own) { AdminDeviceRow(d: $0) } } }
                if u.type != "shared" { danger(u) }
            }
        }
    }

    @ViewBuilder private func tailscale(_ u: AdminUser) -> some View {
        ValueRow("Login", u.loginName ?? "")
        Hairline()
        if u.type == "shared" { ValueRow("Type", "From another tailnet") } else {
            AdminChoice(title: "Role", value: u.role ?? "member", options: AdminChoices.roles) { try await $0.setRole(id, $1) }
        }
        Hairline()
        ValueRow("Status", AdminChoices.words(u.status ?? ""))
    }

    @ViewBuilder private func headscale(_ u: AdminUser) -> some View {
        if u.provider == "oidc" { ValueRow("Name", u.name ?? "") } else {
            AdminText(title: "Name", value: u.name ?? "", message: "Rules in the policy file that name the user need the new name.") { try await $0.renameUser(id, $1) }
        }
        if let e = u.email, !e.isEmpty { Hairline(); ValueRow("Email", e) }
        Hairline()
        ValueRow("Managed by", u.provider == "oidc" ? "Identity provider" : "Headscale")
    }

    private func danger(_ u: AdminUser) -> some View {
        Pane {
            Card {
                if admin.api.isTailscale {
                    if u.status == "suspended" { AdminAction("Restore") { try await $0.user(id, .restore) } } else {
                        AdminAction("Suspend", ask: ("Suspend \(u.title)?", "Their devices lose access until you restore them."), destructive: true) { try await $0.user(id, .suspend) }
                    }
                    Hairline()
                }
                AdminAction("Delete", ask: ("Delete \(u.title)?", admin.api.isTailscale ? "Their devices are removed too." : "Their keys are deleted too. Remove their devices first."),
                            destructive: true, leaves: true) { try await $0.deleteUser(id) }
            }
        }
    }
}

private struct InviteForm: View {
    @State private var email = ""
    @State private var role = "member"

    var body: some View {
        AdminForm(title: "Invite", button: "Invite", save: { admin in
            let i = try await admin.api.inviteUser(email: email, role: role)
            if email.isEmpty, let u = i?.inviteUrl { admin.made = .init(title: "Invite link", value: u, note: "Anyone with this link can join the tailnet.") }
        }) {
            Pane {
                Card {
                    FormText("Email", hint: "Optional. Without one, you get a link to send. Needs an API access token.", keyboard: .emailAddress, text: $email)
                    Hairline()
                    MenuRow(title: "Role", options: AdminChoices.roles.filter { $0 != "owner" }, selection: $role)
                }
            }
        }
    }
}

private struct UserForm: View {
    @State private var name = ""
    @State private var display = ""
    @State private var email = ""

    var body: some View {
        AdminForm(title: "New user", button: "Add", valid: !name.trimmingCharacters(in: .whitespaces).isEmpty,
                  save: { try await $0.api.createUser(name: name.trimmingCharacters(in: .whitespaces), displayName: display, email: email) }) {
            Pane {
                Card {
                    FormText("Name", prompt: "alice", hint: "The policy file writes it with an @ at the end.", text: $name)
                    Hairline()
                    FormText("Display name", text: $display)
                    Hairline()
                    FormText("Email", keyboard: .emailAddress, text: $email)
                }
            }
        }
    }
}
