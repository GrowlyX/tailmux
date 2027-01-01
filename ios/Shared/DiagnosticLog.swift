import Foundation
import TailmuxCore

/// The log of whichever process runs tailmux, in the app group so that the
/// app can show it even after iOS ended the tunnel. All writing goes
/// through the Go core, which takes login links and keys out and keeps the
/// files small.
enum DiagnosticLog {
    /// Oldest first: the core moves a full log to the first one.
    private static var files: [URL] { [URL(fileURLWithPath: Shared.logURL.path + ".1"), Shared.logURL] }

    static func open() {
        try? FileManager.default.createDirectory(at: Shared.stateDir, withIntermediateDirectories: true)
        Shared.logURL.path.withCString { TailmuxLogTo(UnsafeMutablePointer(mutating: $0)) }
    }

    static func write(_ message: String) {
        message.withCString { TailmuxLog(UnsafeMutablePointer(mutating: $0)) }
    }

    static func read() -> String {
        files.compactMap { try? Data(contentsOf: $0) }.map { String(decoding: $0, as: UTF8.self) }.joined()
    }

    static func clear() {
        try? FileManager.default.removeItem(at: files[0])
        // Emptied rather than deleted: the tunnel may have it open.
        if let file = try? FileHandle(forWritingTo: files[1]) {
            try? file.truncate(atOffset: 0)
            try? file.close()
        }
    }
}
