import SwiftUI

struct AdminDNSView: View {
    @Environment(Admin.self) private var admin
    @State private var editing: Nameserver?

    /// A nameserver, for everything or for one domain.
    struct Nameserver: Identifiable {
        var id: String { domain + " " + address }
        var domain = ""
        var address = ""
        var exit = false
        /// What it replaces.
        var old: String?
    }

    var body: some View {
        AdminPage("DNS") {
            Load { try await $0.api.dns() } content: { dns in
                let global = (dns.nameservers ?? []).map { Nameserver(address: $0.address ?? "", exit: $0.useWithExitNode ?? false) }
                Pane {
                    Card {
                        AdminSwitch("MagicDNS", "Devices reach each other by name.", on: dns.preferences?.magicDNS ?? false) { api, on in
                            try await change(api) { d in d.preferences = with(d.preferences) { $0.magicDNS = on } }
                        }
                        Hairline()
                        AdminSwitch("Override local DNS", "Devices ask these nameservers instead of their network's.", on: dns.preferences?.overrideLocalDNS ?? false) { api, on in
                            try await change(api) { d in d.preferences = with(d.preferences) { $0.overrideLocalDNS = on } }
                        }
                        .disabled(global.isEmpty && dns.preferences?.overrideLocalDNS != true)
                    }
                }
                Pane("Nameservers") { servers(global, dns, domain: "") }
                ForEach((dns.splitDNS ?? [:]).keys.sorted(), id: \.self) { domain in
                    Pane("For \(domain)") {
                        servers(((dns.splitDNS?[domain] ?? nil) ?? []).map { Nameserver(domain: domain, address: $0.address ?? "", exit: $0.useWithExitNode ?? false) }, dns, domain: domain)
                    }
                }
                Pane {
                    Card {
                        AdminList(title: "Search domains", items: dns.searchPaths ?? [], prompt: "corp.example.com",
                                  hint: "Added to short names, in this order.") { api, v in try await change(api) { $0.searchPaths = v } }
                    }
                }
                Button("Add nameserver") { editing = Nameserver() }.buttonStyle(PillButtonStyle(prominent: true, size: .wide))
            }
        }
        .sheet(item: $editing) { NameserverForm(ns: $0, save: put).environment(admin) }
    }

    private func with(_ p: AdminDNS.Preferences?, _ f: (inout AdminDNS.Preferences) -> Void) -> AdminDNS.Preferences {
        var p = p ?? .init()
        f(&p)
        return p
    }

    /// The API replaces the whole configuration, so start from what it is now.
    private func change(_ api: AdminAPI, _ f: (inout AdminDNS) -> Void) async throws {
        var d = try await api.dns()
        f(&d)
        try await api.setDNS(d)
    }

    private func servers(_ list: [Nameserver], _ dns: AdminDNS, domain: String) -> some View {
        Card {
            if list.isEmpty { Text(domain.isEmpty ? "Devices use their network's own." : "None").font(.footnote).foregroundStyle(Theme.fg2).row() }
            ForEach(Array(list.enumerated()), id: \.element.id) { i, n in
                if i > 0 { Hairline() }
                HStack {
                    TitleAndNote(title: n.address, note: n.exit ? "Also with an exit node" : nil)
                    Spacer()
                    Menu {
                        Button("Edit", systemImage: "pencil") { var e = n; e.old = n.address; editing = e }
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            Task { await admin.run { api in try await change(api) { remove(n.address, domain, &$0) } } }
                        }
                    } label: { Image(systemName: "ellipsis").foregroundStyle(Theme.fg2).frame(width: 32, height: 36).contentShape(Rectangle()) }
                        .accessibilityLabel("More for \(n.address)")
                }
                .row()
            }
        }
    }

    private func remove(_ address: String, _ domain: String, _ d: inout AdminDNS) {
        if domain.isEmpty {
            d.nameservers?.removeAll { $0.address == address }
            // The server refuses to override with nothing.
            if d.nameservers?.isEmpty != false { d.preferences?.overrideLocalDNS = false }
            return
        }
        let left = ((d.splitDNS?[domain] ?? nil) ?? []).filter { $0.address != address }
        if left.isEmpty { d.splitDNS?.removeValue(forKey: domain) } else { d.splitDNS?[domain] = left }
    }

    private func put(_ n: Nameserver, _ before: Nameserver, _ api: AdminAPI) async throws {
        try await change(api) { d in
            let new = AdminResolver(address: n.address, useWithExitNode: n.exit)
            func placed(in list: [AdminResolver]) -> [AdminResolver] {
                var l = list
                if before.domain == n.domain, let i = l.firstIndex(where: { $0.address == before.old }) { l[i] = new } else { l.append(new) }
                return l
            }
            if let old = before.old, before.domain != n.domain { remove(old, before.domain, &d) }
            if n.domain.isEmpty { d.nameservers = placed(in: d.nameservers ?? []) } else {
                var split = d.splitDNS ?? [:]
                split[n.domain] = placed(in: (split[n.domain] ?? nil) ?? [])
                d.splitDNS = split
            }
        }
    }
}

private struct NameserverForm: View {
    @State var ns: AdminDNSView.Nameserver
    private let before: AdminDNSView.Nameserver
    private let save: (AdminDNSView.Nameserver, AdminDNSView.Nameserver, AdminAPI) async throws -> Void

    init(ns: AdminDNSView.Nameserver, save: @escaping (AdminDNSView.Nameserver, AdminDNSView.Nameserver, AdminAPI) async throws -> Void) {
        _ns = State(initialValue: ns)
        before = ns
        self.save = save
    }

    private var clean: AdminDNSView.Nameserver {
        var n = ns
        n.address = n.address.trimmingCharacters(in: .whitespaces)
        n.domain = n.domain.trimmingCharacters(in: .whitespaces).lowercased()
        return n
    }

    var body: some View {
        AdminForm(title: "Nameserver", valid: !clean.address.isEmpty, save: { try await save(clean, before, $0.api) }) {
            Pane {
                Card {
                    FormText("Address", prompt: "1.1.1.1", hint: "An IP address, or a DNS over HTTPS address that Tailscale knows.", keyboard: .URL, text: $ns.address)
                    Hairline()
                    FormText("Only for a domain", prompt: "corp.example.com", hint: "Leave it empty to use it for everything.", keyboard: .URL, text: $ns.domain)
                    Hairline()
                    FormSwitch("Use with an exit node", "Needs Tailscale 1.88.1 or later.", on: $ns.exit)
                }
            }
        }
    }
}
