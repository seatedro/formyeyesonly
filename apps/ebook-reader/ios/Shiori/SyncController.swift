#if canImport(Darwin)
import CryptoKit
import Foundation
import Observation

@Observable
final class SyncController {
    private struct Link: Codable {
        let bookmark: Data
        let device: UUID
    }

    private let root: URL
    private var linkFile: URL { root.appendingPathComponent("SyncLink.json") }
    private(set) var enabled = false
    private(set) var running = false
    private(set) var status = "Only on this device"
    private(set) var failed = false
    static let explanation = "Choose the same private folder in iCloud Drive on your iPhone and Mac. Shiori will copy all books, covers, notes, shelves and reading settings there and merge both libraries. Anyone with access to the folder can read them. Don’t use a shared folder."

    init(root: URL) {
        self.root = root
        enabled = FileManager.default.fileExists(atPath: linkFile.path)
        if enabled { status = "Waiting to sync" }
    }

    private func problem(_ error: Error) {
        failed = true
        status = error.localizedDescription
    }

    func disconnect() {
        guard !running else { return }
        do {
            try FileManager.default.removeItem(at: linkFile)
            enabled = false
            failed = false
            status = "Only on this device"
        } catch { problem(error) }
    }

    func queue(_ id: String? = nil, everywhere: Bool = false) {
        do {
            var actions = try SyncActions.load(root)
            if let id {
                if everywhere { actions.remove[id] = milliseconds() }
                else { actions.evict.insert(id) }
            } else {
                actions.download = true
                actions.evict.removeAll()
            }
            try actions.save(root)
            status = "Waiting to sync"
        } catch { problem(error) }
    }

    func run(folder: URL? = nil, defaults: Data, canApply: @escaping () -> Bool, reload: @escaping () -> Void, finished: @escaping () -> Void = {}) {
        guard !running, enabled || folder != nil else { return }
        running = true
        failed = false
        status = "Syncing…"
        let root = root, linkFile = linkFile
        DispatchQueue.global(qos: .utility).async {
            let result = Result { () throws -> SyncPass in
                let device: UUID
                let url: URL
                if let folder {
                    device = UUID()
                    url = folder
                } else {
                    let link = try JSONDecoder().decode(Link.self, from: Data(contentsOf: linkFile))
                    device = link.device
                    var stale = false
                    url = try URL(resolvingBookmarkData: link.bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
                    guard !stale else { throw SyncError.access }
                }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                #if os(iOS)
                guard scoped else { throw SyncError.access }
                #endif
                let selected = url.resolvingSymlinksInPath().standardizedFileURL.path + "/"
                let support = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
                guard !selected.hasPrefix(support), !support.hasPrefix(selected) else { throw SyncError.access }
                let pass = try SyncPass(root: root, defaults: defaults, bookID: { epub in
                    #if os(iOS)
                    return try Book(url: epub).info.identity.hash
                    #else
                    return try Publication(epub, includeCover: false).info.identity.hash
                    #endif
                }, coverID: { data in SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() })
                var failure: NSError?
                var outcome: Result<Void, Error>?
                NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &failure) { directory in
                    outcome = Result {
                        if folder != nil {
                            let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                            try SyncPass.register(in: directory, device: device)
                            try JSONEncoder().encode(Link(bookmark: bookmark, device: device)).write(to: linkFile, options: .atomic)
                        }
                        try pass.prepare(folder: directory, device: device) { data in
                            #if os(iOS)
                            guard ReaderSettings(json: data) != nil else { throw SyncError.unsafe }
                            #else
                            let bytes = Array(data)
                            _ = try fetch { book_settings_tidy(bytes, bytes.count, $0, $1, $2) }
                            #endif
                        }
                    }
                }
                if let failure { throw failure }
                guard let outcome else { throw SyncError.access }
                try outcome.get()
                return pass
            }
            DispatchQueue.main.async {
                defer { finished() }
                self.running = false
                self.enabled = FileManager.default.fileExists(atPath: linkFile.path)
                do {
                    let pass = try result.get()
                    guard canApply() else {
                        self.status = "Updates will appear in the library"
                        return
                    }
                    defer { if pass.changed { reload() } }
                    try pass.commit()
                    self.status = "Folder updated at " + Date.now.formatted(date: .omitted, time: .shortened)
                } catch { self.problem(error) }
            }
        }
    }
}
#endif
