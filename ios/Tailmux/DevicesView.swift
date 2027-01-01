import SwiftUI

/// Devices by tailnet. The tiles show how much of each is up and narrow the
/// list; offline devices fold away under each tailnet.
struct DevicesView: View {
    @Environment(Store.self) private var store
    @State private var query = ""
    @State private var chosen: String?
    @State private var offlineShown: Set<String> = []
    @State private var copied: PeerInfo?
    @State private var reaching: PeerInfo?

    private struct Group: Identifiable {
        var id: String { name }
        var name: String
        var online: [PeerInfo]
        var offline: [PeerInfo]
        var total: Int { online.count + offline.count }
    }

    /// The tailnets that have some of peers, and the one to keep anyway.
    private func groups(_ peers: [PeerInfo], keep: String? = nil) -> [Group] {
        let byTailnet = Dictionary(grouping: peers, by: \.tailnet)
        return store.tailnets.compactMap { t in
            guard let peers = byTailnet[t.name] ?? (t.name == keep ? [] : nil) else { return nil }
            return Group(name: t.name,
                         online: peers.filter(\.online).sorted { $0.name < $1.name },
                         offline: peers.filter { !$0.online }.sorted { ($1.lastSeen ?? 0, $0.name) < ($0.lastSeen ?? 0, $1.name) })
        }
    }

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let found = q.isEmpty ? store.peers : store.peers.filter {
            [$0.name, $0.alias, $0.fqdn, $0.tailnet].contains { $0.lowercased().contains(q) }
                || ($0.ips ?? []).contains { $0.hasPrefix(q) }
                || $0.os?.lowercased().hasPrefix(q) == true
        }
        // A tailnet that was removed can't keep the list empty.
        let only = store.tailnets.contains { $0.name == chosen } ? chosen : nil
        let all = groups(store.peers, keep: only)
        let shown = groups(found).filter { only == nil || $0.name == only }
        let exits = Set(store.exitNodes.map { $0.tailnet + "/" + $0.name })

        Page(title: "Devices") {
            if store.status != nil {
                Text("\(store.peers.filter(\.online).count) of \(store.peers.count) online")
                    .font(.caption).foregroundStyle(Theme.fg2)
            }
            if store.mode == .phone {
                NavigationLink { FilesView() } label: {
                    Label(store.waitingFiles > 0 ? "Files \(store.waitingFiles)" : "Files", systemImage: "tray.full")
                }
                .buttonStyle(PillButtonStyle(prominent: store.waitingFiles > 0))
                .accessibilityIdentifier("files")
            }
        } content: {
            if store.status == nil && store.offline != nil {
                OfflineView()
            } else {
                SearchField(prompt: "Name, IP or system", text: $query)
                if all.count > 1 { tiles(all, only: only) }
                if shown.isEmpty {
                    Pane { EmptyNote(q.isEmpty ? "No devices yet" : "No matching devices") }
                } else {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(shown) { g in
                            // By value: two devices can share a name.
                            Section {
                                ForEach(g.online, id: \.self) { row($0, exits) }
                                if !g.offline.isEmpty {
                                    let open = !q.isEmpty || offlineShown.contains(g.name)
                                    if q.isEmpty { offlineToggle(g, open: open) }
                                    if open { ForEach(g.offline, id: \.self) { row($0, exits) } }
                                }
                            } header: {
                                if only == nil && all.count > 1 { header(g.name) }
                            }
                        }
                    }
                    .padding(.vertical, 5)
                    .background(Theme.pane, in: RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous))
                }
            }
        }
        .refreshable { await store.refreshSlow() }
        .navigationDestination(item: $reaching) { ReachView(initialHost: store.address(of: $0), pushed: true) }
        .sensoryFeedback(.success, trigger: copied) { $1 != nil }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { copied = nil }
        }
    }

    private func tiles(_ all: [Group], only: String?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                DeviceTile(name: "All", parts: all.map { (store.color(for: $0.name), $0.online.count) }, total: store.peers.count,
                           selected: only == nil) { chosen = nil }
                ForEach(all) { g in
                    DeviceTile(name: g.name, parts: [(store.color(for: g.name), g.online.count)], total: g.total, selected: only == g.name) {
                        chosen = only == g.name ? nil : g.name
                    }
                }
            }
            .padding(.horizontal, 10)
        }
        .padding(.horizontal, -10) // scrolls to the edges of the screen
    }

    private func header(_ name: String) -> some View {
        HStack(spacing: 8) {
            Dot(color: store.color(for: name))
            Text(name).font(.footnote.weight(.semibold)).foregroundStyle(Theme.fg)
            Spacer()
        }
        .padding(.horizontal, 15)
        .frame(minHeight: 32)
        .background(Theme.pane)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func offlineToggle(_ g: Group, open: Bool) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) {
                if open { offlineShown.remove(g.name) } else { offlineShown.insert(g.name) }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 20)
                Text("\(g.offline.count) offline").font(.footnote)
                Spacer()
            }
            .foregroundStyle(Theme.fg2)
            .row(minHeight: 40)
        }
        .buttonStyle(.plain)
        .accessibilityValue(open ? "expanded" : "collapsed")
        .accessibilityIdentifier("offline-\(g.name)")
    }

    private func row(_ p: PeerInfo, _ exits: Set<String>) -> some View {
        PeerRow(p: p, exit: exits.contains(p.id), copied: copied == p) { copy(store.address(of: p), of: p) }
            .background(Theme.pane) // held, it lifts over the rows around it
            .contextMenu {
                Button("Reach", systemImage: "point.3.connected.trianglepath.dotted") { reaching = p }
                let address = store.address(of: p)
                ForEach([address] + (p.ips ?? []) + (address == p.fqdn ? [] : [p.fqdn]), id: \.self) { v in
                    Button("Copy \(v)", systemImage: "doc.on.doc") { copy(v, of: p) }
                }
                // The row has room for only the first.
                if !p.subnets.isEmpty {
                    Section("Routes") {
                        ForEach(p.subnets, id: \.self) { r in
                            Button("Copy \(r)", systemImage: "doc.on.doc") { copy(r, of: p) }
                        }
                    }
                }
            }
    }

    private func copy(_ s: String, of p: PeerInfo) {
        UIPasteboard.general.string = s
        copied = p
    }
}

