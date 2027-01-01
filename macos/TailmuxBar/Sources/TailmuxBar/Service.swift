import Combine
import Foundation

/// Installs the daemon inside this app as a root LaunchDaemon.
@MainActor
final class Service: ObservableObject {
    static let shared = Service()
    @Published var starting = false
    @Published var error: String?

    /// The root-owned copy the service runs, as in service_darwin.go.
    private static let binary = "/Library/PrivilegedHelperTools/com.github.growlyx.tailmux"

    private let tailmux = Bundle.main.url(forAuxiliaryExecutable: "tailmux")?.path

    /// The daemon belongs to Homebrew, or an older version of the app put it
    /// to run from inside the app; install replaces it.
    var foreignDaemon: Bool {
        ["sh.brew.tailmux", "homebrew.mxcl.tailmux", "com.github.growlyx.tailmux"].contains {
            let plist = NSDictionary(contentsOfFile: "/Library/LaunchDaemons/\($0).plist")
            return plist != nil && (plist?["ProgramArguments"] as? [String])?.first != Self.binary
        }
    }

    func install() {
        guard let tailmux else { return }
        starting = true
        error = nil
        let p = Process()
        let stderr = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = [
            "-e", "on run argv",
            "-e", "do shell script quoted form of item 1 of argv & \" service install\" with administrator privileges",
            "-e", "end run",
            tailmux,
        ]
        p.standardError = stderr
        p.terminationHandler = { p in
            let message = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Task { @MainActor in
                self.starting = false
                if p.terminationStatus != 0 { self.error = message }
            }
        }
        do { try p.run() } catch {
            starting = false
            self.error = error.localizedDescription
        }
    }
}
