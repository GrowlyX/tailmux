import SwiftUI

struct DevicesView: View {
    @Environment(Store.self) private var store
    @State private var query = ""

    var body: some View {
        let q = query.lowercased()
        let shown = q.isEmpty ? store.peers : store.peers.filter {
            [$0.name, $0.alias, $0.fqdn, $0.tailnet].contains { $0.lowercased().contains(q) }
                || ($0.ips ?? []).contains { $0.hasPrefix(q) }
                || $0.os?.lowercased().hasPrefix(q) == true
        }
        Group {
            if store.status == nil && store.offline != nil {
                OfflineView()
            } else {
                List {
                    ForEach(store.tailnets.map(\.name).filter { tn in shown.contains { $0.tailnet == tn } }, id: \.self) { tn in
                        Section {
                            ForEach(shown.filter { $0.tailnet == tn }) { p in
                                NavigationLink { ReachView(initialHost: p.alias) } label: { PeerRow(p: p) }
                            }
                        } header: {
                            HStack {
                                Circle().fill(store.color(for: tn)).frame(width: 8, height: 8)
                                Text(tn)
                            }
                        }
                    }
                }
                .overlay {
                    if shown.isEmpty {
                        ContentUnavailableView.search(text: query)
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Name, IP or system")
        .navigationTitle("Devices")
        .refreshable { await store.refreshSlow() }
        .toolbar {
            if store.mode == .phone {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { FilesView() } label: { Label("Files", systemImage: "tray.full") }
                        .accessibilityIdentifier("files")
                }
            }
        }
    }
}

struct PeerRow: View {
    var p: PeerInfo

    /// What it runs and, when it's offline, when it was last online.
    private var details: String {
        [p.os, p.online ? nil : p.lastSeenText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(p.online ? Color.green : Color.secondary.opacity(0.4)).frame(width: 7, height: 7)
                Text(p.alias).font(.body.weight(.medium))
                Spacer()
                Text(details).font(.caption).foregroundStyle(.secondary)
            }
            Text((p.ips ?? []).first ?? p.fqdn).font(.caption.monospaced()).foregroundStyle(.secondary)
            if let r = p.routes, !r.isEmpty {
                Text("routes " + r.joined(separator: ", ")).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("peer-\(p.alias)")
    }
}
