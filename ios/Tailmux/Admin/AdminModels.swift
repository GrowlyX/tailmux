import Foundation

// What the admin APIs answer, in the shapes of Tailscale's API
// (https://tailscale.com/api). Headscale's own APIs are turned into these.
// Fields the app doesn't show are left out.

struct AdminDevice: Codable, Identifiable, Hashable {
    struct Distro: Codable, Hashable {
        var name: String?
        var version: String?
        var codeName: String?
    }

    struct Connectivity: Codable, Hashable {
        struct Latency: Codable, Hashable {
            var preferred: Bool?
            var latencyMs: Double?
        }

        struct Supports: Codable, Hashable {
            var hairPinning: Bool?
            var ipv6: Bool?
            var pcp: Bool?
            var pmp: Bool?
            var udp: Bool?
            var upnp: Bool?
        }

        var endpoints: [String]?
        var mappingVariesByDestIP: Bool?
        var latency: [String: Latency]?
        var clientSupports: Supports?
    }

    struct PostureIdentity: Codable, Hashable {
        var serialNumbers: [String]?
        var disabled: Bool?
    }

    var id: String
    var nodeId: String?
    /// The MagicDNS name.
    var name: String?
    var hostname: String?
    var user: String?
    var addresses: [String]?
    var os: String?
    var distro: Distro?
    var clientVersion: String?
    var updateAvailable: Bool?
    var created: Date?
    var lastSeen: Date?
    var connectedToControl: Bool?
    var expires: Date?
    var keyExpiryDisabled: Bool?
    var authorized: Bool?
    var isExternal: Bool?
    var isEphemeral: Bool?
    var blocksIncomingConnections: Bool?
    var sshEnabled: Bool?
    var multipleConnections: Bool?
    var tags: [String]?
    var advertisedRoutes: [String]?
    var enabledRoutes: [String]?
    var clientConnectivity: Connectivity?
    var tailnetLockError: String?
    var tailnetLockKey: String?
    var postureIdentity: PostureIdentity?
    var nodeKey: String?
    var machineKey: String?

    /// What the API takes in a path. Tailscale prefers nodeId.
    var ref: String { nodeId.flatMap { $0.isEmpty ? nil : $0 } ?? id }

    /// The first label of its MagicDNS name.
    var shortName: String {
        let n = name ?? ""
        guard !n.isEmpty else { return hostname ?? id }
        return n.split(separator: ".").first.map(String.init) ?? n
    }

    var online: Bool { connectedToControl ?? lastSeen.map { -$0.timeIntervalSinceNow < 300 } ?? false }
    var needsApproval: Bool { authorized == false && isExternal != true }
    var keyExpired: Bool { keyExpiryDisabled != true && expires?.known.map { $0 < .now } ?? false }
    var isTagged: Bool { !(tags ?? []).isEmpty }

    static let exitRoutes: Set<String> = ["0.0.0.0/0", "::/0"]
    /// Subnets it offers or may route. The exit node is a switch of its own.
    var subnets: [String] {
        var seen: Set<String> = []
        return ((advertisedRoutes ?? []) + (enabledRoutes ?? []))
            .filter { !Self.exitRoutes.contains($0) && seen.insert($0).inserted }
    }

    var offersExit: Bool { !Self.exitRoutes.isDisjoint(with: advertisedRoutes ?? []) }
    var isExit: Bool { !Self.exitRoutes.isDisjoint(with: enabledRoutes ?? []) }
    /// Offered routes that nobody has approved.
    var waitingRoutes: Int { Set(advertisedRoutes ?? []).subtracting(enabledRoutes ?? []).count }

    /// The enabled routes after turning one of them, or the exit node, on or off.
    func routes(setting changed: Set<String>, to on: Bool) -> [String] {
        let now = Set(enabledRoutes ?? [])
        return (on ? now.union(changed) : now.subtracting(changed)).sorted()
    }
}

/// A posture attribute's value: text, a number or a yes/no.
enum AdminValue: Codable, Hashable {
    case text(String), number(Double), flag(Bool)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .flag(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .text(s) }
        // An address comes as {"type": "IpAddr", "value": "1.2.3.4"}.
        else { self = .text((try? c.decode([String: String].self))?["value"] ?? "") }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .text(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .flag(let b): try c.encode(b)
        }
    }

    var json: Any {
        switch self {
        case .text(let s): s
        case .number(let n): n
        case .flag(let b): b
        }
    }

    var shown: String {
        switch self {
        case .text(let s): s
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
        case .flag(let b): b ? "true" : "false"
        }
    }
}

