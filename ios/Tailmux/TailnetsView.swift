import SwiftUI

struct TailnetsView: View {
    @Environment(Store.self) private var store
    @Environment(Phone.self) private var phone
    @State private var adding = false

    private var hasSwitch: Bool { store.mode == .phone && phone.vpnInstalled }

    var body: some View {
        Page(title: "Tailnets") {
            if store.mode == .phone {
                Button { adding = true } label: { Label("Add", systemImage: "plus") }
                    .buttonStyle(PillButtonStyle(prominent: true))
                    .disabled(store.status == nil)
                    .accessibilityIdentifier("add-tailnet")
            } else if store.status != nil {
                SummaryLine()
            }
        } content: {
            if hasSwitch {
                Pane { Card { VPNToggle() } }
                if let e = phone.vpnError { Notice(text: e, color: Theme.red) }
            } else if store.mode == .phone {
                SummaryLine().padding(.horizontal, 10).padding(.bottom, 4)
            }
            if store.status != nil && (phone.vpnConnected || !hasSwitch) {
                live
            } else if !hasSwitch {
                if store.offline != nil { OfflineView() } else { ProgressView().frame(maxWidth: .infinity).padding(40) }
            }
        }
        .refreshable { await store.refresh(); await store.refreshSlow() }
        .sheet(isPresented: $adding) { AddTailnetSheet() }
    }

    @ViewBuilder private var live: some View {
        if store.offline != nil { Notice(text: "Lost Tailmux; retrying") }
        if store.tailnets.isEmpty {
            Pane { EmptyNote("No tailnets").accessibilityIdentifier("no-tailnets") }
        } else {
            ForEach(store.tailnets) { TailnetCard(t: $0) }
        }
        ExitRow()
        if store.tailnets.contains(where: \.running) {
            HStack(spacing: Theme.gap) {
                RateTile(title: "Download", symbol: "arrow.down", color: Theme.accent, values: store.total(\.rx))
                RateTile(title: "Upload", symbol: "arrow.up", color: Theme.green, values: store.total(\.tx))
            }
        }
    }
}

extension TailnetStatus {
    /// Its state in a few words.
    var detail: String {
        if isPaused { return "Paused to save memory" }
        if !enabled { return "Off" }
        if needsSignature { return "Needs signing" }
        if login != nil { return "Logged out" }
        if let problem { return problem }
        switch state {
        case "Running": return "\(online) of \(peers) online"
        case "NeedsLogin": return "Logged out"
        case "Starting", "NoState", "", nil: return "Connecting…"
        case let s?: return s
        }
    }

    var login: URL? { authUrl.flatMap { $0.isEmpty ? nil : URL(string: $0) } }
    var needsAttention: Bool { isPaused || enabled && (needsSignature || login != nil || problem != nil) }
}

/// A tailnet at a glance: its devices as dots, its traffic as a line.
struct TailnetCard: View {
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    var t: TailnetStatus

    @ScaledMetric(relativeTo: .caption) private var figures = 84.0

    var body: some View {
        let color = store.color(for: t.name)
        NavigationLink { TailnetDetailView(name: t.name) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Dot(color: t.running ? color : Color.primary.opacity(0.2), size: 9)
                    Text(t.name).font(.subheadline.weight(.semibold)).foregroundStyle(t.enabled ? Theme.fg : Theme.fg2)
                    if !t.running {
                        Text(t.detail).font(.caption).foregroundStyle(t.needsAttention ? Theme.orange : Theme.fg2)
                    }
                    Spacer(minLength: 60) // the switch or the login button
                }
                .lineLimit(1)
                .frame(minHeight: 28)
                if t.running { picture(color) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(t.name), \(t.detail)")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("tailnet-\(t.name)")
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 0) {
                if t.enabled, let url = t.login {
                    Button("Log in") { openURL(url) }.buttonStyle(PillButtonStyle(prominent: true))
                }
                TailnetSwitch(t: t)
            }
            .padding(.trailing, 2)
        }
        .background(Theme.pane, in: RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous))
    }

    @ViewBuilder private func picture(_ color: Color) -> some View {
        let s = store.stats[t.name]
        HStack(spacing: 12) {
            DeviceDots(online: t.online, total: t.peers, color: color)
            (Text("\(t.online)").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.fg)
                + Text(" of \(t.peers)").font(.caption).foregroundStyle(Theme.fg2))
                .monospacedDigit()
                .frame(width: figures, alignment: .trailing)
        }
        .frame(minHeight: 20)
        .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 12) {
            Sparkline(values: store.series(t.name), color: color)
            VStack(alignment: .trailing, spacing: 0) {
                Text("\(formatRate(s?.rx?.last ?? 0)) ↓")
                Text("\(formatRate(s?.tx?.last ?? 0)) ↑")
            }
            .font(.caption2.monospacedDigit()).foregroundStyle(Theme.fg2)
            .frame(width: figures, alignment: .trailing)
        }
        .frame(minHeight: 28)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct TailnetSwitch: View {
    @Environment(Store.self) private var store
    var t: TailnetStatus

    var body: some View {
        Toggle(t.name, isOn: Binding(get: { t.enabled }, set: { store.setEnabled(t.name, $0) }))
            .toggleStyle(BarePillSwitchStyle(tint: store.color(for: t.name)))
            .disabled(store.pending.contains(t.name))
            .accessibilityIdentifier("toggle-\(t.name)")
    }
}

