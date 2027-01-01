import SwiftUI

/// Sends any request, and shows the answer.
struct AdminRaw: View {
    @Environment(Admin.self) private var admin
    @State private var method = "GET"
    @State private var path = ""
    @State private var content = ""
    @State private var answer: (status: Int, text: String)?
    @State private var busy = false
    @State private var asking = false
    @State private var error: String?

    private var common: [String] {
        switch admin.api.server {
        case .tailscale: ["devices?fields=all", "users", "keys?all=true", "settings", "acl", "dns/configuration", "services", "webhooks", "contacts"].map { "/api/v2/tailnet/-/" + $0 }
        case .headscale: ["/api/v2/tailnet/-/devices", "/api/v2/tailnet/-/acl"] + ["users", "auth-keys", "api-keys", "oauth-clients", "health", "config"].map { "/api/headscale/v0/" + $0 }
        case .headscaleV1: ["node", "user", "preauthkey", "apikey", "policy", "health"].map { "/api/v1/" + $0 }
        }
    }

    private var sendsBody: Bool { method != "GET" && method != "DELETE" }
    private var clean: String { path.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        AdminPage("API") {
            Pane {
                Card {
                    MenuRow(title: "Method", options: ["GET", "POST", "PUT", "PATCH", "DELETE"], name: { $0 }, selection: $method)
                    Hairline()
                    FormText("Path", prompt: common[0], keyboard: .URL, text: $path)
                    Hairline()
                    Menu {
                        ForEach(common, id: \.self) { p in Button(p) { path = p } }
                    } label: {
                        HStack { Text("Common paths").font(.subheadline).foregroundStyle(Theme.fg); Spacer(); Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Theme.fg2.opacity(0.7)) }.row()
                    }
                    .buttonStyle(.plain)
                    if admin.api.isTailscale {
                        Hairline()
                        Link(destination: URL(string: "https://tailscale.com/api")!) {
                            HStack { Text("All of them").font(.subheadline).foregroundStyle(Theme.fg); Spacer(); Image(systemName: "arrow.up.right").font(.caption2.weight(.semibold)).foregroundStyle(Theme.fg2) }.row()
                        }
                    }
                }
            }
            if sendsBody {
                Pane("Body") { editor($content, height: 180) }
            }
            Button { if method == "GET" { send() } else { asking = true } } label: { if busy { ProgressView().tint(Theme.bg) } else { Text("Send") } }
                .buttonStyle(PillButtonStyle(prominent: true, size: .wide))
                .disabled(busy || clean.isEmpty)
                .accessibilityIdentifier("raw-send")
            if let error { Pane { Card { Notice(text: error, color: Theme.red) } } }
            if let answer {
                Pane("Answer \(answer.status)", dot: (200..<300).contains(answer.status) ? Theme.green : Theme.red) {
                    if answer.text.isEmpty { EmptyNote("Empty") } else {
                        editor(.constant(answer.text), height: 360, editable: false)
                        HStack(spacing: 6) {
                            Button("Copy") { UIPasteboard.general.copySecret(answer.text) }.buttonStyle(PillButtonStyle())
                            Button("Edit as body") {
                                content = answer.text
                                if !sendsBody { method = clean.hasSuffix("settings") ? "PATCH" : clean.hasSuffix("v1/policy") ? "PUT" : "POST" }
                            }
                            .buttonStyle(PillButtonStyle())
                        }
                        .padding(4)
                    }
                }
            }
        }
        .confirmationDialog("Send this \(method)?", isPresented: $asking, titleVisibility: .visible) {
            Button("Send", role: .destructive, action: send)
        } message: {
            Text("\(clean)\nIt changes the tailnet right away.")
        }
    }

    private func editor(_ text: Binding<String>, height: CGFloat, editable: Bool = true) -> some View {
        CodeEditor(text: text, editable: editable, numbers: false)
            .frame(height: height)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
    }

    private func send() {
        busy = true
        error = nil
        Task {
            do { answer = try await admin.api.raw(method, clean, body: sendsBody ? content : "") } catch {
                answer = nil
                self.error = Admin.explain(error, admin.api)
            }
            busy = false
            if method != "GET" { admin.reload() }
        }
    }
}