struct AdminAttributes: Codable {
    var attributes: [String: AdminValue]?
    var expiries: [String: Date]?
}

struct AdminDeviceInvite: Codable, Identifiable {
    struct Acceptor: Codable {
        var loginName: String?
    }

    var id: String
    var created: Date?
    var multiUse: Bool?
    var allowExitNode: Bool?
    var email: String?
    var inviteUrl: String?
    var accepted: Bool?
    var acceptedBy: Acceptor?
}

struct AdminUserInvite: Codable, Identifiable {
    var id: String
    var role: String?
    var email: String?
    var lastEmailSentAt: Date?
    var inviteUrl: String?
}

struct AdminUser: Codable, Identifiable, Hashable {
    var id: String
    var displayName: String?
    var loginName: String?
    var created: Date?
    var type: String?
    var role: String?
    var status: String?
    var deviceCount: Int?
    var lastSeen: Date?
    var currentlyConnected: Bool?
    /// Headscale's: the name its policy and its API use.
    var name: String?
    var email: String?
    /// Headscale's: "oidc" when an identity provider manages the user.
    var provider: String?
    var nodeCount: Int?

    var title: String {
        for s in [displayName, name, loginName, email] { if let s, !s.isEmpty { return s } }
        return id
    }

    var devices: Int? { deviceCount ?? nodeCount }
}

/// The keys page's four kinds, and Headscale's API keys.
struct AdminKey: Codable, Identifiable, Hashable {
    struct Capabilities: Codable, Hashable {
        struct Devices: Codable, Hashable {
            struct Create: Codable, Hashable {
                var reusable: Bool?
                var ephemeral: Bool?
                var preauthorized: Bool?
                var tags: [String]?
            }

            var create: Create?
        }

        var devices: Devices?
    }

    enum Kind: String, CaseIterable {
        case auth, client, federated, api

        var title: String {
            switch self {
            case .auth: "Auth keys"
            case .client: "OAuth clients"
            case .federated: "Federated identities"
            case .api: "API access tokens"
            }
        }
    }

    var id: String
    /// The secret. Only the answer that created it has one.
    var key: String?
    var keyType: String?
    var description: String?
    var created: Date?
    var expires: Date?
    var revoked: Date?
    var invalid: Bool?
    var capabilities: Capabilities?
    var scopes: [String]?
    var tags: [String]?
    var userId: String?
    var issuer: String?
    var subject: String?
    var audience: String?
    var customClaimRules: [String: String]?
    /// Headscale's: who owns it, and whether a one-time key was used.
    var owner: String?
    var used: Bool?

    var kind: Kind { Kind(rawValue: keyType ?? "") ?? .auth }
    var create: Capabilities.Devices.Create? { capabilities?.devices?.create }
    var allTags: [String] { (tags ?? []) + (create?.tags ?? []) }
    var title: String { description.flatMap { $0.isEmpty ? nil : $0 } ?? id }

    var state: String? {
        if revoked?.known != nil { return "Revoked" }
        if let e = expires?.known, e < .now { return "Expired" }
        if used == true, create?.reusable != true { return "Used" }
        return invalid == true ? "Not valid" : nil
    }
}

struct AdminResolver: Codable, Hashable {
    var address: String?
    var useWithExitNode: Bool?
}

struct AdminDNS: Codable, Equatable {
    struct Preferences: Codable, Equatable {
        var overrideLocalDNS: Bool?
        var magicDNS: Bool?
    }

    var nameservers: [AdminResolver]?
    var splitDNS: [String: [AdminResolver]?]?
    var searchPaths: [String]?
    var preferences: Preferences?
}

/// The policy file as its author wrote it, and the tag that keeps a save from
/// overwriting somebody else's.
struct AdminPolicy: Equatable {
    var text: String
    var etag: String?
}

struct AdminPolicyMatch: Codable, Hashable {
    var users: [String]?
    var ports: [String]?
    var lineNumber: Int?
}

struct AdminTailnetSettings: Codable, Equatable {
    var aclsExternallyManagedOn: Bool?
    var aclsExternalLink: String?
    var adminConsoleSessionTimeoutMinutes: Int?
    var devicesApprovalOn: Bool?
    var devicesAutoUpdatesOn: Bool?
    var devicesKeyDurationDays: Int?
    var usersApprovalOn: Bool?
    var usersRoleAllowedToJoinExternalTailnets: String?
    var networkFlowLoggingOn: Bool?
    var routeSelection: String?
    var postureIdentityCollectionOn: Bool?
    var httpsEnabled: Bool?
}

