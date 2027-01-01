import SwiftUI

struct AdminLogs: View {
    var body: some View {
        AdminPage("Logs") {
            Pane {
                Card {
                    AdminLink("Configuration", note: "Who changed what.") { AdminAuditLog() }
                    Hairline()
                    AdminLink("Network flows", note: "Which devices talked, and how much. Never what.") { AdminFlowLog() }
                }
            }
            Pane("Streaming") {
                Card {
                    AdminLink("Configuration logs") { AdminStreamView(kind: .configuration) }
                    Hairline()
                    AdminLink("Network flow logs") { AdminStreamView(kind: .network) }
                }
                Footnote("Sends logs to a service of yours.")
            }
        }
    }
}

/// How far back a log goes.
private struct Span: Hashable {
    var name: String
    var seconds: Double

    static let long = [Span(name: "Day", seconds: 86400), Span(name: "Week", seconds: 7 * 86400), Span(name: "Month", seconds: 30 * 86400), Span(name: "90 days", seconds: 90 * 86400)]
    static let short = [Span(name: "5 min", seconds: 300), Span(name: "Hour", seconds: 3600), Span(name: "6 hours", seconds: 6 * 3600), Span(name: "Day", seconds: 86400)]
}

private struct SpanPicker: View {
    var spans: [Span]
    @Binding var span: Span

    var body: some View {
        Picker("Period", selection: $span) { ForEach(spans, id: \.self) { Text($0.name).tag($0) } }
            .pickerStyle(.segmented)
    }
}

struct AdminAuditLog: View {
    @State private var span = Span.long[1]
    @State private var query = ""

    private struct Entry: Identifiable {
        var id: Int
        var log: AdminAudit
    }

    var body: some View {
        AdminPage("Configuration log") {
            SpanPicker(spans: Span.long, span: $span)
            SearchField(prompt: "Person, device or change", text: $query)
            Load { try await $0.api.auditLog(since: .now.addingTimeInterval(-span.seconds)) } content: { all in
                let q = query.trimmingCharacters(in: .whitespaces).lowercased()
                let found = all.enumerated().map { Entry(id: $0.offset, log: $0.element) }.filter { e in
                    q.isEmpty || [e.log.actor?.loginName, e.log.actor?.displayName, e.log.target?.name, title(e.log)].contains { $0?.lowercased().contains(q) ?? false }
                }
                if found.isEmpty { Pane { EmptyNote("Nothing in this time") } } else {
                    Pane {
                        Rows(found) { e in
                            AdminLink(title(e.log), note: [who(e.log), e.log.target?.name].compactMap { $0 }.joined(separator: ", "),
                                      value: e.log.eventTime?.ago) { AuditEntry(title: title(e.log), log: e.log) }
                        }
                    }
                }
            }
            .id(span)
        }
    }

    private func who(_ l: AdminAudit) -> String? { l.actor?.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? l.actor?.loginName }

    /// "Update node allowed IPs"
    private func title(_ l: AdminAudit) -> String {
        let parts = [l.action, l.target?.type, l.target?.property].compactMap { $0 }.filter { !$0.isEmpty }
        return AdminChoices.words(parts.joined(separator: " ").replacingOccurrences(of: "_", with: " ").lowercased())
            .replacingOccurrences(of: " acl", with: " policy file").replacingOccurrences(of: " dns", with: " DNS")
            .replacingOccurrences(of: " ips", with: " IPs").replacingOccurrences(of: " api ", with: " API ")
            .replacingOccurrences(of: " node", with: " device")
    }
}

private struct AuditEntry: View {
    var title: String
    var log: AdminAudit

    var body: some View {
        AdminPage("Change") {
            Pane(title) {
                Card {
                    if let t = log.eventTime?.known { ValueRow("When", t.short); Hairline() }
                    ValueRow("Who", log.actor?.loginName ?? log.actor?.displayName ?? log.actor?.id ?? "")
                    Hairline()
                    ValueRow("What", log.target?.name ?? log.target?.id ?? "")
                    Hairline()
                    ValueRow("From", AdminChoices.words((log.origin ?? "").lowercased()))
                    if let d = log.actionDetails, !d.isEmpty { Hairline(); ValueRow("Details", d) }
                    if let e = log.error, !e.isEmpty { Hairline(); Notice(text: e) }
                }
            }
            part("Before", log.old)
            part("After", log.new)
        }
    }

