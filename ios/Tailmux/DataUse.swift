import SwiftUI

/// What tailmux does with data, in the words of docs/privacy.md. Shown
/// before setup, and any time in Settings. App Store guideline 5.4 asks VPN
/// apps for this before first use.
enum DataUse {
    static let policy = URL(string: "https://github.com/GrowlyX/tailmux/blob/main/docs/privacy.md")!

    static let points: [(symbol: String, title: String, text: String)] = [
        ("person.crop.circle.badge.xmark", "Nothing comes to us",
         "tailmux has no account, analytics or ads. Its developers don't receive, sell or share any data."),
        ("server.rack", "Your login servers",
         "Each tailnet's server (Tailscale's, or your own) gets this device's name, model details, keys and IP addresses, to connect it to your other devices."),
        ("lock", "Your traffic",
         "The VPN carries traffic for your tailnets, encrypted between your devices. When two devices can't connect directly, a relay passes it on without being able to read it."),
        ("arrow.up.forward.circle", "Exit nodes and DNS",
         "With the VPN and an exit node on, all traffic leaves through that device. A tailnet can also answer all DNS lookups while the VPN is on. Everything else stays on your normal network."),
        ("doc.text", "Logs",
         "Tailscale's libraries can send technical logs to Tailscale. tailmux keeps that off unless you turn it on in Settings."),
    ]
}

struct DataUsePoints: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(DataUse.points, id: \.title) { p in
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: p.symbol).font(.title3).foregroundStyle(.tint).frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title).font(.headline)
                        Text(p.text).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Link("Privacy policy", destination: DataUse.policy)
                .font(.subheadline)
                .accessibilityIdentifier("privacy-policy")
        }
    }
}

/// Settings > Data use.
struct DataUseView: View {
    @Environment(Store.self) private var store
    @State private var logs = LogUploads.allowed

    var body: some View {
        Form {
            Section { DataUsePoints().padding(.vertical, 6) }
            if store.mode == .phone {
                Section {
                    Toggle("Send logs to Tailscale", isOn: $logs)
                        .onChange(of: logs) { _, on in
                            LogUploads.allowed = on
                            guard !on else { return }
                            LogUploads.apply()
                            // The VPN is a process of its own.
                            if PhoneTransport.session != nil {
                                Task { _ = try? await PhoneTransport.request("POST", "logs/off") }
                            }
                        }
                        .accessibilityIdentifier("log-uploads")
                } footer: {
                    Text("Sends connection logs of every tailnet on this iPhone to Tailscale, including those with their own login server. Only turn it on for a tailnet that requires logging. Turning it off works right away. Turning it on takes effect the next time the VPN starts. If tailmux runs without the VPN, close it in the app switcher and open it again.")
                }
            }
        }
        .navigationTitle("Data use")
        .navigationBarTitleDisplayMode(.inline)
    }
}