struct AdminContact: Codable {
    var email: String?
    var fallbackEmail: String?
    var needsVerification: Bool?
}

struct AdminService: Codable, Identifiable, Hashable {
    var name: String
    var displayName: String?
    var addrs: [String]?
    var comment: String?
    var ports: [String]?
    var tags: [String]?

    var id: String { name }
    /// Its name without "svc:".
    var label: String { name.hasPrefix("svc:") ? String(name.dropFirst(4)) : name }
}

struct AdminServiceHost: Codable, Identifiable {
    var stableNodeID: String
    var approvalLevel: String?
    var configured: String?

    var id: String { stableNodeID }
    var approved: Bool { approvalLevel?.hasPrefix("approved") ?? false }
}

struct AdminWebhook: Codable, Identifiable, Hashable {
    var endpointId: String
    var endpointUrl: String?
    var providerType: String?
    var creatorLoginName: String?
    var created: Date?
    var lastModified: Date?
    var subscriptions: [String]?
    var secret: String?

    var id: String { endpointId }
}

struct AdminPosture: Codable, Identifiable, Hashable {
    struct Status: Codable, Hashable {
        var lastSync: Date?
        var error: String?
        var providerHostCount: Int?
        var matchedCount: Int?
        var possibleMatchedCount: Int?
    }

    var id: String
    var provider: String?
    var cloudId: String?
    var clientId: String?
    var tenantId: String?
    var configUpdated: Date?
    var status: Status?
}

struct AdminOAuthApp: Codable, Identifiable, Hashable {
    var id: String
    var name: String?
    var description: String?
    var redirectURIs: [String]?
    var scopes: [String]?
    var allowedNodeAttributes: [String]?
    var clientSecret: String?
    var created: Date?
    var updated: Date?
}

struct AdminOrgTailnet: Codable, Identifiable, Hashable {
    var id: String
    var displayName: String?
    var createdAt: Date?
}

struct AdminNewTailnet: Codable {
    struct Client: Codable {
        var id: String?
        var secret: String?
    }

    var dnsName: String?
    var oauthClient: Client?
}

struct AdminAudit: Codable {
    struct Actor: Codable {
        var id: String?
        var type: String?
        var loginName: String?
        var displayName: String?
    }

    struct Target: Codable {
        var id: String?
        var name: String?
        var type: String?
        var property: String?
    }

    var eventTime: Date?
    var origin: String?
    var actor: Actor?
    var target: Target?
    var action: String?
    var old: AdminJSON?
    var new: AdminJSON?
    var actionDetails: String?
    var error: String?
}

struct AdminFlow: Codable {
    struct Counts: Codable {
        var proto: AdminValue?
        var src: String?
        var dst: String?
        var txBytes: Int64?
        var rxBytes: Int64?
    }

    var nodeId: String?
    var start: Date?
    var end: Date?
    var virtualTraffic: [Counts]?
    var subnetTraffic: [Counts]?
    var exitTraffic: [Counts]?
    var physicalTraffic: [Counts]?
}

/// Where a kind of log is streamed to. The server never returns the secrets.
struct AdminLogStream: Codable, Equatable {
    var destinationType: String?
    var url: String?
    var user: String?
    var uploadPeriodMinutes: Int?
    var compressionFormat: String?
    var token: String?
    var s3Bucket: String?
    var s3Region: String?
    var s3KeyPrefix: String?
    var s3AuthenticationType: String?
    var s3AccessKeyId: String?
    var s3SecretAccessKey: String?
    var s3RoleArn: String?
    var s3ExternalId: String?
    var gcsBucket: String?
    var gcsKeyPrefix: String?
    var gcsScopes: [String]?
    var gcsCredentials: String?
}

struct AdminLogStreamStatus: Codable {
    var lastActivity: Date?
    var lastError: String?
    var numBytesSent: Double?
    var numEntriesSent: Double?
    var numTotalRequests: Double?
    var numFailedRequests: Double?
}

struct AdminAWSExternalID: Codable {
    var externalId: String?
    var tailscaleAwsAccountId: String?
}

/// Any JSON, kept as the text to show.
struct AdminJSON: Codable {
    var text: String

