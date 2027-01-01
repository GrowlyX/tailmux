import Foundation
import notify
import TailmuxCore

/// Whether the Tailscale libraries may send their logs to Tailscale. Off
/// unless the user turns it on; a few tailnets refuse to run without it.
/// They can be stopped at any time, but only a new process sends again.
enum LogUploads {
    private static let key = "sendLogsToTailscale"
    private static let off = Shared.appGroup + ".log-uploads-off"
    private static var defaults: UserDefaults { UserDefaults(suiteName: Shared.appGroup) ?? .standard }

    static var allowed: Bool { defaults.bool(forKey: key) }

    /// Turning them off also stops them here and in a running tunnel.
    static func allow(_ on: Bool) {
        defaults.set(on, forKey: key)
        guard !on else { return }
        TailmuxDisableLogUploads()
        defaults.synchronize() // a tunnel that starts now has to read it
        notify_post(off)
    }

    /// Call before every start of the core.
    static func apply() {
        if !allowed { TailmuxDisableLogUploads() }
    }

    /// Lets the app stop them in this process. Call it before apply, so that
    /// a change in between isn't missed.
    static func watch() {
        _ = watching
    }

    private static let watching: Int32 = {
        var token: Int32 = 0
        notify_register_dispatch(off, &token, .global()) { _ in TailmuxDisableLogUploads() }
        return token
    }()
}
