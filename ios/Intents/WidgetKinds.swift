import WidgetKit

/// Names the widget and the control, for reloading them.
enum Kind {
    static let widget = "tailmux.vpn"
    static let control = "tailmux.vpn.control"

    static func reload() {
        WidgetCenter.shared.reloadTimelines(ofKind: widget)
        if #available(iOS 18.0, *) { ControlCenter.shared.reloadControls(ofKind: control) }
    }
}
