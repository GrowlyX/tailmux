import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct FileTransfer: Decodable, Identifiable {
    var id: Int
    var tailnet: String
    var name: String
    var device: String?
    var incoming: Bool
    var size: Int64
    var moved: Int64
    var state: String
    var error: String?

    var active: Bool { state == "waiting" || state == "moving" }
}

struct FileTarget: Decodable, Identifiable, Hashable {
    var tailnet: String
    var id: String
    var name: String
    var os: String?
    var online: Bool
}

struct FilesResponse: Decodable {
    struct Waiting: Decodable { var tailnet: String; var name: String; var size: Int64 }
    var waiting: [Waiting]
    var transfers: [FileTransfer]
}

/// The folders tailmux and the app pass files through (files.go), and where
/// received files end up: the app's Documents, which the Files app shows.
enum FileFolders {
    static var inbox: URL { Shared.container.appendingPathComponent("inbox", isDirectory: true) }
    static var outbox: URL { Shared.container.appendingPathComponent("outbox", isDirectory: true) }
    static var received: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// Moves complete files out of the inbox. tailmux writes ".partial" there.
    static func collect() {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
            var to = received.appendingPathComponent(url.lastPathComponent)
            let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
            var n = 2
            while fm.fileExists(atPath: to.path) {
                to = received.appendingPathComponent("\(base) (\(n))" + (ext.isEmpty ? "" : "." + ext))
                n += 1
            }
            try? fm.moveItem(at: url, to: to)
        }
    }

    /// Received files, newest first.
    static func list() -> [URL] {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .isRegularFileKey]
        let all = (try? FileManager.default.contentsOfDirectory(at: received, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        let dated = all.compactMap { url -> (URL, Date)? in
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { return nil }
            return (url, v.addedToDirectoryDate ?? .distantPast)
        }
        return dated.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Copies a file to a folder of its own in the outbox and returns its path there.
    static func queue(_ url: URL) throws -> String {
        let folder = UUID().uuidString
        let dir = outbox.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.copyItem(at: url, to: dir.appendingPathComponent(url.lastPathComponent))
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return folder + "/" + url.lastPathComponent
    }
}

/// A picked photo or video, already copied to the outbox.
struct QueuedPhoto: Transferable {
    var path: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { QueuedPhoto(path: try FileFolders.queue($0.file)) }
        FileRepresentation(importedContentType: .image) { QueuedPhoto(path: try FileFolders.queue($0.file)) }
    }
}

