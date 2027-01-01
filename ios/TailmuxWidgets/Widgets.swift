import AppIntents
import SwiftUI
import WidgetKit

@main
struct TailmuxWidgets: WidgetBundle {
    var body: some Widget {
        VPNWidget()
        if #available(iOS 18.0, *) { VPNControl() }
    }
}

@available(iOS 18.0, *)
struct VPNControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Kind.control, provider: Provider()) { on in
            ControlWidgetToggle("Tailmux", isOn: on, action: SetVPNControl()) { on in
                Label(on ? "On" : "Off", systemImage: on ? "circle.grid.3x3.fill" : "circle.grid.3x3")
            }
        }
        .displayName("Tailmux")
        .description("Turns the Tailmux VPN on or off.")
    }

    struct Provider: ControlValueProvider {
        let previewValue = true
        func currentValue() async throws -> Bool { await VPNSwitch.isOn() }
    }
}

struct VPNEntry: TimelineEntry {
    var date = Date()
    var installed = true
    var on = true
    var tailnets = ["work", "home"]
}

struct VPNTimeline: TimelineProvider {
    func placeholder(in context: Context) -> VPNEntry { VPNEntry() }

    func getSnapshot(in context: Context, completion: @escaping (VPNEntry) -> Void) {
        if context.isPreview { return completion(VPNEntry()) }
        load(completion)
    }

    /// One entry: the app, the tunnel and the switch reload it on changes.
    func getTimeline(in context: Context, completion: @escaping (Timeline<VPNEntry>) -> Void) {
        load { completion(Timeline(entries: [$0], policy: .after(.now.addingTimeInterval(1800)))) }
    }

    private func load(_ done: @escaping (VPNEntry) -> Void) {
        Task {
            let m = try? await VPNSwitch.manager()
            done(VPNEntry(installed: m != nil, on: VPNSwitch.isOn(m?.connection.status), tailnets: PhoneConfig.tailnetNames))
        }
    }
}

struct VPNWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Kind.widget, provider: VPNTimeline()) { VPNWidgetView(entry: $0) }
            .configurationDisplayName("Tailmux")
            .description("Shows whether the VPN is on, and switches it.")
            .supportedFamilies([.systemSmall])
    }
}

struct VPNWidgetView: View {
    var entry: VPNEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Tailmux").font(.headline)
            // The tailnets it joins. Whether each one is connected is only
            // known inside the tunnel.
            ForEach(Array(entry.tailnets.prefix(3).enumerated()), id: \.offset) { i, name in
                HStack(spacing: 6) {
                    Circle().fill(entry.on ? tailnetColors[i % tailnetColors.count] : Color.secondary.opacity(0.4)).frame(width: 7, height: 7)
                    Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if entry.tailnets.count > 3 {
                Text("and \(entry.tailnets.count - 3) more").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if entry.installed {
                Toggle(isOn: entry.on, intent: SwitchVPN(on: !entry.on)) {
                    Text(entry.on ? "On" : "Off").frame(maxWidth: .infinity)
                }
                .toggleStyle(.button)
                .tint(.accentColor)
            } else {
                Text("Open Tailmux to set it up").font(.caption)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(.background, for: .widget)
    }
}
