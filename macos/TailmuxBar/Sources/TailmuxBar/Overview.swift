import SwiftUI

struct OverviewPage: View {
    @ObservedObject var store: Store
    @ObservedObject var manager: Manager

    var body: some View {
        GeometryReader { size in
            ScrollView {
                VStack(spacing: Dashboard.gap) {
                    PageHeader(title: "Overview", subtitle: subtitle) {
                        Button { manager.page = .exitNode } label: {
                            HStack(spacing: 6) {
                                if let exit = store.exitNode, !exit.active {
                                    Label("Exit node blocked", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                                } else {
                                    Label(store.exitNode?.place ?? "No exit node", systemImage: "globe")
                                }
                                Image(systemName: "chevron.right").font(.caption2)
                            }.lineLimit(1)
                        }
                        .buttonStyle(CapsuleButton())
                        Button { manager.showAdd = true } label: { Label("Add tailnet", systemImage: "plus") }
                            .buttonStyle(CapsuleButton(prominent: true))
                    }
                    if let u = store.status?.update, u.available || u.state == "installing" || u.state == "failed" {
                        UpdateBanner(info: u, store: store)
                    }
                    HStack(spacing: Dashboard.gap) {
                        throughput
                        VStack(spacing: Dashboard.gap) {
                            HStack(spacing: Dashboard.gap) {
                                Meter(label: "Tailnets online", count: store.runningCount, total: store.tailnets.count,
                                      color: Dashboard.green) { manager.page = .tailnets }
                                Meter(label: "Devices online", count: manager.peers.filter(\.online).count,
                                      total: manager.peers.count, color: Dashboard.blue) { manager.page = .devices }
                            }
                            HStack(spacing: Dashboard.gap) {
                                RateTile(store: store, download: true)
                                RateTile(store: store, download: false)
                            }
                        }
                        .frame(width: size.size.width * 0.39)
                    }
                    .frame(height: 229)
                    HStack(alignment: .top, spacing: Dashboard.gap) {
                        networks
                        activity.frame(width: size.size.width * 0.46)
                    }
                    .frame(minHeight: 250)
                    .frame(maxHeight: .infinity)
                }
                .frame(minHeight: size.size.height, alignment: .top)
            }
        }
    }

    private var subtitle: String {
        guard let tun = store.status?.tun else { return "Proxy mode · SOCKS5 and HTTP" }
        return "TUN on \(tun.interface) · All apps"
    }

    private var throughput: some View {
        let enabled = store.tailnets.filter(\.enabled)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Throughput").font(.system(size: 14, weight: .semibold))
                Spacer()
                Circle().fill(Dashboard.green).frame(width: 7, height: 7)
                Text("Live · 2 min").font(.caption).foregroundStyle(Dashboard.muted)
            }
            ThroughputChart(store: store, height: 150, embedded: true)
            HStack(spacing: 12) {
                ForEach(enabled.prefix(4)) { t in
                    HStack(spacing: 5) {
                        Capsule().fill(Palette.color(store.tailnets.firstIndex { $0.name == t.name } ?? 0))
                            .frame(width: 10, height: 3)
                        Text(t.name).lineLimit(1).help(t.name)
                    }
                }
                if enabled.count > 4 {
                    Text("+\(enabled.count - 4)").help(enabled.dropFirst(4).map(\.name).joined(separator: ", "))
                }
                if enabled.isEmpty { Text("No enabled tailnets") }
            }
            .font(.system(size: 11)).foregroundStyle(Dashboard.muted)
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity).pane()
    }

    private var networks: some View {
        VStack(spacing: Dashboard.gap) {
            sectionHeader("Tailnets", link: "Manage", page: .tailnets)
            ForEach(Array(store.tailnets.enumerated()), id: \.element.id) { i, t in
                TailnetRow(tailnet: t, color: Palette.color(i), store: store)
                    .padding(3).pane(Dashboard.surface, radius: 9)
            }
            if store.tailnets.isEmpty {
                Text("Add your first tailnet to connect this device.")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 30)
            }
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).pane()
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Recent activity", link: "All logs", page: .logs)
            ForEach(Array(manager.logs.suffix(8).enumerated()), id: \.offset) { _, line in
                LogLine(line: line).lineLimit(1).help(line)
            }
            if manager.logs.isEmpty { Text("Waiting for service activity…").font(.callout).opacity(0.7) }
        }
        .foregroundStyle(.white)
        .padding(14).frame(maxHeight: .infinity, alignment: .top).pane(Dashboard.console)
    }

    private func sectionHeader(_ title: String, link: String, page: Page) -> some View {
        HStack {
            if page == .logs { Image(systemName: "terminal").foregroundStyle(.mint) }
            Text(title).font(.system(size: 14, weight: .semibold))
            Spacer()
            Button { manager.page = page } label: {
                HStack(spacing: 4) { Text(link); Image(systemName: "chevron.right").font(.caption2) }
            }
            .buttonStyle(.plain).font(.system(size: 11)).opacity(0.75)
        }.padding(.bottom, 5)
    }
}