    @ViewBuilder private func part(_ name: String, _ v: AdminJSON?) -> some View {
        if let v, !v.text.isEmpty {
            Pane(name) {
                Card {
                    Text(v.text.prefix(4000)).font(.caption.monospaced()).foregroundStyle(Theme.fg).textSelection(.enabled).padding(12)
                    if v.text.count > 4000 { Hairline(); AdminLink("Show all") { TextPage(title: name, text: v.text) } }
                }
            }
        }
    }
}

struct AdminFlowLog: View {
    @State private var span = Span.short[1]
    @State private var query = ""

    /// Traffic between two addresses, over all ports.
    private struct Flow: Identifiable {
        var id: String { kind + src + dst }
        var kind: String
        var src: String
        var dst: String
        var bytes: Int64
    }

    var body: some View {
        AdminPage("Network flows") {
            SpanPicker(spans: Span.short, span: $span)
            SearchField(prompt: "Device or address", text: $query)
            Load { a -> [Flow] in
                if a.devices.isEmpty { _ = try? await a.loadDevices() }
                return Self.sum(try await a.api.flowLog(since: .now.addingTimeInterval(-span.seconds)), a.devices)
            } content: { all in
                let q = query.trimmingCharacters(in: .whitespaces).lowercased()
                let found = all.filter { q.isEmpty || $0.src.lowercased().contains(q) || $0.dst.lowercased().contains(q) }
                if found.isEmpty { Pane { EmptyNote("Nothing in this time. Flow logs are off unless you turn them on in General.") } } else {
                    Pane("Most traffic first") {
                        Rows(Array(found.prefix(300))) { f in TitleAndNote(title: "\(f.src) to \(f.dst)", note: f.kind, value: formatBytes(Double(f.bytes))).row() }
                    }
                }
            }
            .id(span)
        }
    }

    private static func sum(_ logs: [AdminFlow], _ devices: [AdminDevice]) -> [Flow] {
        var names: [String: String] = [:]
        for d in devices { for a in d.addresses ?? [] { names[a] = d.shortName } }
        func host(_ s: String?) -> String {
            guard let s, !s.isEmpty else { return "" }
            // "100.64.0.1:443" and "[fd7a::1]:443"
            var ip = s
            if let c = s.lastIndex(of: ":"), s.hasPrefix("[") || s.filter({ $0 == ":" }).count == 1 { ip = String(s[..<c]) }
            ip = ip.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            return names[ip] ?? ip
        }
        var out: [String: Flow] = [:]
        for l in logs {
            let node = devices.first { $0.nodeId == l.nodeId }?.shortName ?? l.nodeId ?? "?"
            let kinds: [(String, [AdminFlow.Counts]?)] = [("Between devices", l.virtualTraffic), ("Through a subnet router", l.subnetTraffic),
                                                         ("Through an exit node", l.exitTraffic)]
            for (kind, counts) in kinds {
                for c in counts ?? [] {
                    // Exit traffic comes without addresses, for privacy.
                    let src = host(c.src), dst = host(c.dst)
                    var f = Flow(kind: kind, src: src.isEmpty ? node : src, dst: dst.isEmpty ? "the internet" : dst, bytes: 0)
                    f.bytes = (out[f.id]?.bytes ?? 0) + (c.txBytes ?? 0) + (c.rxBytes ?? 0)
                    out[f.id] = f
                }
            }
        }
        return out.values.sorted { ($0.bytes, $1.id) > ($1.bytes, $0.id) }
    }
}

// MARK: streaming

struct AdminStreamView: View {
    @Environment(Admin.self) private var admin
    var kind: AdminAPI.LogKind
    @State private var editing: Edit?

    private struct Edit: Identifiable {
        let id = UUID()
        var stream: AdminLogStream?
    }

    private struct State_ { var stream: AdminLogStream?; var status: AdminLogStreamStatus? }

