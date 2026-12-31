import SwiftUI

/// Devices by tailnet. The tiles show how much of each is up and narrow the
/// list; offline devices fold away under each tailnet.
struct DevicesPage: View {
    @ObservedObject var store: Store
    @ObservedObject var manager: Manager

    private struct Group: Identifiable {
        var id: String { name }
        var name: String
        var color: Color
        var online: [PeerInfo]
        var offline: [PeerInfo]
        var total: Int { online.count + offline.count }
    }

    private var searching: Bool { !manager.query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The tailnets that have some of peers, and the one to keep anyway.
    private func groups(_ peers: [PeerInfo], keep: String? = nil) -> [Group] {
        let byTailnet = Dictionary(grouping: peers, by: \.tailnet)
        return store.tailnets.enumerated().compactMap { i, t in
            guard let peers = byTailnet[t.name] ?? (t.name == keep ? [] : nil) else { return nil }
            return Group(name: t.name, color: Palette.color(i),
                         online: peers.filter(\.online).sorted { $0.name < $1.name },
                         offline: peers.filter { !$0.online }.sorted { ($1.lastSeen ?? 0, $0.name) < ($0.lastSeen ?? 0, $1.name) })
        }
    }

    var body: some View {
        // A tailnet that was removed can't keep the list empty.
        let only = store.tailnets.contains { $0.name == manager.deviceTailnet } ? manager.deviceTailnet : nil
        let all = groups(manager.peers, keep: only)
        let shown = groups(searching ? manager.filteredPeers : manager.peers).filter { only == nil || $0.name == only }
        VStack(spacing: Dashboard.gap) {
            PageHeader(title: "Devices", subtitle: "\(manager.peers.filter(\.online).count) of \(manager.peers.count) online") {
                FilterField(prompt: "Search names and IPs", query: $manager.query).frame(width: 225)
            }
            if all.count > 1 {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: all.count > 4 ? 118 : 135), spacing: Dashboard.gap)], spacing: Dashboard.gap) {
                    DeviceTile(name: "All", parts: all.map { ($0.color, $0.online.count) }, total: manager.peers.count,
                               selected: only == nil) { manager.deviceTailnet = nil }
                    ForEach(all) { g in
                        DeviceTile(name: g.name, parts: [(g.color, g.online.count)], total: g.total, selected: only == g.name) {
                            manager.deviceTailnet = only == g.name ? nil : g.name
                        }
                    }
                }
            }
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(shown) { g in
                        Section {
                            ForEach(g.online) { DeviceRow(peer: $0, exit: exits.contains($0.id), manager: manager) }
                            if !g.offline.isEmpty {
                                let open = searching || manager.offlineShown.contains(g.name)
                                if !searching { offlineToggle(g, open: open) }
                                if open { ForEach(g.offline) { DeviceRow(peer: $0, exit: exits.contains($0.id), manager: manager) } }
                            }
                        } header: {
                            if only == nil && all.count > 1 { header(g) }
                        }
                    }
                }
                .padding(.vertical, 6)
                if shown.isEmpty {
                    Text(searching ? "No matching devices" : "No devices yet")
                        .foregroundStyle(.secondary).padding(40)
                }
            }
            .pane().clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var exits: Set<String> { Set(store.exitNodes.map { $0.tailnet + "/" + $0.name }) }

    private func header(_ g: Group) -> some View {
        HStack(spacing: 8) {
            Circle().fill(g.color).frame(width: 8, height: 8)
            Text(g.name).font(.system(size: 12, weight: .semibold))
            Spacer()
        }
        .padding(.horizontal, 19).frame(height: 32).background(Dashboard.pane)
    }

    private func offlineToggle(_ g: Group, open: Bool) -> some View {
        Button {
            if open { manager.offlineShown.remove(g.name) } else { manager.offlineShown.insert(g.name) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 18)
                Text("\(g.offline.count) offline").font(.system(size: 12))
                Spacer()
            }
            .foregroundStyle(Dashboard.muted)
            .padding(.horizontal, 14).frame(height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A tailnet's name and how many of its devices are up.
private struct DeviceTile: View {
    var name: String
    var parts: [(color: Color, count: Int)]
    var total: Int
    var selected: Bool
    var action: () -> Void
    @StateObject private var hover = Flag()

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(name).font(.system(size: 12, weight: selected ? .semibold : .medium)).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    Text("\(parts.reduce(0) { $0 + $1.count })").font(.system(size: 12, weight: .semibold).monospacedDigit())
                }
                .foregroundStyle(selected ? Dashboard.ink : Dashboard.muted)
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                            part.color.frame(width: geo.size.width * CGFloat(part.count) / CGFloat(max(total, 1)))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 5).background(Capsule().fill(Color.primary.opacity(0.1)))
            }
            .padding(.horizontal, 12).frame(height: 50)
            .pane(selected ? Dashboard.surface : Dashboard.pane, radius: 11)
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.primary.opacity(selected ? 0.22 : hover.on ? 0.1 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover.on = $0 }
        .help("\(name): \(parts.reduce(0) { $0 + $1.count }) of \(total) online")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct DeviceRow: View {
    var peer: PeerInfo
    var exit: Bool
    @ObservedObject var manager: Manager
    @StateObject private var hover = Flag()

    var body: some View {
        let copied = manager.copied == peer.alias
        HStack(spacing: 10) {
            OSIcon(os: peer.os).foregroundStyle(peer.online ? Dashboard.ink : Dashboard.muted)
            Text(peer.name).font(.system(size: 13)).lineLimit(1)
                .foregroundStyle(peer.online ? Dashboard.ink : Dashboard.muted)
            if exit { Image(systemName: "globe").font(.system(size: 11)).foregroundStyle(Dashboard.muted).help("Exit node") }
            if let route = peer.routes?.first {
                let more = (peer.routes?.count ?? 1) - 1
                Text(more > 0 ? "\(route)  +\(more)" : route)
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Dashboard.muted).lineLimit(1)
                    .padding(.horizontal, 6).frame(height: 18).pane(Color.primary.opacity(0.07), radius: 5)
                    .fixedSize().help("Routes " + (peer.routes ?? []).joined(separator: ", "))
            }
            Spacer(minLength: 8)
            if !peer.online { Text(peer.lastSeenText).font(.system(size: 12)).foregroundStyle(Dashboard.muted).fixedSize() }
            if let ip = peer.ips?.first {
                IPButton(ip: ip, manager: manager).frame(width: 124, alignment: .trailing)
            }
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11, weight: copied ? .semibold : .regular))
                .foregroundStyle(copied ? Dashboard.green : hover.on ? Dashboard.ink : Dashboard.muted)
                .frame(width: 18)
        }
        .padding(.horizontal, 8).frame(height: 34)
        .pane(Color.primary.opacity(hover.on ? 0.05 : 0), radius: 8)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onHover { hover.on = $0 }
        .onTapGesture { manager.copy(peer.alias) }
        .help("Copy \(peer.alias)")
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Copy name") { manager.copy(peer.alias) }
        .contextMenu {
            Button("Copy \(peer.alias)") { manager.copy(peer.alias) }
            ForEach(peer.ips ?? [], id: \.self) { ip in Button("Copy \(ip)") { manager.copy(ip) } }
            Button("Copy \(peer.fqdn)") { manager.copy(peer.fqdn) }
        }
    }
}

private struct IPButton: View {
    var ip: String
    @ObservedObject var manager: Manager
    @StateObject private var hover = Flag()

    var body: some View {
        let copied = manager.copied == ip
        Button { manager.copy(ip) } label: {
            Text(copied ? "Copied" : ip).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                .foregroundStyle(copied ? Dashboard.green : hover.on ? Dashboard.ink : Dashboard.muted)
                .padding(.horizontal, 6).frame(height: 22)
                .pane(Color.primary.opacity(hover.on ? 0.08 : 0), radius: 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover.on = $0 }.help("Copy \(ip)")
    }
}
