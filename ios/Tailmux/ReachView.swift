import SwiftUI

/// Asks the daemon where a destination goes, then fetches it through
/// tailmux to show the tailnet really carries it.
struct ReachView: View {
    @Environment(Store.self) private var store
    @State private var host: String
    @State private var resolved: ResolveResponse?
    @State private var fetched: FetchResult?
    @State private var busy = false

    init(initialHost: String = "") {
        _host = State(initialValue: initialHost)
    }

    var body: some View {
        Form {
            Section {
                TextField("web.home, 10.0.0.5, grafana.corp:3000", text: $host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit(go)
                    .accessibilityIdentifier("host")
                Button(action: go) {
                    HStack {
                        Text("Resolve and fetch")
                        if busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                .accessibilityIdentifier("go")
            } footer: {
                Text(store.mode == .phone
                     ? "tailmux sends the request through the tailnet that owns the destination, never around it, and shows the first 4 KB."
                     : "The request goes through the daemon's HTTP proxy, so it leaves through whichever tailnet owns the destination.")
            }

            if let r = resolved {
                Section("Route") {
                    if let e = r.error {
                        Text(e).foregroundStyle(.orange).accessibilityIdentifier("route-error")
                    } else if let t = r.target {
                        LabeledContent("Tailnet") {
                            HStack(spacing: 6) {
                                if let tn = t.tailnet { Circle().fill(store.color(for: tn)).frame(width: 8, height: 8) }
                                Text(t.tailnet ?? "direct (no tailnet)")
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("route-tailnet")
                        if let d = t.decision {
                            if let k = d.kind { LabeledContent("Matched by", value: k) }
                            if let p = d.peer { LabeledContent("Device", value: p) }
                        }
                        if let ips = t.ips, !ips.isEmpty { LabeledContent("Address", value: ips[0]) }
                    }
                }
            }

            if let f = fetched {
                Section("Response") {
                    if let e = f.error {
                        Label(e, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                            .accessibilityIdentifier("fetch-error")
                    }
                    if let s = f.status { LabeledContent("Status", value: "\(s) in \(f.millis) ms") }
                    if f.error == nil {
                        Text(f.body.isEmpty ? "(empty)" : f.body)
                            .font(.callout.monospaced())
                            .lineLimit(12)
                            .accessibilityIdentifier("fetch-body")
                    }
                }
            }
        }
        .navigationTitle("Reach")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func go() {
        let h = host.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { return }
        busy = true
        resolved = nil
        fetched = nil
        Task {
            let name = URL(string: h.contains("://") ? h : "http://" + h)?.host ?? h
            async let r = store.resolve(name)
            async let f = store.fetch(h)
            (resolved, fetched) = await (r, f)
            busy = false
        }
    }
}