    var body: some View {
        AdminPage(kind == .configuration ? "Configuration logs" : "Network flow logs") {
            Load { a -> State_ in
                let s = try await a.api.logStream(kind)
                return State_(stream: s, status: s == nil ? nil : try? await a.api.logStreamStatus(kind))
            } content: { x in
                if let s = x.stream {
                    Pane("Destination") {
                        Card {
                            ValueRow("Service", AdminChoices.words(s.destinationType ?? ""))
                            ForEach([("Address", s.url), ("User", s.user), ("Bucket", s.s3Bucket ?? s.gcsBucket), ("Region", s.s3Region), ("Prefix", s.s3KeyPrefix ?? s.gcsKeyPrefix),
                                     ("Role", s.s3RoleArn), ("Access key", s.s3AccessKeyId), ("Compression", s.compressionFormat),
                                     ("Upload every", s.uploadPeriodMinutes.map { "\($0) min" })], id: \.0) { n, v in
                                if let v, !v.isEmpty { Hairline(); ValueRow(n, v) }
                            }
                        }
                    }
                    if let st = x.status { status(st) }
                    Pane {
                        Card {
                            Button { editing = Edit(stream: s) } label: { Text("Change").font(.subheadline).foregroundStyle(Theme.fg).row() }.buttonStyle(.plain)
                            Hairline()
                            AdminAction("Stop streaming", ask: ("Stop streaming?", "Logs stay in Tailscale."), destructive: true) { try await $0.deleteLogStream(kind) }
                        }
                    }
                } else {
                    Pane { EmptyNote("Not streamed") }
                    Button("Set up") { editing = Edit() }.buttonStyle(PillButtonStyle(prominent: true, size: .wide))
                }
            }
        }
        .sheet(item: $editing) { StreamForm(kind: kind, s: $0.stream ?? .init(destinationType: "splunk")).environment(admin) }
    }

    private func status(_ s: AdminLogStreamStatus) -> some View {
        Pane("Status") {
            Card {
                ValueRow("Last activity", s.lastActivity?.known?.ago ?? "None yet")
                Hairline()
                ValueRow("Sent", "\(Int(s.numEntriesSent ?? 0)) entries, \(formatBytes(s.numBytesSent ?? 0))")
                Hairline()
                ValueRow("Failed requests", "\(Int(s.numFailedRequests ?? 0)) of \(Int(s.numTotalRequests ?? 0))")
                if let e = s.lastError, !e.isEmpty { Hairline(); Notice(text: e) }
            }
        }
    }
}

private struct StreamForm: View {
    @Environment(Admin.self) private var admin
    var kind: AdminAPI.LogKind
    @State var s: AdminLogStream
    @State private var minutes = ""
    @State private var aws: AdminAWSExternalID?
    @State private var awsError: String?
    @State private var roleResult: (ok: Bool, text: String)?

    private var type: String { s.destinationType ?? "splunk" }
    private var byRole: Bool { s.s3AuthenticationType != "accesskey" }
    /// A saved stream keeps the one its role trusts.
    private var externalID: String? { [s.s3ExternalId, aws?.externalId].compactMap { $0 }.first { !$0.isEmpty } }

    private var valid: Bool {
        func has(_ v: String?...) -> Bool { v.allSatisfy { !($0 ?? "").isEmpty } }
        switch type {
        case "s3": return has(s.s3Bucket, s.s3Region) && (byRole ? has(s.s3RoleArn, externalID) : has(s.s3AccessKeyId, s.s3SecretAccessKey))
        case "gcs": return has(s.gcsBucket, s.gcsCredentials)
        default: return has(s.url, s.token)
        }
    }

    var body: some View {
        AdminForm(title: "Stream logs", valid: valid, save: save) {
            Pane {
                Card {
                    MenuRow(title: "Service", options: AdminChoices.logDestinations, selection: Binding(get: { type }, set: { s.destinationType = $0 }))
                    Hairline()
                    switch type {
                    case "s3": s3
                    case "gcs": gcs
                    default:
                        FormText("Address", prompt: "https://", hint: "Can be a device in the tailnet.", keyboard: .URL, text: text(\.url))
                        Hairline()
                        FormText("User", text: text(\.user))
                        Hairline()
                        FormText("Token", hint: "Tailscale doesn't show the saved one, so enter it again.", secure: true, text: text(\.token))
                    }
                }
                Card {
                    FormText("Minutes between uploads", hint: "Optional.", keyboard: .numberPad, text: $minutes)
                    Hairline()
                    MenuRow(title: "Compression", options: ["none", "gzip", "zstd"], name: { $0 }, selection: Binding(get: { s.compressionFormat ?? "none" }, set: { s.compressionFormat = $0 }))
                }
            }
        }
        .onAppear { minutes = s.uploadPeriodMinutes.map { "\($0)" } ?? "" }
        .task(id: type == "s3" && byRole) { if type == "s3" && byRole && aws == nil { await loadAWS() } }
    }