private struct Meter: View {
    var label: String
    var count: Int
    var total: Int
    var color: Color
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(Dashboard.muted)
                ZStack {
                    let arc = Circle().trim(from: 0, to: 0.83)
                    arc.stroke(Color.primary.opacity(0.07), lineWidth: 5)
                        .rotationEffect(.degrees(120)).frame(width: 65, height: 65)
                    Circle().trim(from: 0, to: 0.83 * CGFloat(count) / CGFloat(max(total, 1)))
                        .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(120)).frame(width: 65, height: 65)
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(count)").font(.system(size: 18, weight: .semibold)).foregroundStyle(color)
                        Text("/ \(total)").font(.system(size: 12)).foregroundStyle(Dashboard.muted)
                    }
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65).padding(2).background(Dashboard.pane)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 11).frame(maxWidth: .infinity, maxHeight: .infinity)
            .pane().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct RateTile: View {
    @ObservedObject var store: Store
    var download: Bool

    private var samples: [Double] {
        var values = Array(repeating: 0.0, count: 40)
        for t in store.tailnets {
            guard let stats = store.stats[t.name], let data = download ? stats.rx : stats.tx else { continue }
            for (i, value) in data.suffix(40).reversed().enumerated() { values[39 - i] += value }
        }
        return values
    }

    var body: some View {
        let color = download ? Dashboard.blue : Dashboard.green
        let values = samples
        VStack(spacing: 0) {
            Label(download ? "Download" : "Upload", systemImage: download ? "arrow.down" : "arrow.up")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Dashboard.muted)
                .frame(maxWidth: .infinity, alignment: .leading).padding([.top, .leading], 11)
            Text(formatRate(download ? store.totalRate.rx : store.totalRate.tx))
                .font(.system(size: 20, weight: .semibold).monospacedDigit()).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.7).frame(maxHeight: .infinity)
            GeometryReader { geo in
                let maxRate = max(values.max() ?? 0, 1)
                Path { path in
                    path.move(to: CGPoint(x: 0, y: geo.size.height))
                    for (i, v) in values.enumerated() {
                        let x = geo.size.width * CGFloat(i) / CGFloat(values.count - 1)
                        path.addLine(to: CGPoint(x: x, y: geo.size.height * (0.95 - 0.9 * CGFloat(v / maxRate))))
                    }
                    path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                }
                .fill(LinearGradient(colors: [color.opacity(0.3), color.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                Sparkline(values: values, color: color)
            }
            .frame(height: 32)
        }
        .background(Dashboard.pane).clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

struct LogLine: View {
    var line: String

    var body: some View {
        let timestamp = line.prefix(9)
        let hasTime = timestamp.count == 9 && timestamp.last == " " && timestamp.filter { $0 == ":" }.count == 2
        let warning = ["fail", "error", "warn"].contains { line.localizedCaseInsensitiveContains($0) }
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if hasTime { Text(timestamp).foregroundStyle(.white.opacity(0.65)) }
            Text(hasTime ? String(line.dropFirst(9)) : line).foregroundStyle(warning ? Color.orange : .white)
        }
        .font(.system(size: 11, design: .monospaced)).padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