/// Taildrop: sends files to other devices and shows what they sent here.
struct FilesView: View {
    @Environment(Store.self) private var store
    @State private var targets: [FileTarget]?
    @State private var transfers: [FileTransfer] = []
    @State private var received: [URL] = []
    @State private var target: FileTarget?
    @State private var choosing = false
    @State private var pickingFiles = false
    @State private var pickingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var preparing = 0
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).accessibilityIdentifier("files-error") }
            if !transfers.isEmpty || preparing > 0 {
                Section("Transfers") {
                    if preparing > 0 { HStack { Text("Preparing…"); Spacer(); ProgressView() } }
                    ForEach(transfers.reversed()) { t in
                        TransferRow(t: t).swipeActions {
                            if t.incoming && t.state != "done" && !t.active {
                                Button("Try again") { cancel(t) }.tint(.accentColor)
                            } else {
                                Button(t.active ? "Cancel" : "Clear", role: .destructive) { cancel(t) }
                            }
                        }
                    }
                }
            }
            Section {
                ForEach(received, id: \.self) { url in
                    ShareLink(item: url) { ReceivedRow(url: url) }
                        .accessibilityIdentifier("received-\(url.lastPathComponent)")
                }
                .onDelete { idx in
                    for i in idx { try? FileManager.default.removeItem(at: received[i]) }
                    received = FileFolders.list()
                }
                if received.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
            } header: {
                Text("Received")
            } footer: {
                Text("Also in the Files app, in the tailmux folder." + shielded)
            }
            Section {
                ForEach(targets ?? []) { t in
                    Button { target = t; choosing = true } label: { TargetRow(t: t) }
                        .disabled(!t.online)
                        .accessibilityIdentifier("send-\(t.name).\(t.tailnet)")
                }
                if targets == nil { ProgressView() }
                if targets?.isEmpty == true {
                    Text(store.offline == nil ? "No devices" : "Turn on the VPN to send files.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Send to")
            } footer: {
                Text("Your own devices, and those a tailnet's policy lets you send files to.")
            }
        }
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Send to \(target?.name ?? "")", isPresented: $choosing, titleVisibility: .visible) {
            Button("Photos and videos") { pickingPhotos = true }
            Button("Files") { pickingFiles = true }
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, preferredItemEncoding: .current)
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            guard let target else { return }
            switch result {
            case .success(let urls):
                for url in urls { send(to: target) { try await Task.detached { try FileFolders.queue(url) }.value } }
            case .failure(let e): error = e.localizedDescription
            }
        }
        .onChange(of: photos) { _, items in
            guard !items.isEmpty, let target else { return }
            photos = []
            for item in items {
                send(to: target) {
                    guard let p = try await item.loadTransferable(type: QueuedPhoto.self) else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    return p.path
                }
            }
        }
        .task {
            for tick in 0... {
                await refresh(targets: tick % 5 == 0)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
        }
    }

    private var shielded: String {
        let names = PhoneConfig.records.filter { $0["shields_up"] as? Bool == true }.compactMap { $0["name"] as? String }
        return names.isEmpty ? "" : " Shields Up keeps \(names.formatted()) from sending files here."
    }

    private func refresh(targets withTargets: Bool) async {
        // What has arrived is here whether or not tailmux runs.
        await Task.detached { FileFolders.collect() }.value
        received = FileFolders.list()
        guard let r = try? await store.api.get("files", as: FilesResponse.self) else {
            transfers = []
            targets = []
            return
        }
        if !r.waiting.isEmpty { _ = try? await store.api.send("POST", "files/collect") }
        transfers = r.transfers
        store.waitingFiles = 0
        if withTargets, let t = try? await store.api.get("file-targets", as: [FileTarget].self) {
            targets = t.sorted { ($0.online ? 0 : 1, $0.tailnet, $0.name) < ($1.online ? 0 : 1, $1.tailnet, $1.name) }
        }
    }

    private func send(to t: FileTarget, _ queue: @escaping () async throws -> String) {
        error = nil
        preparing += 1
        Task {
            defer { preparing -= 1 }
            do {
                let file = try await queue()
                do {
                    try await store.api.send("POST", "files/send", json: ["tailnet": t.tailnet, "id": t.id, "device": t.name, "file": file])
                } catch {
                    try? FileManager.default.removeItem(at: FileFolders.outbox.appendingPathComponent(file).deletingLastPathComponent())
                    throw error
                }
                await refresh(targets: false)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func cancel(_ t: FileTransfer) {
        Task {
            _ = try? await store.api.send("POST", "files/cancel", json: ["id": t.id])
            await refresh(targets: false)
        }
    }
}

private struct TransferRow: View {
    @Environment(Store.self) private var store
    var t: FileTransfer

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(t.name).lineLimit(1).truncationMode(.middle)
            if t.state == "moving" { ProgressView(value: Double(min(t.moved, t.size)), total: Double(max(t.size, 1))) }
            HStack(spacing: 6) {
                Circle().fill(store.color(for: t.tailnet)).frame(width: 7, height: 7)
                Text(status).font(.caption).foregroundStyle(t.error == nil ? Color.secondary : Color.red)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("transfer-\(t.name)")
    }

    private var status: String {
        if let e = t.error { return t.incoming ? e + ". Swipe to try again." : e }
        let size = t.size.formatted(.byteCount(style: .file))
        switch (t.state, t.incoming) {
        case ("done", true): return "Received \(size) from \(t.tailnet)"
        case ("done", false): return "Sent \(size) to \(t.device ?? t.tailnet)"
        case ("cancelled", _): return "Cancelled. Swipe to receive it after all."
        case ("waiting", _): return "Waiting, \(size)"
        case (_, true): return "Receiving \(size) from \(t.tailnet)"
        default: return "Sending \(size) to \(t.device ?? t.tailnet)"
        }
    }
}

private struct ReceivedRow: View {
    var url: URL

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(url.lastPathComponent).foregroundStyle(Color.primary).lineLimit(1).truncationMode(.middle)
                if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    Text(Int64(size).formatted(.byteCount(style: .file))).font(.caption).foregroundStyle(Color.secondary)
                }
            }
            Spacer()
            Image(systemName: "square.and.arrow.up")
        }
    }
}

private struct TargetRow: View {
    @Environment(Store.self) private var store
    var t: FileTarget

    var body: some View {
        HStack {
            Circle().fill(store.color(for: t.tailnet)).frame(width: 8, height: 8)
            Text(t.name).foregroundStyle(t.online ? Color.primary : Color.secondary)
            Spacer()
            Text([t.tailnet, t.online ? t.os : "Offline"].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Color.secondary)
        }
    }
}
