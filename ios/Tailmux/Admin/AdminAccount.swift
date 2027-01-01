import Foundation
import Observation
import Security

/// The key that manages a tailnet. Each tailnet can have one. It's in the
/// app's own Keychain group, so the VPN and the widget can't read it.
struct AdminAccount: Codable, Equatable {
    var url: URL
    var tailscale: Bool
    var secret: String
    /// The tailnet's MagicDNS suffix when the key was added. A tailnet that
    /// logs in somewhere else keeps its name here, but not this.
    var suffix: String?

    private static func query(_ tailnet: String?) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "dev.growlyx.tailmux.admin"]
        if let tailnet { q[kSecAttrAccount as String] = tailnet }
        return q
    }

    static func load(_ tailnet: String) -> AdminAccount? {
        var q = query(tailnet)
        q[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &value) == errSecSuccess, let data = value as? Data else { return nil }
        return try? JSONDecoder().decode(AdminAccount.self, from: data)
    }

    func save(_ tailnet: String) throws {
        Self.remove(tailnet)
        var q = Self.query(tailnet)
        q[kSecValueData as String] = try JSONEncoder().encode(self)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    /// Forgets a tailnet's key, or with nil all of them.
    static func remove(_ tailnet: String?) { SecItemDelete(query(tailnet) as CFDictionary) }
}

/// One open admin panel. The screens read through it, and load again after
/// every change.
@MainActor @Observable
final class Admin {
    struct Secret: Identifiable {
        let id = UUID()
        var title: String
        var value: String
        var note: String
    }

    let tailnet: String
    let api: AdminAPI
    private(set) var revision = 0
    private(set) var busy = false
    var error: String?
    /// A key the server shows only once, to show in a sheet of its own.
    var secret: Secret?
    /// The same, for the form that made it to show in its place.
    var made: Secret?
    /// For names where the API answers IDs or addresses.
    private(set) var devices: [AdminDevice] = []
    private(set) var users: [AdminUser] = []

    init(tailnet: String, api: AdminAPI) {
        self.tailnet = tailnet
        self.api = api
    }

    func reload() { revision += 1 }

    /// Makes a change, then reloads the screens. Answers whether it worked.
    @discardableResult
    func run(_ change: (AdminAPI) async throws -> Void) async -> Bool {
        busy = true
        defer { busy = false }
        do {
            try await change(api)
            reload()
            return true
        } catch {
            self.error = Self.explain(error, api)
            reload() // a switch goes back to what the server has
            return false
        }
    }

    func loadNames() async {
        if let d = try? await api.devices() { devices = d }
        if let u = try? await api.users() { users = u }
    }

    func loadDevices() async throws -> [AdminDevice] {
        devices = try await api.devices()
        return devices
    }

    func loadUsers() async throws -> [AdminUser] {
        users = try await api.users()
        return users
    }

    /// The tags in use, to pick from.
    var knownTags: [String] { Set(devices.flatMap { $0.tags ?? [] }).sorted() }

    func deviceName(_ id: String?) -> String? {
        devices.first { $0.nodeId == id || $0.id == id }?.shortName
    }

    /// iOS says it's offline when the app may not use the local network, also
    /// while it still asks about that.
    static func explain(_ error: Error) -> String {
        guard (error as? URLError)?.code == .notConnectedToInternet else { return error.localizedDescription }
        return "Can't connect. If the server is on your local network, allow this app to use it in the iOS settings, then try again."
    }

    static func explain(_ error: Error, _ api: AdminAPI) -> String {
        guard let e = error as? AdminError else { return explain(error) }
        // Both servers say "not found" for what a client may not read.
        if e.status == 401 { return "This key doesn't work anymore. \(e.message)" }
        if e.status == 403 || e.status == 404 && api.http.isClient { return "This key can't do that. \(e.message)" }
        return e.message
    }
}
