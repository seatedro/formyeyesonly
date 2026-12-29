import Foundation
#if os(macOS)
@preconcurrency import AppKit
import Network
#endif

public typealias Wake = @convention(c) () -> Void
private var notify: Wake?
private var desk: Desk?
private var answer = Data()

final class Desk {
    private(set) var store: Store
    let native = Native()
    let canvas = Canvas()
    let fonts = book_fonts_create()
    let isolated: Bool
    var reader: Reader?
    var cards: [Card] = []
    var notice = ""
    var pending: [String] = []
    var looking = false
    var imports = 0
    var frozen = false
    var preferences: URL { store.root.appendingPathComponent("settings.json") }
    #if os(macOS)
    let network = NWPathMonitor()
    lazy var sync = SyncController(root: store.root)
    private var defaults = Data()
    private var reloadPreferences = false
    private var timer: Timer?

    private func synchronize(enable: Bool = false) {
        guard !isolated else { return }
        sync.run(enable: enable, defaults: defaults, canApply: {
            self.reader == nil && self.imports == 0 && !self.frozen
        }, reload: {
            do {
                self.store = try Store(root: self.store.root)
                self.canvas.invalidate()
                self.reloadPreferences = true
            } catch { self.notice = error.localizedDescription }
        }, finished: {
            if enable && self.sync.failed { self.notice = self.sync.status }
            notify?()
        })
    }

