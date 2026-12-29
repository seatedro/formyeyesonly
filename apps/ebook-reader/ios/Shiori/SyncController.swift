#if canImport(Darwin)
import CryptoKit
import Foundation
import Observation

@Observable
final class SyncController {
    static let container = "iCloud.com.seatedro.shiori"
    typealias Identity = NSCoding & NSCopying & NSObjectProtocol

    private struct Link: Codable {
        let account: Data
        let device: UUID
        var enabled: Bool

        func check(_ identity: Identity?) throws {
            guard let identity else { throw SyncError.unavailable }
            if try NSKeyedArchiver.archivedData(withRootObject: identity, requiringSecureCoding: false) == account { return }
            let classes: [AnyClass] = [type(of: identity as AnyObject), NSData.self, NSString.self, NSUUID.self, NSNumber.self]
            if identity is NSSecureCoding, let saved = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: classes, from: account),
               identity.isEqual(saved) { return }
            throw SyncError.account
        }
    }

    private let root: URL
    private let identity: () -> Identity?
    private let containerURL: () -> URL?
    private var state: URL { root.appendingPathComponent("iCloudState") }
    private var linkFile: URL { state.appendingPathComponent("Account.json") }
    @ObservationIgnored private var observer: NSObjectProtocol?
    private(set) var enabled = false
    private(set) var running = false
    private(set) var status = "Only on this device"
    private(set) var failed = false
    private(set) var testing = false
    private(set) var testStatus = ""
    private var testCode: String?
    static let explanation = "Merge your books, reading position, notes, shelves and reading settings across devices using the same Apple Account. Downloads stay on this device when sync is off."

    init(root: URL, identity: @escaping () -> Identity? = { FileManager.default.ubiquityIdentityToken },
         containerURL: @escaping () -> URL? = { FileManager.default.url(forUbiquityContainerIdentifier: SyncController.container) }) {
        self.root = root
        self.identity = identity
        self.containerURL = containerURL
        enabled = (try? readLink()?.enabled) == true
        if enabled { status = "Waiting to sync" }
        observer = NotificationCenter.default.addObserver(forName: .NSUbiquityIdentityDidChange, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.enabled else { return }
            do { try self.readLink()?.check(self.identity()) }
            catch { self.problem(error) }
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    private func readLink() throws -> Link? {
        guard FileManager.default.fileExists(atPath: linkFile.path) else { return nil }
        return try JSONDecoder().decode(Link.self, from: Data(contentsOf: linkFile))
    }

    private func problem(_ error: Error) {
        failed = true
        status = error.localizedDescription
    }

    func testDelivery(finished: @escaping () -> Void = {}) {
        guard !enabled, !running, !testing else { return }
        testing = true
        testStatus = "Checking iCloud…"
        let code = testCode ?? String(Int.random(in: 100000...999999))
        testCode = code
        let identity = identity, containerURL = containerURL
        DispatchQueue.global(qos: .utility).async {
            let result = Result { () throws -> String in
                guard let account = identity(), let container = containerURL() else { throw SyncError.unavailable }
                #if os(iOS)
                let phone = true
                #else
                let phone = false
                #endif
                let other = try Self.exchange(code: code, phone: phone, in: container) {
                    guard account.isEqual(identity()) else { throw SyncError.account }
                }
                return "This device: \(code)\nOther device: \(other ?? "Waiting…")\nCompare both codes on both devices."
            }
            DispatchQueue.main.async {
                self.testing = false
                do { self.testStatus = try result.get() }
                catch { self.testStatus = error.localizedDescription }
                finished()
            }
        }
    }

    static func exchange(code: String, phone: Bool, in container: URL, check: () throws -> Void) throws -> String? {
        let folder = container.appendingPathComponent("DeliveryTest-v1", isDirectory: true)
        var failure: NSError?
        var outcome: Result<String?, Error>?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: .forMerging, error: &failure) { directory in
            outcome = Result {
                try check()
                let fm = FileManager.default
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                let local = directory.appendingPathComponent(phone ? "phone.txt" : "mac.txt")
                let remote = directory.appendingPathComponent(phone ? "mac.txt" : "phone.txt")
                try Data(code.utf8).write(to: local, options: .atomic)
                guard fm.fileExists(atPath: remote.path) else { return nil }
                let info = try remote.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                                                .ubiquitousItemHasUnresolvedConflictsKey, .isRegularFileKey])
                guard info.ubiquitousItemHasUnresolvedConflicts != true else { throw SyncError.unsafe }
                if info.isUbiquitousItem == true && info.ubiquitousItemDownloadingStatus != .current {
                    try fm.startDownloadingUbiquitousItem(at: remote)
                    return nil
                }
                guard info.isRegularFile == true else { throw SyncError.unsafe }
                let file = try FileHandle(forReadingFrom: remote)
                defer { try? file.close() }
                guard let bytes = try file.read(upToCount: 7), bytes.count == 6,
                      bytes.allSatisfy({ (48...57).contains($0) }) else { throw SyncError.unsafe }
                try check()
                return String(decoding: bytes, as: UTF8.self)
            }
        }
        if let failure { throw failure }
        guard let outcome else { throw SyncError.access }
        return try outcome.get()
    }

    func disconnect() {
        guard !running else { return }
        do {
            if var link = try readLink() {
                link.enabled = false
                try JSONEncoder().encode(link).write(to: linkFile, options: .atomic)
            }
            enabled = false
            failed = false
            status = "Only on this device"
        } catch { problem(error) }
    }

    func queue(_ id: String? = nil, everywhere: Bool = false) {
        guard enabled else { return }
        do {
            var actions = try SyncActions.load(state)
            if let id {
                if everywhere { actions.remove[id] = milliseconds() }
                else { actions.evict.insert(id) }
            } else {
                actions.download = true
                actions.evict.removeAll()
            }
            try actions.save(state)
            status = "Waiting to sync"
        } catch { problem(error) }
    }

    func run(enable: Bool = false, defaults: Data, canApply: @escaping () -> Bool, reload: @escaping () -> Void, finished: @escaping () -> Void = {}) {
        guard !running, !testing, enabled || enable else { return }
        running = true
        failed = false
        status = "Syncing…"
        let root = root, state = state, linkFile = linkFile, identity = identity, containerURL = containerURL
        DispatchQueue.global(qos: .utility).async {
            let result = Result { () throws -> SyncPass in
                guard let account = identity() else { throw SyncError.unavailable }
                let saved = try self.readLink()
                guard enable || saved?.enabled == true else { throw SyncError.access }
                try saved?.check(account)
                guard let container = containerURL() else { throw SyncError.unavailable }
                let url = container.appendingPathComponent("Library-v1", isDirectory: true)
                let device = saved?.device ?? UUID()
                let check = {
                    guard account.isEqual(identity()) else { throw SyncError.account }
                }
                try check()
                let pass = try SyncPass(root: root, state: state, defaults: defaults, bookID: { epub in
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
                        try check()
                        if enable {
                            if saved == nil {
                                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                                try SyncPass.register(in: directory, device: device)
                            }
                            var local = state
                            try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
                            var values = URLResourceValues()
                            values.isExcludedFromBackup = true
                            try local.setResourceValues(values)
                            let bytes = try NSKeyedArchiver.archivedData(withRootObject: account, requiringSecureCoding: false)
                            let link = Link(account: bytes, device: device, enabled: true)
                            try check()
                            try JSONEncoder().encode(link).write(to: linkFile, options: .atomic)
                        }
                        try pass.prepare(folder: directory, device: device, checkAccount: check) { data in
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
                self.enabled = (try? self.readLink()?.enabled) == true
                do {
                    let pass = try result.get()
                    guard let link = try self.readLink(), link.enabled else { throw SyncError.access }
                    try link.check(identity())
                    guard canApply() else {
                        self.status = "Updates will appear in the library"
                        return
                    }
                    defer { if pass.changed { reload() } }
                    try pass.commit()
                    self.status = "Last checked at " + Date.now.formatted(date: .omitted, time: .shortened)
                } catch { self.problem(error) }
            }
        }
    }
}
#endif
