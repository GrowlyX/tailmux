import Foundation
import NetworkExtension

@MainActor
enum PhoneTransport {
    static var session: NETunnelProviderSession?

    struct Reply: Decodable {
        let status: Int
        let body: Data
    }

    static func request(_ method: String, _ path: String, host: String = "", json: [String: Any]? = nil) async throws -> Data {
        var message: [String: Any] = ["method": method, "path": path, "host": host]
        if let json { message["body"] = json }
        let reply = try await exchange(message)
        guard (200..<300).contains(reply.status) else {
            throw failure(reply.status, String(decoding: reply.body, as: UTF8.self))
        }
        return reply.body
    }

    static func exchange(_ message: [String: Any]) async throws -> Reply {
        let data = try JSONSerialization.data(withJSONObject: message)
        let result: Data?
        if let session {
            guard session.status == .connected || session.status == .reasserting else {
                throw failure(0, "The VPN is off.")
            }
            result = try await withCheckedThrowingContinuation { continuation in
                do {
                    try session.sendProviderMessage(data) { continuation.resume(returning: $0) }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } else {
            result = await PrivateAPI.handle(data)
        }
        guard let result else { throw failure(0, "tailmux doesn't answer.") }
        return try JSONDecoder().decode(Reply.self, from: result)
    }

    private static func failure(_ code: Int, _ text: String) -> NSError {
        NSError(domain: "tailmux", code: code, userInfo: [NSLocalizedDescriptionKey: text])
    }
}