    private func syncOptions(book: String?) {
        guard !isolated else { return }
        let alert = NSAlert()
        alert.messageText = "Library Sync"
        if let book, sync.enabled {
            alert.messageText = "Remove this book?"
            alert.informativeText = "Remove only this Mac’s download or remove the book from every synced library on the next sync. iCloud keeps a recovery copy."
            alert.addButton(withTitle: "Remove Download")
            alert.addButton(withTitle: "Remove from All Libraries").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn: sync.queue(book)
            case .alertSecondButtonReturn: sync.queue(book, everywhere: true)
            default: return
            }
            synchronize()
        } else {
            alert.informativeText = SyncController.explanation + "\n\n" + sync.status
            let toggle = CloudSwitch()
            toggle.state = sync.enabled || sync.running ? .on : .off
            toggle.isEnabled = !sync.running && !sync.testing
            toggle.setAccessibilityLabel("Sync with iCloud")
            toggle.target = toggle
            toggle.action = #selector(CloudSwitch.changed)
            let row = NSStackView(views: [NSTextField(labelWithString: "Sync with iCloud"), toggle])
            row.distribution = .equalSpacing
            row.frame = NSRect(x: 0, y: 0, width: 250, height: 30)
            alert.accessoryView = row
            alert.addButton(withTitle: "Done")
            if sync.enabled && !sync.running {
                alert.addButton(withTitle: "Sync Now")
                alert.addButton(withTitle: "Download All Books")
            } else if !sync.enabled && !sync.running && !sync.testing {
                alert.addButton(withTitle: "Test iCloud with Random Code")
            }
            switch alert.runModal() {
            case .alertSecondButtonReturn where !sync.enabled:
                sync.testDelivery {
                    let result = NSAlert()
                    result.messageText = "iCloud Delivery Test"
                    result.informativeText = self.sync.testStatus
                    result.runModal()
                }
            case .alertSecondButtonReturn: synchronize()
            case .alertThirdButtonReturn: sync.queue(); synchronize()
            case .OK:
                if toggle.state == .on { synchronize(enable: true) } else { sync.disconnect() }
            default: break
            }
        }
    }
    #endif

    init() throws {
        let fixture = ProcessInfo.processInfo.environment["SHIORI_TEST_ROOT"]
        isolated = fixture != nil
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        store = try Store(root: fixture.map { URL(fileURLWithPath: $0) } ?? Store.libraryRoot(in: support))
        notice = store.warning
        if isolated, let paths = ProcessInfo.processInfo.environment["SHIORI_SAMPLE"] {
            for path in paths.split(separator: ":") {
                let sample = try Publication(URL(fileURLWithPath: String(path)))
                try store.add(sample.bytes, info: sample.info, cover: sample.cover.flatMap(jpeg), fallback: "Sample")
            }
        }
        #if os(macOS)
        if !isolated {
            network.pathUpdateHandler = { [weak self] path in
                if path.status == .satisfied { DispatchQueue.main.async { self?.enqueue() } }
            }
            network.start(queue: .global(qos: .utility))
        }
        #endif
    }

    func open(_ id: String) throws {
        guard let fonts, let item = store.items.first(where: { $0.id == id }) else { throw Problem.unreadable }
        reader = nil
        var saved: Data?
        var locked = false
        do { saved = try store.marks(id) }
        catch { locked = true; notice = "Notes and progress are read-only. " + error.localizedDescription }
        guard let handle = shiori_open(store.path(id, "book.epub"), id, fonts, saved, locked, { [weak self] data in
            guard let self else { return }
            do { try self.store.save(data, to: self.store.path(id, "marks.json")) }
            catch { self.notice = error.localizedDescription; notify?() }
        }, { [weak self] progress in
            do { try self?.store.change(id) { $0.progress = progress; $0.opened = .now } }
            catch { self?.notice = error.localizedDescription; notify?() }
        }, { _ in notify?() }) else { throw Problem.unreadable }
        reader = Reader(handle: handle, item: item)
    }

    private let queue = DispatchQueue(label: "Shiori.import", qos: .userInitiated)
    func add(_ urls: [URL]) {
        for url in urls {
            imports += 1
            queue.async {
                let result = Result { try Publication(url) }
                let cover = (try? result.get())?.cover.flatMap(jpeg)
                DispatchQueue.main.async {
                    do {
                        let book = try result.get()
                        try self.store.add(book.bytes, info: book.info, cover: cover, fallback: url.deletingPathExtension().lastPathComponent)
                        self.enqueue()
                    } catch { self.notice = error.localizedDescription }
                    self.imports -= 1
                    notify?()
                }
            }
        }
    }

    func enqueue(_ again: String? = nil) {
        guard !isolated else { return }
        if let again {
            pending.removeAll { $0 == again }
            pending.insert(again, at: 0)
        }
        else {
            for item in store.items where !pending.contains(item.id) {
                if item.checked == nil || (item.found == nil && store.lookup(item.id)?.outcome.passing != false) {
                    pending.append(item.id)
                }
            }
        }
        guard !looking, !pending.isEmpty else { return }
        looking = true
        Task { @MainActor in
            defer { looking = false; notify?() }
            var failures = 0
            while !pending.isEmpty {
                let id = pending.removeFirst()
                guard let item = store.items.first(where: { $0.id == id }) else { continue }
                let file = store.path(id, "book.epub")
                let meta = await Task.detached(priority: .utility) { try? Publication(file, includeCover: false).info.metadata }.value
                let code = store.lookup(id)?.code ?? Lookup.newCode()
                var (match, log) = await OpenLibrary.look(title: item.title, author: item.author, isbn: meta?.isbn,
                                                         language: meta?.language ?? "en", code: code)
                if let number = match?.cover {
                    let own = width(try? Data(contentsOf: store.path(id, "cover.jpg")))
                    if own < 250, let data = try? await OpenLibrary.cover(number), width(data) >= 180, width(data) > own,
                       let smaller = jpeg(data), (try? smaller.write(to: store.path(id, "cover-found.jpg"), options: .atomic)) != nil {
                        match?.details.cover = true
                        canvas.invalidate()
                        log.cover = "used"
                    } else { log.cover = "unavailable or not better" }
                }
                try? LookupReport.encoder.encode(log).write(to: store.path(id, "lookup.json"), options: .atomic)
                LookupReport.keep(log, in: store.root.appendingPathComponent("Diagnostics/lookups.json"))
                if log.outcome.passing {
                    failures += 1
                    if failures >= 3 { pending.removeAll(); break }
                } else {
                    do {
                        try store.change(id) {
                            if let match { $0.found = match.details }
                            $0.checked = .now
                        }
                    } catch { notice = error.localizedDescription }
                }
                pending.removeAll { $0 == id }
                notify?()
            }
        }
    }

    func perform(_ req: Request) -> Snapshot {
        var result = Snapshot()
        #if os(macOS)
        result.dark = isolated ? ProcessInfo.processInfo.environment["SHIORI_DARK"] != nil : NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        #endif
        do {
            if req.action == "start" {
                defaults = Data(req.settings.utf8)
                if !isolated {
                    timer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in self?.synchronize() }
                    synchronize()
                }
            }
            if req.action == "start" || reloadPreferences {
                reloadPreferences = false
                if FileManager.default.fileExists(atPath: preferences.path) {
                    frozen = true
                    let data = try store.load(preferences)
                    let bytes = Array(data)
                    let tidy = try fetch { book_settings_tidy(bytes, bytes.count, $0, $1, $2) }
                    result.settings = String(decoding: tidy, as: UTF8.self)
                    frozen = false
                }
            }
            switch req.action {
            case "sync": syncOptions(book: nil)
            case "removeDownload": syncOptions(book: req.id)
            case "pick": if !isolated { add(native.pick()) }
            case "import": add([URL(fileURLWithPath: req.value)])
            case "library", "quit":
                reader = nil
                if req.action == "library" { synchronize() }
            case "open": try open(req.id)
            case "new", "rename", "up", "down", "delete", "toggle":
                try store.edit(req.action, id: req.id, value: req.value)
            case "original": try store.change(req.id) { $0.prefersOwn = !($0.prefersOwn ?? false) }
            case "again": enqueue(req.id)
            case "settle":
                // Pictures wait for what a reader would see a moment later.
                for _ in 0..<500 where isolated && reader.map({ $0.state.searching != 0 || $0.state.book_pages == 0 }) == true { usleep(10_000) }
            default: break
            }
            try reader?.execute(req, native: native)
            if req.action == "settings" {
                guard !frozen else { throw Problem.unsafe }
                try store.save(Data(req.settings.utf8), to: preferences)
            }
        } catch { notice = error.localizedDescription }
        if let reader {
            do { try reader.snapshot(req.panel, &result) } catch { notice = error.localizedDescription }
        } else {
            result.library(store, shelf: req.shelf, series: req.series, detail: req.detail)
            cards = result.cards
        }
        result.notice = notice
        if !isolated {
            result.syncEnabled = sync.enabled
            result.syncLabel = sync.failed ? "Check iCloud" : sync.running ? "Syncing…" : "iCloud Sync"
        }
        result.busy = looking || imports != 0
        notice = ""
        return result
    }
}

@_cdecl("kit_command")
public func command(_ p: UnsafePointer<UInt8>, _ n: Int, _ wake: Wake) -> Int {
    autoreleasepool {
        if notify == nil { notify = wake }
        do {
            if desk == nil { desk = try Desk() }
            let req = try JSONDecoder().decode(Request.self, from: Data(bytes: p, count: n))
            answer = try JSONEncoder().encode(desk!.perform(req))
        } catch {
            var result = Snapshot()
            result.notice = error.localizedDescription
            answer = (try? JSONEncoder().encode(result)) ?? Data()
        }
        return answer.count
    }
}

@_cdecl("kit_answer")
public func readAnswer(_ out: UnsafeMutablePointer<UInt8>, _ capacity: Int) {
    answer.copyBytes(to: out, count: min(answer.count, capacity))
}

@_cdecl("kit_render")
public func render(_ slot: UInt32, _ values: UnsafePointer<Float>, _ count: Int) -> UInt64 {
    guard let desk else { return 0 }
    return autoreleasepool { desk.canvas.draw(slot, params: UnsafeBufferPointer(start: values, count: count), desk: desk) }
}
