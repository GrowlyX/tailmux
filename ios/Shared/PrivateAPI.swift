import Foundation
import TailmuxCore

enum PrivateAPI {
    static func handle(_ data: Data) async -> Data? {
        guard data.count <= 65536, !data.contains(0), let message = String(data: data, encoding: .utf8) else { return nil }
        return await Task.detached {
            guard let reply = message.withCString({ TailmuxRequest(UnsafeMutablePointer(mutating: $0)) }) else { return nil }
            defer { free(reply) }
            return Data(bytes: reply, count: strlen(reply))
        }.value
    }
}