    @ViewBuilder private var s3: some View {
        FormText("Bucket", text: text(\.s3Bucket))
        Hairline()
        FormText("Region", prompt: "us-east-1", text: text(\.s3Region))
        Hairline()
        FormText("Key prefix", hint: "Optional.", text: text(\.s3KeyPrefix))
        Hairline()
        FormText("Address", hint: "Only for storage that isn't Amazon's.", keyboard: .URL, text: text(\.url))
        Hairline()
        MenuRow(title: "Sign in with", options: ["rolearn", "accesskey"], name: { $0 == "rolearn" ? "Role" : "Access key" },
                selection: Binding(get: { byRole ? "rolearn" : "accesskey" }, set: { s.s3AuthenticationType = $0 }))
        Hairline()
        if byRole {
            if let externalID {
                ValueRow("External ID", externalID, mono: true)
                Hairline()
            }
            if let aws {
                ValueRow("Tailscale's account", aws.tailscaleAwsAccountId ?? "", mono: true)
                Hairline()
            } else if let awsError {
                Notice(text: "Couldn't load what the role has to trust. " + awsError)
                Button { Task { await loadAWS() } } label: { Text("Try again").font(.subheadline).foregroundStyle(Theme.fg).row() }
                    .buttonStyle(.plain)
                Hairline()
            }
            FormText("Role ARN", prompt: "arn:aws:iam::…:role/…", hint: "Its trust policy has to name this account and external ID.", text: text(\.s3RoleArn))
            Hairline()
            Button {
                Task {
                    do {
                        try await admin.api.checkAWSRole(externalID ?? "", s.s3RoleArn ?? "")
                        roleResult = (true, "Tailscale can use this role.")
                    } catch { roleResult = (false, Admin.explain(error, admin.api)) }
                }
            } label: { Text("Check role").font(.subheadline).foregroundStyle(Theme.fg).row() }
                .buttonStyle(.plain)
                .disabled(externalID == nil || (s.s3RoleArn ?? "").isEmpty)
            if let roleResult { Hairline(); Notice(text: roleResult.text, color: roleResult.ok ? Theme.green : Theme.red) }
        } else {
            FormText("Access key ID", text: text(\.s3AccessKeyId))
            Hairline()
            FormText("Secret access key", secure: true, text: text(\.s3SecretAccessKey))
        }
    }

    @ViewBuilder private var gcs: some View {
        FormText("Bucket", text: text(\.gcsBucket))
        Hairline()
        FormText("Key prefix", hint: "Optional.", text: text(\.gcsKeyPrefix))
        Hairline()
        FormText("Credentials", hint: "The JSON of Google's workload identity federation.", secure: true, text: text(\.gcsCredentials))
    }

    private func text(_ key: WritableKeyPath<AdminLogStream, String?>) -> Binding<String> {
        Binding(get: { s[keyPath: key] ?? "" }, set: { s[keyPath: key] = $0.isEmpty ? nil : $0 })
    }

    private func loadAWS() async {
        awsError = nil
        do { aws = try await admin.api.awsExternalID() } catch {
            if !Task.isCancelled { awsError = Admin.explain(error, admin.api) }
        }
    }

    private func save(_ admin: Admin) async throws {
        // Only what belongs to the picked service.
        var out = AdminLogStream(destinationType: type, url: s.url, uploadPeriodMinutes: Int(minutes), compressionFormat: s.compressionFormat ?? "none")
        switch type {
        case "s3":
            out.s3Bucket = s.s3Bucket
            out.s3Region = s.s3Region
            out.s3KeyPrefix = s.s3KeyPrefix
            out.s3AuthenticationType = byRole ? "rolearn" : "accesskey"
            if byRole {
                out.s3RoleArn = s.s3RoleArn
                out.s3ExternalId = externalID
            } else {
                out.s3AccessKeyId = s.s3AccessKeyId
                out.s3SecretAccessKey = s.s3SecretAccessKey
            }
        case "gcs":
            out.url = nil
            out.gcsBucket = s.gcsBucket
            out.gcsKeyPrefix = s.gcsKeyPrefix
            out.gcsScopes = s.gcsScopes ?? ["https://www.googleapis.com/auth/devstorage.read_write"]
            out.gcsCredentials = s.gcsCredentials
        default:
            out.user = s.user
            out.token = s.token
        }
        try await admin.api.setLogStream(kind, out)
    }
}
