import SwiftUI

/// What tailmux does with data, in the words of docs/privacy.md. Shown
/// before setup, and any time in Settings. App Store guideline 5.4 asks VPN
/// apps for this before first use.
enum DataUse {
    static let policy = URL(string: "https://github.com/GrowlyX/tailmux/blob/main/docs/privacy.md")!

    static let points: [(symbol: String, title: String, text: String)] = [
        ("person.crop.circle.badge.xmark", "Nothing comes to us",
         "Tailmux has no account, analytics or ads. Its developers don't receive, sell or share any data."),
        ("server.rack", "Your login servers",
         "Each tailnet's server (Tailscale's, or your own) gets this device's name, model details, keys and IP addresses, to connect it to your other devices."),
        ("lock", "Your traffic",
         "The VPN carries traffic for your tailnets, encrypted between your devices. When two devices can't connect directly, a relay passes it on without being able to read it."),
        ("arrow.up.forward.circle", "Exit nodes and DNS",
         "With the VPN and an exit node on, all traffic leaves through that device. A tailnet can also answer all DNS lookups while the VPN is on. Everything else stays on your normal network."),
        ("key", "Managing a tailnet",
         "If you add a key for a server's API, it stays in this iPhone's Keychain and is sent only to that server. What you see and change there goes through its API."),
        ("doc.text", "Logs",
         "Tailscale's libraries can send technical logs to Tailscale. Tailmux keeps that off unless you turn it on in Settings."),
    ]
}

struct DataUsePoints: View {
    var body: some View {
        Pane {
            Card {
                ForEach(DataUse.points, id: \.title) { p in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: p.symbol).font(.subheadline).foregroundStyle(Theme.fg).frame(width: 24, height: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.fg)
                            Text(p.text).font(.footnote).foregroundStyle(Theme.fg2)
                        }
                    }
                    .padding(.vertical, 4)
                    .row()
                    .accessibilityElement(children: .combine)
                    Hairline()
                }
                Link(destination: DataUse.policy) {
                    HStack {
                        Text("Privacy policy").font(.subheadline).foregroundStyle(Theme.fg)
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.caption2.weight(.semibold)).foregroundStyle(Theme.fg2)
                    }
                    .row()
                }
                .accessibilityIdentifier("privacy-policy")
            }
        }
    }
}

/// Settings > Data use.
struct DataUseView: View {
    @Environment(Store.self) private var store
    @State private var logs = LogUploads.allowed

    var body: some View {
        Page(title: "Data use", pushed: true) {
            DataUsePoints()
            if store.mode == .phone {
                Pane("Logs") {
                    Card {
                        Toggle(isOn: $logs) { SettingLabel("Send logs to Tailscale", "Only for a tailnet that requires logging.") }
                            .toggleStyle(PillSwitchStyle())
                            .onChange(of: logs) { _, on in LogUploads.allow(on) }
                            .accessibilityIdentifier("log-uploads")
                            .row()
                    }
                    Text("Sends connection logs of every tailnet on this iPhone to Tailscale, including those with their own login server. Turning it off works right away. Turning it on takes effect the next time the VPN starts. If Tailmux runs without the VPN, close it in the app switcher and open it again.")
                        .font(.caption).foregroundStyle(Theme.fg2).padding(.horizontal, 9).padding(.bottom, 4)
                }
            }
        }
    }
}