struct TailnetDetailView: View {
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    var name: String
    @State private var confirmRemove = false
    @State private var confirmLogout = false

    var body: some View {
        Page(title: name, pushed: true) {
            if let t = store.tailnets.first(where: { $0.name == name }) {
                Pane {
                    HStack(spacing: 10) {
                        Dot(color: t.running ? store.color(for: name) : Color.primary.opacity(0.2))
                        Text(t.detail)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(t.needsAttention ? Theme.orange : Theme.fg)
                        Spacer()
                        if let url = t.login {
                            Button("Log in") { openURL(url) }.buttonStyle(PillButtonStyle(prominent: true))
                        }
                    }
                    .padding(.leading, 12)
                    .frame(minHeight: 44)
                    .overlay(alignment: .trailing) { if t.login == nil { TailnetSwitch(t: t) } }
                    facts(t)
                    if t.isPaused {
                        Text("iOS ends a VPN that uses too much memory. Turning this on can pause another tailnet.")
                            .font(.caption).foregroundStyle(Theme.fg2)
                            .padding(.horizontal, 12).padding(.bottom, 4)
                    }
                }
                Pane {
                    Card {
                        NavigationLink { AdminGate(tailnet: name) } label: {
                            HStack {
                                SettingLabel("Manage", "Devices, users, access and more, if you're an admin.")
                                Spacer()
                                Chevron()
                            }
                            .row()
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("manage")
                    }
                }
                if let lock = t.lock, lock.enabled, !lock.signed {
                    Pane("Tailnet Lock") {
                        Card {
                            Text("Run this on a signing device.").font(.footnote).foregroundStyle(Theme.fg2).row(minHeight: 36)
                            if let cmd = lock.signCommand {
                                Hairline()
                                Text(cmd).font(.caption.monospaced()).textSelection(.enabled).row()
                                    .contextMenu { CopyButton(cmd) }
                            }
                        }
                    }
                }
                if let routes = t.routes, !routes.isEmpty {
                    Pane("Routes") {
                        Card {
                            ForEach(Array(routes.enumerated()), id: \.offset) { i, r in
                                if i > 0 { Hairline() }
                                Text(r).font(.footnote.monospaced()).foregroundStyle(Theme.fg).row(minHeight: 36)
                                    .contextMenu { CopyButton(r) }
                            }
                        }
                    }
                }
                if store.mode == .phone { PolicySection(name: name) }
                Pane {
                    Card {
                        Button { confirmLogout = true } label: {
                            Text("Log out").font(.subheadline).foregroundStyle(Theme.red).row()
                        }
                        if store.mode == .phone {
                            Hairline()
                            Button { confirmRemove = true } label: {
                                Text("Remove").font(.subheadline).foregroundStyle(Theme.red).row()
                            }
                            .accessibilityIdentifier("remove-tailnet")
                        }
                    }
                    .buttonStyle(.plain)
                }
            } else {
                EmptyNote("Not available")
            }
        }
        .confirmationDialog("Log out of \(name)?", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("Log out", role: .destructive) {
                Task { if let u = await store.logout(name) { openURL(u) } }
            }
        } message: {
            Text("Its login page opens, so you can log in again.")
        }
        .confirmationDialog("Remove \(name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                Task {
                    await store.removeTailnet(name)
                    if !store.tailnets.contains(where: { $0.name == name }) { dismiss() }
                }
            }
        } message: {
            Text("This iPhone signs out of it.")
        }
    }

    private func facts(_ t: TailnetStatus) -> some View {
        Card {
            if let s = t.suffix, !s.isEmpty { ValueRow("MagicDNS", s); Hairline() }
            ForEach(t.selfIps ?? [], id: \.self) { ip in
                ValueRow(ip.contains(":") ? "IPv6" : "IPv4", ip, mono: true)
                Hairline()
            }
            if let s = store.stats[name] {
                ValueRow("Connections", "\(s.conns)")
                Hairline()
                ValueRow("Transferred", formatBytes(Double(s.rxTotal) + Double(s.txTotal)))
            }
        }
    }
}

