import Foundation
import Security

enum Credentials {
    private static func query(_ id: String) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.growlyx.tailmux.enrollment",
            kSecAttrAccount as String: id,
        ]
        #if !targetEnvironment(simulator)
        q[kSecAttrAccessGroup as String] = Shared.appGroup
        #endif
        return q
    }

    static func save(_ key: String) throws -> String {
        let id = UUID().uuidString
        var q = query(id)
        q[kSecValueData as String] = Data(key.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return "keychain:" + id
    }

    static func remove(_ ref: String?) {
        guard let ref, ref.hasPrefix("keychain:") else { return }
        SecItemDelete(query(String(ref.dropFirst(9))) as CFDictionary)
    }

    static func read(_ id: String) -> String? {
        guard UUID(uuidString: id) != nil else { return nil }
        var q = query(id)
        q[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// The Go caller frees the copy after constructing the tsnet server.
@_cdecl("TailmuxReadKey")
public func readKey(_ id: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    guard let key = Credentials.read(String(cString: id)) else { return nil }
    return strdup(key)
}
