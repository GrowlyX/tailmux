import AppIntents

// In the app and the widget extension: whichever iOS picks runs them.

struct SetVPN: AppIntent {
    static let title: LocalizedStringResource = "Turn tailmux On or Off"
    static let description = IntentDescription("Turns the tailmux VPN on or off.")
    static var parameterSummary: some ParameterSummary { Summary("Turn tailmux \(\.$on)") }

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
    static let title: LocalizedStringResource = "Is tailmux On?"
    static let description = IntentDescription("Tells whether the tailmux VPN is on.")

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let on = await VPNSwitch.isOn()
        return .result(value: on, dialog: on ? "tailmux is on." : "tailmux is off.")
    }
}

/// What the Control Center toggle runs. Shortcuts offers SetVPN instead.
@available(iOS 18.0, *)
struct SetVPNControl: SetValueIntent {
    static let title: LocalizedStringResource = "tailmux VPN"
    static let isDiscoverable = false

    @Parameter(title: "On")
    var value: Bool

    func perform() async throws -> some IntentResult {
        defer { Kind.reload() }
        try await VPNSwitch.set(value)
        return .result()
    }
}
