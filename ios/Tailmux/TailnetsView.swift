import Charts
import SwiftUI

struct TailnetsView: View {
    @Environment(Store.self) private var store
    @Environment(Phone.self) private var phone

    var body: some View {
        Group {
            if store.status != nil || hasSwitch {
                list
            } else if store.offline != nil {
                OfflineView()
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Tailnets")
        .refreshable { await store.refresh(); await store.refreshSlow() }
    }

    private var hasSwitch: Bool { store.mode == .phone && phone.vpnInstalled }

    private var list: some View {
        List {
            if hasSwitch {
                Section {
                    VPNToggle()
                } footer: {
                    if let e = phone.vpnError {
                        Text(e).foregroundStyle(.red)
                    } else if !phone.vpnOn {
                        Text("Turn it on to reach your tailnets. This stops any other VPN.")
                    }
                }
            } else {
                Section {
                    SummaryLine()
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                }
                .listSectionSpacing(.compact)
            }
            if store.status != nil && (phone.vpnConnected || !hasSwitch) { live }
        }
    }

    @ViewBuilder private var live: some View {
        if store.offline != nil {
            Section {
                Label("Lost tailmux; retrying", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
        Section {
            if store.tailnets.isEmpty {
                Text("None yet. Add one in Settings.").foregroundStyle(.secondary)
                    .accessibilityIdentifier("no-tailnets")
            }
            ForEach(store.tailnets) { t in
                NavigationLink { TailnetDetailView(name: t.name) } label: { TailnetRow(t: t) }
            }
        }
        Section("Exit node") {
            NavigationLink { ExitNodesView() } label: { ExitRow() }
        }
        if !store.series(store.tailnets.first?.name ?? "").isEmpty {
            Section("Throughput, last two minutes") {
                if store.tailnets.contains(where: { $0.running && store.series($0.name).contains { $0 > 0 } }) {
                    ThroughputChart().frame(height: 140)
                } else {
                    Text("No traffic").foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct TailnetRow: View {
    @Environment(Store.self) private var store
    var t: TailnetStatus

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(t.running ? store.color(for: t.name) : Color.secondary.opacity(0.3))
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.name).font(.body.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(t.isPaused || t.needsSignature || t.error != nil ? .orange : .secondary)
                    .accessibilityIdentifier("state-\(t.name)")
            }
            Spacer()
            if t.running {
                Text(formatRate(store.rate(t.name))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Toggle("", isOn: Binding(get: { t.enabled }, set: { store.setEnabled(t.name, $0) }))
                .labelsHidden()
                .disabled(store.pending.contains(t.name))
                .accessibilityIdentifier("toggle-\(t.name)")
        }
    }

    private var detail: String {
        if t.isPaused { return "Paused to save memory" }
        if !t.enabled { return "Off" }
        if t.needsSignature { return "Needs a Tailnet Lock signature" }
        if let e = t.error, !e.isEmpty { return e }
        switch t.state {
        case "Running": return "\(t.online) of \(t.peers) devices online"
        case "NeedsLogin": return "Needs login"
        case let s?: return s
        case nil: return "Starting"
        }
    }
}

struct TailnetDetailView: View {
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    var name: String

    var body: some View {
        let t = store.tailnets.first { $0.name == name }
        List {
            if let t {
                Section {
                    LabeledContent("State", value: t.isPaused ? "Paused" : t.enabled ? (t.state ?? "Starting") : "Off")
                    if let s = t.suffix, !s.isEmpty { LabeledContent("MagicDNS", value: s) }
                    ForEach(t.selfIps ?? [], id: \.self) { ip in
                        LabeledContent("This device", value: ip).textSelection(.enabled)
                    }
                    LabeledContent("Devices", value: "\(t.online) online, \(t.peers) total")
                    if let s = store.stats[name] {
                        LabeledContent("Connections", value: "\(s.conns)")
                    }
                }
                if t.isPaused {
                    Section {
                        Button("Turn \(name) on again") { store.setEnabled(name, true) }
                            .disabled(store.pending.contains(name))
                    } footer: {
                        Text("iOS ends a VPN that uses too much memory, so tailmux paused this tailnet to keep the others connected. If memory runs out again, tailmux pauses another one. Turning off a tailnet you don't need makes room.")
                    }
                }
                if store.mode == .phone { PolicySection(name: name) }
                if let url = t.authUrl.flatMap(URL.init(string:)) {
                    Section {
                        Button("Log in to \(name)") { openURL(url) }
                    } footer: { Text("Opens the login page. tailmux picks up the login by itself.") }
                }
                if let lock = t.lock, lock.enabled {
                    Section("Tailnet Lock") {
                        LabeledContent("Signed", value: lock.signed ? "Yes" : "No")
                        if !lock.signed, let cmd = lock.signCommand {
                            Text("Run this on a signing device:").font(.caption)
                            Text(cmd).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
                if let routes = t.routes, !routes.isEmpty {
                    Section("Subnet routes") {
                        ForEach(routes, id: \.self) { Text($0).font(.callout.monospaced()) }
                    }
                }
                Section {
                    Button("Log out and log in again", role: .destructive) {
                        Task { if let u = await store.logout(name) { openURL(u) } }
                    }
                }
            }
        }
        .navigationTitle(name)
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
        Section {
            Toggle(isOn: Binding(
                get: { value(.shieldsUp) },
                set: { if $0 { set(.shieldsUp, true) } else { confirmShieldsDown = true } }
            )) {
                Text("Shields Up")
                Text("Block incoming connections from this tailnet.")
            }
            .accessibilityIdentifier("policy-shields")
            .confirmationDialog("Let \(name) connect to this iPhone?", isPresented: $confirmShieldsDown, titleVisibility: .visible) {
                Button("Turn off Shields Up", role: .destructive) { set(.shieldsUp, false) }
            } message: {
                Text("Devices its access rules allow will be able to open connections to this iPhone.")
            }
            Toggle(isOn: Binding(get: { value(.peerOnly) }, set: { set(.peerOnly, $0) })) {
                Text("Peers only")
                Text("Ignore advertised subnets and DNS settings.")
            }
            .accessibilityIdentifier("policy-peers")
            Toggle(isOn: Binding(get: { value(.noDNSOverride) }, set: { set(.noDNSOverride, $0) })) {
                Text("Keep own DNS")
                Text("Ignore this tailnet's \u{201C}Override local DNS\u{201D}. Its own names still work.")
            }
            .disabled(value(.peerOnly)) // which ignores all its DNS settings
            .accessibilityIdentifier("policy-dns")
        } header: {
            HStack {
                Text("Policies")
                if busy { ProgressView().controlSize(.mini) }
            }
        } footer: {
            Text("Changing a policy reconnects \(name) and drops its open connections. You stay signed in.")
        }
        .disabled(busy || store.offline != nil)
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

struct ExitRow: View {
    @Environment(Store.self) private var store

    var body: some View {
        if let e = store.exitNode {
            VStack(alignment: .leading, spacing: 2) {
                Text(e.displayName)
                Text(e.error ?? (e.active ? "In use, via \(e.tailnet)" : "Waiting for it to come online"))
                    .font(.caption).foregroundStyle(e.error == nil && e.active ? Color.secondary : Color.orange)
            }
        } else {
            Text("None").foregroundStyle(.secondary)
        }
    }
}

struct ExitNodesView: View {
    @Environment(Store.self) private var store
    @State private var query = ""

    var body: some View {
        let q = query.lowercased()
        let shown = q.isEmpty ? store.exitNodes : store.exitNodes.filter {
            [$0.name, $0.fqdn, $0.tailnet, $0.location?.country ?? "", $0.location?.city ?? ""]
                .contains { $0.lowercased().contains(q) }
        }
        List {
            Button { store.setExitNode(nil) } label: {
                HStack {
                    Text("None")
                    Spacer()
                    if store.exitNode == nil { Image(systemName: "checkmark") }
                }
            }
            ForEach(Array(Set(shown.map(\.tailnet))).sorted(), id: \.self) { tn in
                Section(tn) {
                    ForEach(shown.filter { $0.tailnet == tn }) { n in
                        Button { store.setExitNode(n) } label: {
                            HStack {
                                Text(n.location.map { $0.flag + " " } ?? "") + Text(n.location?.city ?? n.name)
                                if !n.online { Text("offline").font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                if n.isSelected { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            }
        }
        .overlay {
            if store.exitNodes.isEmpty {
                ContentUnavailableView("No exit nodes", systemImage: "arrow.up.forward.circle",
                                       description: Text("No device in your tailnets offers itself as an exit node."))
            }
        }
        .searchable(text: $query, prompt: "Name, country or city")
        .navigationTitle("Exit node")
    }
}

struct ThroughputChart: View {
    @Environment(Store.self) private var store

    var body: some View {
        Chart {
            ForEach(store.tailnets.filter(\.running)) { t in
                let s = store.series(t.name)
                ForEach(Array(s.enumerated()), id: \.offset) { i, v in
                    AreaMark(x: .value("Seconds", i - s.count), y: .value("Bytes/s", v), stacking: .standard)
                        .foregroundStyle(by: .value("Tailnet", t.name))
                        .interpolationMethod(.monotone)
                }
            }
        }
        .chartForegroundStyleScale(domain: store.tailnets.map(\.name), range: store.tailnets.indices.map { tailnetColors[$0 % tailnetColors.count] })
        .chartYAxis { AxisMarks { v in AxisValueLabel { Text(formatRate(v.as(Double.self) ?? 0)) } } }
        .chartXAxis(.hidden)
        .chartXScale(domain: -120 ... 0) // or a new tailnet's few seconds would fill the chart
    }
}
