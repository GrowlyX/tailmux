import SwiftUI

/// Every device of the tailnet, the ones that wait for approval first.
struct AdminDevices: View {
    @Environment(Admin.self) private var admin
    @State private var query = ""
    @State private var accepting = false

    var body: some View {
        AdminPage("Devices") {
            SearchField(prompt: "Name, IP, user or tag", text: $query)
            Load({ try await $0.loadDevices() }) { all in
                let q = query.trimmingCharacters(in: .whitespaces).lowercased()
                let found = all.filter { d in
                    q.isEmpty || ([d.name, d.hostname, d.user, d.os] + (d.tags ?? [])).contains { $0?.lowercased().contains(q) ?? false }
                        || (d.addresses ?? []).contains { $0.hasPrefix(q) }
                }
                .sorted { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending }
                let waiting = found.filter(\.needsApproval)
                if !waiting.isEmpty { Pane("Waiting for approval") { Rows(waiting) { AdminDeviceRow(d: $0) } } }
                let rest = found.filter { !$0.needsApproval }
                if rest.isEmpty && waiting.isEmpty {
                    Pane { EmptyNote(q.isEmpty ? "No devices" : "No matching devices") }
                } else if !rest.isEmpty {
                    Pane { Rows(rest) { AdminDeviceRow(d: $0) } }
                }
            }
            if admin.api.isTailscale {
                Pane { Card { Button { accepting = true } label: { Text("Accept a shared device").font(.subheadline).foregroundStyle(Theme.fg).row() }.buttonStyle(.plain) } }
            }
        }
        .sheet(isPresented: $accepting) { AcceptForm().environment(admin) }
    }
}

private struct AcceptForm: View {
    @State private var link = ""