/// What a tailnet may do on this iPhone. The switches show the saved
/// config, which the daemon rewrites when a change has taken effect.
struct PolicySection: View {
    @Environment(Store.self) private var store
    var name: String
    @State private var asked: (key: PolicyKey, on: Bool)?
    @State private var confirmShieldsDown = false

    var body: some View {
        let busy = store.pending.contains(name)
        Pane(title: "Policies") {
            if busy { ProgressView().controlSize(.mini) }
        } content: {
            Card {
                policy("Shields Up", "Block incoming connections.", id: "policy-shields", isOn: Binding(
                    get: { value(.shieldsUp) },
                    set: { if $0 { set(.shieldsUp, true) } else { confirmShieldsDown = true } }
                ))
                .confirmationDialog("Let \(name) connect to this iPhone?", isPresented: $confirmShieldsDown, titleVisibility: .visible) {
                    Button("Turn off Shields Up", role: .destructive) { set(.shieldsUp, false) }
                } message: {
                    Text("Devices its access rules allow will be able to open connections to this iPhone.")
                }
                Hairline()
                policy("Peers only", "Ignore its subnets and DNS settings.", id: "policy-peers",
                       isOn: Binding(get: { value(.peerOnly) }, set: { set(.peerOnly, $0) }))
                Hairline()
                policy("Keep own DNS", "Ignore its \u{201C}Override local DNS\u{201D}. Its own names still work.", id: "policy-dns",
                       isOn: Binding(get: { value(.noDNSOverride) }, set: { set(.noDNSOverride, $0) }))
                    .disabled(value(.peerOnly)) // which ignores all its DNS settings
            }
            Text("A change reconnects \(name) and drops its open connections.")
                .font(.caption).foregroundStyle(Theme.fg2).padding(.horizontal, 9).padding(.bottom, 4)
        }
        .disabled(busy || store.offline != nil)
    }

    private func policy(_ title: String, _ why: String, id: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { SettingLabel(title, why) }
            .toggleStyle(PillSwitchStyle())
            .accessibilityIdentifier(id)
            .row()
    }

    private func value(_ key: PolicyKey) -> Bool {
        if let asked, asked.key == key { return asked.on }
        return PhoneConfig.record(name)[key.rawValue] as? Bool == true
    }

    private func set(_ key: PolicyKey, _ on: Bool) {
        asked = (key, on)
        Task {
            await store.setPolicy(name, key, on)
            asked = nil
        }
    }
}

/// A setting's name and its one line of why.
struct SettingLabel: View {
    var title: String
    var why: String

    init(_ title: String, _ why: String) {
        self.title = title
        self.why = why
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.subheadline).foregroundStyle(Theme.fg)
            Text(why).font(.caption).foregroundStyle(Theme.fg2)
        }
    }
}

// MARK: throughput

extension Store {
    /// All tailnets' last 40 samples added up, newest last.
    func total(_ key: KeyPath<TailnetStats, [Double]?>) -> [Double] {
        var sum = [Double](repeating: 0, count: 40)
        for t in tailnets {
            let s = (stats[t.name]?[keyPath: key] ?? []).suffix(sum.count)
            for (i, v) in s.enumerated() { sum[sum.count - s.count + i] += v }
        }
        return sum
    }
}

struct RateTile: View {
    var title: String
    var symbol: String
    var color: Color
    var values: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: symbol).font(.caption.weight(.medium)).foregroundStyle(Theme.fg2)
            Text(formatRate(values.last ?? 0))
                .font(.headline.monospacedDigit()).foregroundStyle(color)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottom) { Sparkline(values: values, color: color, filled: true).frame(height: 22) }
        .background(Theme.pane)
        .clipShape(RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
