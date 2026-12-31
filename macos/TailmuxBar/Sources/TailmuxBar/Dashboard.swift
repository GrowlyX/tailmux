import SwiftUI

/// Shared surfaces for the main window. The menu bar panel uses system materials.
enum Dashboard {
    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    static let canvas = adaptive(0xffffff, 0x0c0c0e)
    static let pane = adaptive(0xf2f3f2, 0x171719)
    static let surface = adaptive(0xffffff, 0x232326)
    static let ink = adaptive(0x191d1b, 0xf2f2f3)
    static let muted = adaptive(0x606762, 0xb0b1b6)
    static let green = adaptive(0x128451, 0x45d593)
    static let blue = adaptive(0x206bc8, 0x73b3ff)
    static let console = Color(red: 0.051, green: 0.055, blue: 0.063)
    static let gap: CGFloat = 7
}

extension View {
    func pane(_ fill: Color = Dashboard.pane, radius: CGFloat = 14) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
    }
}

struct CapsuleButton: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(prominent ? Dashboard.canvas : Dashboard.ink)
            .padding(.horizontal, 13).frame(height: 30)
            .background(Capsule().fill(prominent ? Dashboard.ink : Color.primary.opacity(0.06)))
            .contentShape(Capsule())
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}

struct DashboardToolbar: View {
    /// The row height when the window has no title bar, as in snapshots.
    static let minHeight: CGFloat = 48

    @ObservedObject var store: Store
    @ObservedObject var manager: Manager
    var height: CGFloat = Self.minHeight
    @StateObject private var search = Flag()
    @StateObject private var refreshing = Flag()

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: DotsIcon.image(lit: store.runningCount, reachable: store.status != nil, size: 21))
                .renderingMode(.template)
            Wordmark(size: 20)
            Spacer()
            Circle().fill(store.status == nil ? Color.orange : Dashboard.green).frame(width: 7, height: 7)
            Text(store.status != nil ? "Service running" : store.offline == nil ? "Connecting…" : "Service offline")
                .foregroundStyle(Dashboard.muted)
            Button {
                refreshing.on = true
                Task {
                    await store.refresh()
                    await manager.load(resetForm: false)
                    refreshing.on = false
                }
            } label: {
                Image(systemName: "arrow.clockwise").frame(width: 32, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(refreshing.on).help("Refresh")
            .keyboardShortcut("r")
        }
        .padding(.leading, 92) // space for the window controls
        .padding(.trailing, 12)
        .frame(height: height)
        .overlay {
            Button { search.on = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    Text("Jump to a page or device…")
                    Spacer()
                    Text("⌘K").font(.system(size: 11)).padding(3).pane(Color.primary.opacity(0.05), radius: 5)
                }
                .foregroundStyle(Dashboard.muted)
                .padding(.horizontal, 12).frame(width: 320, height: 30)
                .background(Capsule().fill(Dashboard.pane))
                .contentShape(Capsule())
            }
            .disabled(store.status == nil).buttonStyle(.plain).keyboardShortcut("k")
        }
        .font(.system(size: 12))
        .sheet(isPresented: $search.on) { JumpSheet(manager: manager) }
    }
}

private struct JumpSheet: View {
    @ObservedObject var manager: Manager
    @Environment(\.dismiss) private var dismiss
    @StateObject private var search = Search()

    final class Search: ObservableObject {
        @Published var query = ""
        @Published var selected = 0
    }

    struct Result: Identifiable {
        var page: Page
        var peer: PeerInfo?
        var id: String { peer?.id ?? page.rawValue }
    }

    private var matches: [Result] {
        let q = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var results = Page.allCases.filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) }
            .map { Result(page: $0) }
        if !q.isEmpty {
            for p in manager.peers {
                if ([p.alias, p.fqdn] + (p.ips ?? [])).contains(where: { $0.localizedCaseInsensitiveContains(q) }) {
                    results.append(Result(page: .devices, peer: p))
                }
                if results.count >= 8 { break }
            }
        }
        return results
    }

    func choose(_ result: Result) {
        if result.page == .devices {
            manager.query = result.peer?.alias ?? ""
            manager.deviceTailnet = nil
        }
        manager.page = result.page
        dismiss()
    }

    var body: some View {
        let results = matches
        VStack(spacing: 2) {
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("Find a page, device or IP address", text: $search.query)
                    .textFieldStyle(.plain).font(.system(size: 15))
                    .onChange(of: search.query) { _ in search.selected = 0 }
                    .onSubmit {
                        if let result = results.dropFirst(search.selected).first ?? results.first { choose(result) }
                    }
                Button("Esc") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                Button { choose(result) } label: {
                    HStack {
                        Image(systemName: result.page.icon).frame(width: 20)
                        Text(result.peer?.alias ?? result.page.title).lineLimit(1)
                        Spacer()
                        Text(result.peer?.ips?.first ?? result.peer?.tailnet ?? "Page")
                            .foregroundStyle(.secondary).font(.caption)
                    }
                    .padding(10)
                    .pane(index == search.selected ? Dashboard.pane : .clear, radius: 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if results.isEmpty { Text("No matching pages or devices").foregroundStyle(.secondary).padding(24) }
        }
        .onMoveCommand { direction in
            guard !results.isEmpty, direction == .up || direction == .down else { return }
            search.selected = (search.selected + (direction == .down ? 1 : -1) + results.count) % results.count
        }
        .padding(7).frame(width: 470).background(Dashboard.surface)
    }
}

struct FilterField: View {
    var prompt: String
    @Binding var query: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(Dashboard.muted)
            TextField(prompt, text: $query).textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Clear search")
            }
        }
        .font(.system(size: 12)).padding(.horizontal, 12).frame(height: 30)
        .background(Capsule().fill(Dashboard.surface))
    }
}