/// A tailnet's name and how many of its devices are up.
private struct DeviceTile: View {
    var name: String
    var parts: [(color: Color, count: Int)]
    var total: Int
    var selected: Bool
    var action: () -> Void

    @ScaledMetric(relativeTo: .caption) private var width = 92.0

    var body: some View {
        let up = parts.reduce(0) { $0 + $1.count }
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(name).font(.caption.weight(selected ? .semibold : .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    Text("\(up)").font(.caption.weight(.semibold).monospacedDigit())
                }
                .foregroundStyle(selected ? Theme.fg : Theme.fg2)
                HStack(spacing: 0) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                        part.color.frame(width: width * Double(part.count) / Double(max(total, 1)))
                    }
                }
                .frame(width: width, height: 5, alignment: .leading)
                .clipShape(Capsule())
                .background(Color.primary.opacity(0.1), in: Capsule())
            }
            .frame(width: width)
            .padding(.horizontal, 11)
            .frame(minHeight: 48)
            .background(selected ? Theme.surface : Theme.pane, in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(selected ? 0.22 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name), \(up) of \(total) online")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A device. Tapping it does what `action` says: copy its name, or pick it.
struct PeerRow: View {
    @Environment(Store.self) private var store
    var p: PeerInfo
    var exit = false
    var copied = false
    /// Devices of several tailnets in one list need their full name.
    var full = false
    var action: () -> Void

    var body: some View {
        let ip = (p.ips ?? []).first, address = store.address(of: p)
        Button(action: action) {
            HStack(spacing: 10) {
                OSIcon(os: p.os).foregroundStyle(p.online ? Theme.fg : Theme.fg2)
                Text(full || address != p.alias ? address : p.name).font(.subheadline).foregroundStyle(p.online ? Theme.fg : Theme.fg2)
                if exit { Image(systemName: "globe").font(.caption2).foregroundStyle(Theme.fg2) }
                if let route = p.subnets.first {
                    let more = p.subnets.count - 1
                    Text(route + (more > 0 ? " +\(more)" : ""))
                        .font(.caption2.monospaced()).foregroundStyle(Theme.fg2)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                }
                Spacer(minLength: 6)
                if copied {
                    Label("Copied", systemImage: "checkmark").font(.caption.weight(.medium)).foregroundStyle(Theme.green)
                } else if !p.online {
                    Text(p.lastSeenText).font(.caption).foregroundStyle(Theme.fg2)
                } else {
                    Text(ip ?? "").font(.caption.monospaced()).foregroundStyle(Theme.fg2).layoutPriority(1)
                }
            }
            .lineLimit(1)
            .row(minHeight: 40)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(([address, p.os, p.online ? "online" : "offline", ip].compactMap { $0 } + p.subnets).joined(separator: ", "))
        .accessibilityIdentifier("peer-\(p.alias)")
    }
}

extension PeerInfo {
    /// The subnets it routes to, without the "via" part.
    var subnets: [String] {
        (routes ?? []).map { $0.components(separatedBy: " via ")[0] }
    }
}
