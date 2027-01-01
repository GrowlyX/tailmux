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

    /// Moves complete files out of the inbox. tailmux writes ".partial" there;
    /// other hidden files, such as ".env", are ones a device sent.
    static func collect() {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? [] where url.lastPathComponent != ".partial" {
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
        let all = (try? FileManager.default.contentsOfDirectory(at: received, includingPropertiesForKeys: keys)) ?? []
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

    @State private var deleting: URL?

    var body: some View {
        Page(title: "Files", pushed: true) {
            if let error { Pane { Notice(text: error, color: Theme.red).accessibilityIdentifier("files-error") } }
            if !transfers.isEmpty || preparing > 0 {
                Pane("Transfers") {
                    Card {
                        if preparing > 0 {
                            HStack {
                                Text("Preparing…").font(.subheadline).foregroundStyle(Theme.fg2)
                                Spacer()
                                ProgressView().controlSize(.small)
                            }
                            .row()
                        }
                        ForEach(Array(transfers.reversed().enumerated()), id: \.element.id) { i, t in
                            if i > 0 || preparing > 0 { Hairline() }
                            TransferRow(t: t) { cancel(t) }
                        }
                    }
                }
            }
            Pane("Received") {
                Card {
                    ForEach(Array(received.enumerated()), id: \.element) { i, url in
                        if i > 0 { Hairline() }
                        ShareLink(item: url) { ReceivedRow(url: url) }
                            .buttonStyle(.plain)
                            .contextMenu { Button("Delete", systemImage: "trash", role: .destructive) { deleting = url } }
                            .accessibilityIdentifier("received-\(url.lastPathComponent)")
                    }
                    if received.isEmpty { Text("Nothing yet").font(.footnote).foregroundStyle(Theme.fg2).row() }
                }
                note("Also in the Files app, in the tailmux folder." + shielded)
            }
            Pane("Send to") {
                Card {
                    ForEach(Array((targets ?? []).enumerated()), id: \.element) { i, t in
                        if i > 0 { Hairline() }
                        Button { target = t; choosing = true } label: { TargetRow(t: t) }
                            .buttonStyle(.plain)
                            .disabled(!t.online)
                            .accessibilityIdentifier("send-\(t.name).\(t.tailnet)")
                    }
                    if targets == nil { ProgressView().controlSize(.small).row() }
                    if targets?.isEmpty == true {
                        Text(store.offline == nil ? "No devices" : "Turn on the VPN to send files.")
                            .font(.footnote).foregroundStyle(Theme.fg2).row()
                    }
                }
                note("Your own devices, and those a tailnet's policy lets you send files to.")
            }
        }
        .confirmationDialog("Delete \(deleting?.lastPathComponent ?? "")?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { url in
            Button("Delete", role: .destructive) {
                do { try FileManager.default.removeItem(at: url) } catch { self.error = error.localizedDescription }
                received = FileFolders.list()
            }
        }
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

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(Theme.fg2).padding(.horizontal, 9).padding(.bottom, 4)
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
    /// Cancels it, clears it from the list, or asks for it again.
    var act: () -> Void

    private var again: Bool { t.incoming && t.state != "done" && !t.active }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(t.name).font(.subheadline).foregroundStyle(Theme.fg).lineLimit(1).truncationMode(.middle)
                if t.state == "moving" {
                    ProgressView(value: Double(min(t.moved, t.size)), total: Double(max(t.size, 1))).tint(store.color(for: t.tailnet))
                }
                HStack(spacing: 6) {
                    Dot(color: store.color(for: t.tailnet), size: 6)
                    Text(status).font(.caption).foregroundStyle(t.error == nil ? Theme.fg2 : Theme.red)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("transfer-\(t.name)")
            Spacer(minLength: 0)
            Button(again ? "Retry" : t.active ? "Cancel" : "Clear", action: act)
                .buttonStyle(PillButtonStyle(prominent: again))
                .accessibilityLabel("\(again ? "Retry" : t.active ? "Cancel" : "Clear") \(t.name)")
        }
        .row()
    }

    private var status: String {
        if let e = t.error { return e }
        let size = t.size.formatted(.byteCount(style: .file))
        switch (t.state, t.incoming) {
        case ("done", true): return "Received \(size) from \(t.tailnet)"
        case ("done", false): return "Sent \(size) to \(t.device ?? t.tailnet)"
        case ("cancelled", _): return "Cancelled"
        case ("waiting", _): return "Waiting, \(size)"
        case (_, true): return "Receiving \(size) from \(t.tailnet)"
        default: return "Sending \(size) to \(t.device ?? t.tailnet)"
        }
    }
}

private struct ReceivedRow: View {
    var url: URL

    var body: some View {
        HStack(spacing: 10) {
            Text(url.lastPathComponent).font(.subheadline).foregroundStyle(Theme.fg).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                Text(Int64(size).formatted(.byteCount(style: .file))).font(.caption).foregroundStyle(Theme.fg2)
            }
            Image(systemName: "square.and.arrow.up").font(.footnote).foregroundStyle(Theme.fg2)
        }
        .row()
    }
}

private struct TargetRow: View {
    @Environment(Store.self) private var store
    var t: FileTarget

    var body: some View {
        HStack(spacing: 10) {
            OSIcon(os: t.os).foregroundStyle(t.online ? Theme.fg : Theme.fg2)
            Text(t.name).font(.subheadline).foregroundStyle(t.online ? Theme.fg : Theme.fg2)
            Spacer(minLength: 0)
            if !t.online { Text("Offline").font(.caption).foregroundStyle(Theme.fg2) }
            Dot(color: store.color(for: t.tailnet), size: 6)
            Text(t.tailnet).font(.caption).foregroundStyle(Theme.fg2)
        }
        .row()
    }
}
