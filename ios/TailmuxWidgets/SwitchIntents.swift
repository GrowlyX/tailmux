import AppIntents

// Shortcuts offers the app's SetVPN instead of these.

/// What the widget's button runs.
struct SwitchVPN: AppIntent {
    static let title: LocalizedStringResource = "Tailmux VPN"
    static let isDiscoverable = false

    @Parameter(title: "On")
    var on: Bool

    init() {}
    init(on: Bool) { self.on = on }

    func perform() async throws -> some IntentResult {
        defer { Kind.reload() }
        try await VPNSwitch.set(on)
        return .result()
    }
}

/// The same for the Control Center toggle.
@available(iOS 18.0, *)
struct SetVPNControl: SetValueIntent {
    static let title: LocalizedStringResource = "Tailmux VPN"
    static let isDiscoverable = false

    @Parameter(title: "On")
    var value: Bool

    func perform() async throws -> some IntentResult {
        defer { Kind.reload() }
        try await VPNSwitch.set(value)
        return .result()
    }
}
