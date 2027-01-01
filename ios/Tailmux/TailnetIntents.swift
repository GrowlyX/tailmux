import AppIntents
import NetworkExtension

// Only in the app. With the app closed, iOS runs an intent that the widget
// extension has too in there, where it can't find TailmuxShortcuts and fails.

struct SetVPN: AppIntent {
    static let title: LocalizedStringResource = "Turn Tailmux On or Off"
    static let description = IntentDescription("Turns the Tailmux VPN on or off.")
    static var parameterSummary: some ParameterSummary { Summary("Turn Tailmux \(\.$on)") }

    @Parameter(title: "On", default: true, displayName: .init(true: "on", false: "off"))
    var on: Bool

    init() {}
    init(on: Bool) { self.on = on }

    func perform() async throws -> some IntentResult {
        defer { Kind.reload() }
        try await VPNSwitch.set(on)
        return .result()
    }
}

struct IsVPNOn: AppIntent {
    static let title: LocalizedStringResource = "Is Tailmux On?"
    static let description = IntentDescription("Tells whether the Tailmux VPN is on.")

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let on = await VPNSwitch.isOn()
        return .result(value: on, dialog: on ? "Tailmux is on." : "Tailmux is off.")
    }
}

struct TailnetEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Tailnet"
    static let defaultQuery = TailnetQuery()

    var id: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }
}

struct TailnetQuery: EnumerableEntityQuery {
    func allEntities() async throws -> [TailnetEntity] { PhoneConfig.tailnetNames.map(TailnetEntity.init) }

    func entities(for ids: [String]) async throws -> [TailnetEntity] {
        try await allEntities().filter { ids.contains($0.id) }
    }
}

/// Only in the app: it is the one that can send messages to its tunnel.
struct SetTailnet: AppIntent {
    static let title: LocalizedStringResource = "Turn a Tailnet On or Off"
    static let description = IntentDescription("Turns one tailnet on or off while the Tailmux VPN is on.")
    static var parameterSummary: some ParameterSummary { Summary("Turn \(\.$tailnet) \(\.$on)") }

    @Parameter(title: "Tailnet") var tailnet: TailnetEntity
    @Parameter(title: "On", default: true, displayName: .init(true: "on", false: "off")) var on: Bool

    init() {}
    init(on: Bool) { self.on = on }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard PhoneConfig.tailnetNames.contains(tailnet.id) else { throw VPNSwitchError.unknownTailnet }
        guard let m = try await VPNSwitch.manager() else { throw VPNSwitchError.notInstalled }
        guard [.connected, .reasserting].contains(m.connection.status), let session = m.connection as? NETunnelProviderSession else { throw VPNSwitchError.off }
        // Shortcuts can start the app without its screens, which set this.
        if PhoneTransport.session == nil { PhoneTransport.session = session }
        _ = try await PhoneTransport.request("POST", "tailnets/\(tailnet.id)/\(on ? "enable" : "disable")")
        return .result()
    }
}

struct TailmuxShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SetVPN(on: true), phrases: ["Turn on \(.applicationName)", "Connect \(.applicationName)"],
                    shortTitle: "Turn On", systemImageName: "circle.grid.3x3.fill")
        AppShortcut(intent: SetVPN(on: false), phrases: ["Turn off \(.applicationName)", "Disconnect \(.applicationName)"],
                    shortTitle: "Turn Off", systemImageName: "circle.grid.3x3")
        AppShortcut(intent: IsVPNOn(), phrases: ["Is \(.applicationName) on", "Is \(.applicationName) connected"],
                    shortTitle: "Is It On?", systemImageName: "questionmark.circle")
        AppShortcut(intent: SetTailnet(on: true), phrases: ["Turn on a \(.applicationName) tailnet"],
                    shortTitle: "Turn On a Tailnet", systemImageName: "point.3.filled.connected.trianglepath.dotted")
        AppShortcut(intent: SetTailnet(on: false), phrases: ["Turn off a \(.applicationName) tailnet"],
                    shortTitle: "Turn Off a Tailnet", systemImageName: "point.3.connected.trianglepath.dotted")
    }
}