    private indirect enum Node: Codable {
        case null, flag(Bool), number(Double), text(String), list([Node]), object([String: Node])

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { self = .null }
            else if let v = try? c.decode(Bool.self) { self = .flag(v) }
            else if let v = try? c.decode(Double.self) { self = .number(v) }
            else if let v = try? c.decode(String.self) { self = .text(v) }
            else if let v = try? c.decode([Node].self) { self = .list(v) }
            else { self = .object(try c.decode([String: Node].self)) }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .null: try c.encodeNil()
            case .flag(let v): try c.encode(v)
            case .number(let v): try c.encode(v)
            case .text(let v): try c.encode(v)
            case .list(let v): try c.encode(v)
            case .object(let v): try c.encode(v)
            }
        }
    }

    init(from decoder: Decoder) throws {
        let node = try Node(from: decoder)
        switch node {
        case .null: text = ""
        case .text(let s): text = s
        case .flag, .number, .list, .object:
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            text = String(decoding: try e.encode(node), as: UTF8.self)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(text)
    }
}

extension Date {
    /// Nil for the dates that mean "none": Go's year 1, and an empty string.
    var known: Date? { timeIntervalSince1970 > 0 ? self : nil }
}

/// The values the APIs take, in the order of Tailscale's admin console.
enum AdminChoices {
    static let roles = ["member", "admin", "it-admin", "network-admin", "billing-admin", "auditor", "owner"]

    static let scopes = [
        "all", "dns", "policy_file", "users", "tailnets", "services", "oauth_apps",
        "devices:core", "devices:posture_attributes", "devices:routes", "device_invites",
        "api_access_tokens", "auth_keys", "oauth_keys", "federated_keys",
        "webhooks", "log_streaming", "logs:configuration", "logs:network",
        "account_settings", "feature_settings", "networking_settings",
    ]
    static let headscaleScopes = [
        "all", "auth_keys", "oauth_keys", "devices:core", "devices:routes",
        "devices:posture_attributes", "policy_file", "feature_settings", "users",
    ]
    /// Has no write form.
    static let readOnlyScopes: Set<String> = ["logs:configuration"]
    /// The server wants tags with these.
    static let taggedScopes: Set<String> = ["devices:core", "auth_keys"]

    static let webhookEvents: [(group: String, events: [String])] = [
        ("Devices", ["nodeCreated", "nodeNeedsApproval", "nodeApproved", "nodeKeyExpiringInOneDay", "nodeKeyExpired",
                     "nodeDeleted", "nodeSigned", "nodeNeedsSignature"]),
        ("Users", ["userCreated", "userNeedsApproval", "userSuspended", "userRestored", "userDeleted", "userApproved", "userRoleUpdated"]),
        ("Tailnet", ["policyUpdate", "subnetIPForwardingNotEnabled", "exitNodeIPForwardingNotEnabled"]),
    ]
    static let webhookProviders = ["", "slack", "mattermost", "googlechat", "discord"]
    static let postureProviders = ["falcon", "intune", "jamfpro", "kandji", "kolide", "sentinelone"]
    static let logDestinations = ["splunk", "elastic", "panther", "cribl", "crowdstrike", "datadog", "axiom", "s3", "gcs"]
    static let routeSelections = ["active-passive-failover", "regional-routing", "regional-routing-failover", "magicroute"]

    /// "nodeKeyExpired" and "it-admin" in words.
    static func words(_ raw: String) -> String {
        if let s = names[raw] { return s }
        var out = ""
        for c in raw.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ") {
            if c.isUppercase, let last = out.last, last.isLowercase { out += " " + c.lowercased() } else { out.append(c) }
        }
        if out.hasPrefix("node ") { out = "device " + out.dropFirst(5) }
        return out.prefix(1).uppercased() + out.dropFirst()
    }

    private static let names = [
        "": "None", "it-admin": "IT admin", "s3": "Amazon S3", "gcs": "Google Cloud Storage",
        "falcon": "CrowdStrike Falcon", "intune": "Microsoft Intune", "jamfpro": "Jamf Pro", "kandji": "Kandji",
        "kolide": "Kolide", "sentinelone": "SentinelOne", "crowdstrike": "CrowdStrike",
        "googlechat": "Google Chat", "magicroute": "MagicRoute",
        "subnetIPForwardingNotEnabled": "Subnet router can't forward",
        "exitNodeIPForwardingNotEnabled": "Exit node can't forward",
        "active-passive-failover": "Failover", "regional-routing-failover": "Regional with failover",
    ]
}