    var body: some View {
        AdminForm(title: "Accept a device", button: "Accept", valid: !link.isEmpty,
                  save: { _ = try await $0.api.acceptDeviceInvite(link.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
            Pane {
                Card {
                    FormText("Invite link", prompt: "https://login.tailscale.com/admin/invite/…",
                             hint: "Adds somebody else's device to this tailnet. Needs an API access token.", keyboard: .URL, text: $link)
                }
            }
        }
    }
}

struct AdminDeviceRow: View {
    var d: AdminDevice

    var body: some View {
        AdminLink { AdminDeviceView(ref: d.ref, title: d.shortName) } label: {
            TitleAndNote(title: d.shortName, note: d.isTagged ? d.tags?.joined(separator: ", ") : d.user, value: state, warn: warn,
                         dot: d.online ? Theme.green : Color.primary.opacity(0.2))
        }
        .accessibilityIdentifier("admin-device-\(d.shortName)")
    }

    private var warn: Bool { d.needsApproval || d.keyExpired || d.waitingRoutes > 0 }

    private var state: String {
        if d.needsApproval { return "Approve" }
        if d.keyExpired { return "Key expired" }
        if d.waitingRoutes > 0 { return "Routes to approve" }
        if d.isExternal == true { return "Shared" }
        return d.online ? (d.isExit ? "Exit node" : "") : d.lastSeen?.known?.ago ?? "Offline"
    }
}

struct AdminDeviceView: View {
    @Environment(Admin.self) private var admin
    @Environment(Store.self) private var store
    var ref: String
    var title: String

    var body: some View {
        AdminPage(title) {
            Load { try await $0.api.device(ref) } content: { d in
                let own = isThisPhone(d)
                if d.needsApproval {
                    Pane {
                        Card { AdminAction("Approve device") { try await $0.authorize(ref, true) } }
                        Footnote("It can't reach anything until you do.")
                    }
                }
                facts(d, own)
                if d.isExternal != true {
                    routes(d)
                    access(d)
                    if admin.api.server != .headscaleV1 {
                        Pane {
                            Card {
                                AdminLink("Attributes", note: "For device posture rules.") { AdminAttributesView(device: d) }
                                if admin.api.isTailscale {
                                    Hairline()
                                    AdminLink("Sharing", note: "Let someone outside the tailnet use it.") { AdminDeviceInvites(device: d) }
                                }
                            }
                        }
                    }
                }
                details(d)
                if d.isExternal != true { danger(d, own) }
            }
        }
    }

    private func isThisPhone(_ d: AdminDevice) -> Bool {
        let mine = Set(store.tailnets.first { $0.name == admin.tailnet }?.selfIps ?? [])
        return !mine.isDisjoint(with: d.addresses ?? [])
    }

    @ViewBuilder private func facts(_ d: AdminDevice, _ own: Bool) -> some View {
        Pane(own ? "This iPhone" : nil) {
            Card {
                if d.isExternal == true {
                    ValueRow("Name", d.name ?? "")
                } else {
                    AdminText(title: "Name", value: d.shortName, message: "Its old MagicDNS name stops working.") { try await $0.renameDevice(ref, $1) }
                }
                Hairline()
                ValueRow("Status", d.online ? "Connected" : d.lastSeen?.known.map { "Last seen \($0.ago)" } ?? "Offline")
                Hairline()
                if admin.api.isTailscale && d.isExternal != true, let v4 = d.addresses?.first(where: { !$0.contains(":") }) {
                    AdminText(title: "IPv4", value: v4, message: "Breaks its open connections.", keyboard: .decimalPad) { try await $0.setIPv4(ref, $1) }
                    Hairline()
                }
                ForEach((d.addresses ?? []).filter { $0.contains(":") || !admin.api.isTailscale || d.isExternal == true }, id: \.self) { ip in
                    ValueRow(ip.contains(":") ? "IPv6" : "IPv4", ip, mono: true)
                    Hairline()
                }
                if let u = d.user, !u.isEmpty, !d.isTagged { ValueRow("User", u); Hairline() }
                if let n = d.name, n.contains(".") { ValueRow("MagicDNS", n); Hairline() }
                ValueRow("System", system(d))
                if let v = d.clientVersion, !v.isEmpty {
                    Hairline()
                    ValueRow("Version", v.split(separator: "-").first.map(String.init) ?? v)
                }
                if d.updateAvailable == true {
                    Hairline()
                    if admin.api.server == .headscale {
                        AdminAction("Update Tailscale on it", ask: ("Update this device?", "It must be connected and allow remote updates.")) { try await $0.updateClient(ref) }
                    } else {
                        Notice(text: "A newer version is available.")
                    }
                }
                if let e = d.tailnetLockError, !e.isEmpty { Hairline(); Notice(text: e) }
            }
        }
    }

    private func system(_ d: AdminDevice) -> String {
        if let n = d.distro?.name, !n.isEmpty { return [n.capitalized, d.distro?.version ?? ""].joined(separator: " ") }
        return d.os.flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown"
    }

    @ViewBuilder private func routes(_ d: AdminDevice) -> some View {
        if d.offersExit || d.isExit || !d.subnets.isEmpty {
            Pane("Routes") {
                Card {
                    if d.offersExit || d.isExit {
                        AdminSwitch("Exit node", d.offersExit ? "Other devices may send all traffic through it." : "It doesn't offer this right now.", on: d.isExit) {
                            try await $0.setRoutes(ref, AdminDevice.exitRoutes, to: $1)
                        }
                        if !d.subnets.isEmpty { Hairline() }
                    }
                    ForEach(Array(d.subnets.enumerated()), id: \.element) { i, r in
                        if i > 0 { Hairline() }
                        AdminSwitch(r, d.advertisedRoutes?.contains(r) == true ? nil : "It doesn't offer this right now.", on: d.enabledRoutes?.contains(r) == true) {
                            try await $0.setRoutes(ref, [r], to: $1)
                        }
                    }
                }
            }
        }
    }

    private func access(_ d: AdminDevice) -> some View {
        Pane("Access") {
            Card {
                AdminList(title: "Tags", items: d.tags ?? [], prompt: "tag:server", prefix: "tag:",
                          hint: admin.api.isTailscale ? "A tagged device no longer belongs to a user. The policy file has to define the tag."
                              : "A tagged device no longer belongs to a user, and can't go back. The policy file has to define the tag.",
                          known: admin.knownTags) { try await $0.setTags(ref, $1) }
                Hairline()
                AdminSwitch("Key expiry", expiry(d), on: d.keyExpiryDisabled != true) { try await $0.setKeyExpiry(ref, disabled: !$1) }
            }
        }
    }

    private func expiry(_ d: AdminDevice) -> String {
        if d.keyExpiryDisabled == true { return "It never has to log in again." }
        guard let e = d.expires?.known else { return "It has to log in again from time to time." }
        return e < .now ? "Expired \(e.ago). It has to log in again." : "It has to log in again \(e.ago)."
    }

    private func details(_ d: AdminDevice) -> some View {
        Pane {
            Card {
                AdminLink("Connectivity and keys") {
                    AdminPage("Details") {
                        Pane {
                            Card {
                                if let c = d.created?.known { ValueRow("Added", c.short); Hairline() }
                                if let h = d.hostname { ValueRow("Hostname", h); Hairline() }
                                flag("Ephemeral", d.isEphemeral)
                                flag("Blocks incoming connections", d.blocksIncomingConnections)
                                flag("Tailscale SSH", d.sshEnabled)
                                flag("Same key on several devices", d.multipleConnections)
                                ValueRow("ID", d.ref, mono: true)
                            }
                        }
                        if let c = d.clientConnectivity { connectivity(c) }
                        if let p = d.postureIdentity, let serials = p.serialNumbers, !serials.isEmpty {
                            Pane("Serial numbers") { Card { ForEach(serials, id: \.self) { ValueRow("Serial", $0, mono: true) } } }
                        }
                        Pane("Keys") {
                            Card {
                                ValueRow("Node", d.nodeKey ?? "", mono: true)
                                Hairline()
                                ValueRow("Machine", d.machineKey ?? "", mono: true)
                                if let k = d.tailnetLockKey, !k.isEmpty { Hairline(); ValueRow("Tailnet Lock", k, mono: true) }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func flag(_ name: String, _ v: Bool?) -> some View {
        if let v { ValueRow(name, v ? "Yes" : "No"); Hairline() }
    }

    @ViewBuilder private func connectivity(_ c: AdminDevice.Connectivity) -> some View {
        Pane("Connectivity") {
            Card {
                ValueRow("Changing NAT mapping", c.mappingVariesByDestIP == true ? "Yes" : "No")
                if let s = c.clientSupports {
                    let has = [("UDP", s.udp), ("IPv6", s.ipv6), ("UPnP", s.upnp), ("PCP", s.pcp), ("NAT-PMP", s.pmp), ("Hairpinning", s.hairPinning)]
                    Hairline()
                    ValueRow("Supports", has.filter { $0.1 == true }.map(\.0).joined(separator: ", "))
                }
                ForEach((c.latency ?? [:]).sorted { $0.value.latencyMs ?? 1e9 < $1.value.latencyMs ?? 1e9 }, id: \.key) { k, v in
                    Hairline()
                    ValueRow(v.preferred == true ? "\(k) (used)" : k, v.latencyMs.map { String(format: "%.1f ms", $0) } ?? "")
                }
            }
        }
        if let e = c.endpoints, !e.isEmpty {
            Pane("Endpoints") {
                Card { ForEach(Array(e.enumerated()), id: \.offset) { i, x in if i > 0 { Hairline() }; Text(x).font(.footnote.monospaced()).row(minHeight: 36).contextMenu { CopyButton(x) } } }
            }
        }
    }

    private func danger(_ d: AdminDevice, _ own: Bool) -> some View {
        Pane {
            Card {
                if admin.api.server != .headscaleV1 && d.authorized == true {
                    AdminAction("Take back approval", ask: ("Take back approval of \(d.shortName)?", "It loses its connections until you approve it again."), destructive: true) { try await $0.authorize(ref, false) }
                    Hairline()
                }
                AdminAction("Log out", ask: ("Log out \(d.shortName)?", "Its key expires now, so it has to log in again." + warning(own)), destructive: true) { try await $0.expireKey(ref) }
                Hairline()
                AdminAction("Remove", ask: ("Remove \(d.shortName)?", "It leaves the tailnet." + warning(own)), destructive: true, leaves: true) { try await $0.deleteDevice(ref) }
            }
        }
    }

    private func warning(_ own: Bool) -> String { own ? " This is the iPhone you're using." : "" }
}

// MARK: attributes

struct AdminAttributesView: View {
    @Environment(Admin.self) private var admin
    var device: AdminDevice
    @State private var adding = false

    var body: some View {
        AdminPage("Attributes") {
            Load { try await $0.api.attributes(device.ref) } content: { a in
                let all = (a.attributes ?? [:]).sorted { $0.key < $1.key }
                let custom = all.filter { $0.key.hasPrefix("custom:") }
                if admin.api.isTailscale {
                    Pane("Custom") {
                        Card {
                            ForEach(custom, id: \.key) { k, v in
                                HStack {
                                    TitleAndNote(title: k, note: a.expiries?[k]?.known.map { "Until \($0.short)" }, value: v.shown)
                                    Menu {
                                        Button("Remove", systemImage: "trash", role: .destructive) { Task { await admin.run { try await $0.deleteAttribute(device.ref, k) } } }
                                    } label: { Image(systemName: "ellipsis").foregroundStyle(Theme.fg2).frame(width: 32, height: 36).contentShape(Rectangle()) }
                                        .accessibilityLabel("More for \(k)")
                                }
                                .row()
                                Hairline()
                            }
                            Button { adding = true } label: { Text("Add").font(.subheadline).foregroundStyle(Theme.fg).row() }.buttonStyle(.plain)
                        }
                    }
                }
                let rest = all.filter { !$0.key.hasPrefix("custom:") }
                if !rest.isEmpty {
                    Pane("From the device") {
                        Card { ForEach(Array(rest.enumerated()), id: \.element.key) { i, x in if i > 0 { Hairline() }; ValueRow(x.key, x.value.shown) } }
                    }
                } else if !admin.api.isTailscale {
                    Pane { EmptyNote("No attributes") }
                }
            }
        }
        .sheet(isPresented: $adding) { AttributeForm(device: device).environment(admin) }
    }
}

private struct AttributeForm: View {
    @Environment(Admin.self) private var admin
    var device: AdminDevice
    @State private var key = ""
    @State private var type = "text"
    @State private var text = ""
    @State private var on = true
    @State private var expires = false
    @State private var until = Date.now.addingTimeInterval(7 * 86400)
    @State private var comment = ""
    @State private var others: Set<String> = []

    private var value: AdminValue? {
        switch type {
        case "number": Double(text.replacingOccurrences(of: ",", with: ".")).map(AdminValue.number)
        case "yes or no": .flag(on)
        default: text.isEmpty ? nil : .text(text)
        }
    }

    var body: some View {
        AdminForm(title: "Attribute", valid: !key.isEmpty && value != nil, save: save) {
            Pane {
                Card {
                    FormText("Name", prompt: "tier", hint: "Saved as custom:\(key.isEmpty ? "tier" : key). A new value replaces the old one.", text: $key)
                    Hairline()
                    MenuRow(title: "Type", options: ["text", "number", "yes or no"], selection: $type)
                    Hairline()
                    if type == "yes or no" { FormSwitch("Value", on: $on) } else {
                        FormText("Value", keyboard: type == "number" ? .decimalPad : .default, text: $text)
                    }
                }
                Card {
                    FormSwitch("Expires", on: $expires)
                    if expires { Hairline(); DatePicker("Until", selection: $until, in: Date.now...).font(.subheadline).row() }
                    Hairline()
                    FormText("Comment", hint: "For the audit log.", text: $comment)
                }
            }
            Pane("Also set it on") {
                let list = admin.devices.filter { $0.ref != device.ref && $0.isExternal != true }
                CheckRows(items: list.map(\.ref), name: { admin.deviceName($0) ?? $0 }, chosen: $others)
            }
        }
    }

    private func save(_ admin: Admin) async throws {
        guard let value else { return }
        let name = key.hasPrefix("custom:") ? key : "custom:" + key
        if others.isEmpty {
            try await admin.api.setAttribute(device.ref, name, value, expiry: expires ? until : nil, comment: comment)
        } else {
            try await admin.api.setAttribute(on: [device.ref] + others, name, value, expiry: expires ? until : nil, comment: comment)
        }
    }
}

// MARK: sharing

struct AdminDeviceInvites: View {
    @Environment(Admin.self) private var admin
    var device: AdminDevice
    @State private var adding = false

    var body: some View {
        AdminPage("Sharing") {
            Load { try await $0.api.deviceInvites(device.ref) } content: { invites in
                if invites.isEmpty { Pane { EmptyNote("Not shared") } } else {
                    Pane("Invites") {
                        Rows(invites) { i in
                            InviteRow(title: i.accepted == true ? i.acceptedBy?.loginName ?? "Accepted" : i.email.flatMap { $0.isEmpty ? nil : $0 } ?? "Anyone with the link",
                                      note: [i.accepted == true ? "Accepted" : i.created?.known.map { "Made \($0.ago)" }, i.multiUse == true ? "more than once" : nil,
                                             i.allowExitNode == true ? "exit node too" : nil].compactMap { $0 }.joined(separator: ", "),
                                      link: i.accepted == true && i.multiUse != true ? nil : i.inviteUrl,
                                      resend: i.email?.isEmpty == false && i.accepted != true ? { try await $0.resendDeviceInvite(i.id) } : nil,
                                      remove: { try await $0.deleteDeviceInvite(i.id) })
                        }
                    }
                }
            }
            Button("Invite someone") { adding = true }.buttonStyle(PillButtonStyle(prominent: true, size: .wide))
        }
        .sheet(isPresented: $adding) { ShareForm(device: device).environment(admin) }
    }
}

/// An open invite, with what can be done to it.
struct InviteRow: View {
    @Environment(Admin.self) private var admin
    var title: String
    var note: String
    var link: String?
    var resend: ((AdminAPI) async throws -> Void)?
    var remove: (AdminAPI) async throws -> Void

    var body: some View {
        HStack {
            TitleAndNote(title: title, note: note)
            Spacer()
            if let link, !link.isEmpty { ShareLink(item: link) { Image(systemName: "square.and.arrow.up").foregroundStyle(Theme.fg2).frame(width: 36, height: 36) } }
            Menu {
                if let link, !link.isEmpty { CopyButton(link) }
                if let resend { Button("Send the email again", systemImage: "envelope") { Task { await admin.run(resend) } } }
                Button("Remove", systemImage: "trash", role: .destructive) { Task { await admin.run(remove) } }
            } label: { Image(systemName: "ellipsis").foregroundStyle(Theme.fg2).frame(width: 32, height: 36).contentShape(Rectangle()) }
                .accessibilityLabel("More for \(title)")
        }
        .row()
    }
}

private struct ShareForm: View {
    var device: AdminDevice
    @State private var email = ""
    @State private var multi = false
    @State private var exit = false

    var body: some View {
        AdminForm(title: "Share \(device.shortName)", button: "Invite", save: { admin in
            let i = try await admin.api.inviteToDevice(device.ref, email: email, multiUse: multi, exitNode: exit)
            if email.isEmpty, let u = i?.inviteUrl { admin.made = .init(title: "Invite link", value: u, note: "Anyone with this link can use \(device.shortName).") }
        }) {
            Pane {
                Card {
                    FormText("Email", hint: "Optional. Without one, you get a link to send.", keyboard: .emailAddress, text: $email)
                    Hairline()
                    FormSwitch("Works more than once", on: $multi)
                    Hairline()
                    FormSwitch("Allow as exit node", on: $exit)
                }
            }
        }
    }
}
