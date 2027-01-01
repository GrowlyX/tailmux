import SwiftUI

/// Asks the daemon where a destination goes, then fetches it through
/// tailmux to show the tailnet really carries it.
struct ReachView: View {
    @Environment(Store.self) private var store
    @State private var host: String
    @State private var resolved: ResolveResponse?
    @State private var fetched: FetchResult?
    /// The host being shown or fetched, and the fetch while it runs.
    @State private var asked: String?
    @State private var asking: Task<Void, Never>?
    @FocusState private var typing: Bool

    private let pushed: Bool

    init(initialHost: String = "", pushed: Bool = false) {
        _host = State(initialValue: initialHost)
        self.pushed = pushed
    }

    private var busy: Bool { asking != nil }
    private var blank: Bool { host.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        Page(title: "Reach", pushed: pushed) {
            HStack(spacing: 6) {
                TextField("web.home or 10.0.0.5:8080", text: $host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit(go)
                    .focused($typing)
                    .accessibilityIdentifier("host")
                    .field()
                Button(action: go) {
                    ZStack {
                        Text("Fetch").opacity(busy ? 0 : 1)
                        if busy { ProgressView().controlSize(.small).tint(Theme.bg) }
                    }
                }
                .buttonStyle(PillButtonStyle(prominent: true, size: .field))
                .disabled(blank || busy)
                .accessibilityIdentifier("go")
            }

            if busy || resolved != nil || fetched != nil {
                path
                answer
            } else {
                suggestions
            }
        }
        .onChange(of: host) { if host != asked { clear() } } // an answer is only for the host it was asked for
    }

    // MARK: what to reach

    /// Online devices that match what's typed, to tap instead of typing.
    @ViewBuilder private var suggestions: some View {
        let q = host.trimmingCharacters(in: .whitespaces).lowercased()
        let found = store.peers.filter { p in
            p.online && (q.isEmpty || p.alias.lowercased().contains(q) || p.fqdn.lowercased().contains(q) || (p.ips ?? []).contains { $0.hasPrefix(q) })
        }.prefix(12)
        if !found.isEmpty {
            LazyVStack(spacing: 0) {
                ForEach(found, id: \.self) { p in
                    PeerRow(p: p, full: true) {
                        host = store.address(of: p)
                        go()
                    }
                }
            }
            .padding(.vertical, 5)
            .background(Theme.pane, in: RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous))
        }
    }

    // MARK: what answered

    private var target: ResolveResponse.Target? { resolved?.target }
    private var failed: Bool { resolved?.error != nil || fetched?.error != nil }

    /// This iPhone, the tailnet it goes through, and what's at the end.
    private var path: some View {
        Pane {
            HStack(alignment: .top, spacing: 2) {
                StartStop()
                PathLine(state: target != nil ? .made : resolved?.error != nil ? .failed : .idle)
                PathStop(target.map { $0.tailnet ?? "Direct" } ?? " ", detail: target?.decision?.kind) {
                    if let tn = target?.tailnet {
                        Dot(color: store.color(for: tn), size: 20)
                    } else {
                        Image(systemName: target == nil ? "questionmark" : "arrow.right").font(.system(size: 18, weight: .medium))
                            .foregroundStyle(Theme.fg2)
                    }
                }
                .accessibilityIdentifier("route-tailnet")
                PathLine(state: fetched == nil ? .idle : failed ? .failed : .made)
                PathStop(end, detail: fetched.flatMap { f in f.status.map { "\($0) · \(f.millis) ms" } }) {
                    if busy {
                        ProgressView()
                    } else if let p = peer {
                        OSIcon(os: p.os, size: 23)
                    } else {
                        Image(systemName: "server.rack").font(.system(size: 20))
                    }
                }
            }
            .padding(.top, 8)
        }
    }

    private var peer: PeerInfo? {
        guard let tn = target?.tailnet, let name = target?.decision?.peer else { return nil }
        return store.peer(tn, name)
    }

    private var end: String { target?.decision?.peer ?? target?.host ?? host }

    @ViewBuilder private var answer: some View {
        if let e = resolved?.error {
            Pane { Card { Notice(text: e).accessibilityIdentifier("route-error") } }
        }
        if let f = fetched {
            if let e = f.error {
                if resolved?.error == nil {
                    Pane { Card { Notice(text: e, color: Theme.red).accessibilityIdentifier("fetch-error") } }
                }
            } else {
                Text(f.body.isEmpty ? "Empty" : f.body)
                    .font(.caption.monospaced())
                    .foregroundStyle(Color(white: 0.96))
                    .lineLimit(16)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("fetch-body")
                    .padding(14)
                    .background(Theme.console, in: RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous))
            }
        }
        if let ip = target?.ips?.first {
            Pane { Card { ValueRow("Address", ip, mono: true) } }
        }
    }

    private func clear() {
        asking?.cancel()
        asking = nil
        resolved = nil
        fetched = nil
    }

    private func go() {
        let h = host.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { return }
        typing = false
        clear()
        asked = host
        asking = Task {
            let name = URL(string: h.contains("://") ? h : "http://" + h)?.host ?? h
            async let f = store.fetch(h)
            let r = await store.resolve(name) // the route shows while the fetch runs
            if !Task.isCancelled { resolved = r }
            let answer = await f
            if Task.isCancelled { return }
            fetched = answer
            asking = nil
        }
    }
}
