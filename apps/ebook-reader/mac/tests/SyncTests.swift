import Foundation

@main
struct SyncTests {
    static func main() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let sample = URL(fileURLWithPath: CommandLine.arguments[2])
        let book = try Publication(sample)
        let id = book.info.identity.hash
        let phone = root.appendingPathComponent("phone")
        let mac = root.appendingPathComponent("mac")
        let cloud = root.appendingPathComponent("drive")
        let a = UUID(), b = UUID()
        try fm.createDirectory(at: cloud, withIntermediateDirectories: true)
        try SyncPass.register(in: cloud, device: a)
        try SyncPass.register(in: cloud, device: b)
        let first = try Store(root: phone)
        let second = try Store(root: mac)
        try first.add(book.bytes, info: book.info, cover: Data([1]), fallback: "")
        let item = first.path(id, "item.json")
        let old = """
        {"id":"\(id)","title":"Winter","author":"A Reader","added":800000000.5,"opened":800001000,
        "progress":0.8,"hasCover":true,"ownSeries":"Seasons","ownNumber":4,
        "found":{"title":"Winter Days","author":"Anya Reader","series":"Four Seasons","number":2,
        "about":"A book","cover":true,"source":"/works/OL42W"},"checked":800001200,"prefersOwn":true,"extension":"keep"}
        """
        try Data(old.utf8).write(to: item)
        try Data([2]).write(to: first.path(id, "cover-found.jpg"))
        try Data("private diagnostic".utf8).write(to: first.path(id, "lookup.json"))
        let anchor = Anchor(path: "text.xhtml", section: 0, start: 14, end: 19, before: "", text: "hello", after: "")
        let highlight = Highlight(id: "h", anchor: anchor, color: 2, note: "一\nTwo", tags: ["test"], created: 1, updated: 3)
        let bookmark = Bookmark(id: "b", anchor: anchor, created: 2, updated: 4)
        var marks = Marks(book: book.info.identity, position: Position(anchor: anchor, progress: 0.8, updated: 10), bookmarks: [bookmark], highlights: [highlight])
        let left = first.path(id, "marks.json"), right = second.path(id, "marks.json")
        try JSONEncoder().encode(marks).write(to: left)
        let settings = Data(##"{"version":1,"font_size":21,"margin_left":26,"columns":1,"theme":"Custom","themes":[{"name":"Custom","background":"#ffeeee"}]}"##.utf8)
        let defaults = Data(#"{"version":1,"font_size":18,"margin_left":84,"columns":2,"theme":"Paper","themes":[]}"#.utf8)
        try settings.write(to: phone.appendingPathComponent("settings.json"))
        func prepare(_ device: UUID) throws -> SyncPass {
            let pass = try SyncPass(root: device == a ? phone : mac, defaults: defaults,
                                    bookID: { try Publication($0).info.identity.hash },
                                    coverID: { String(repeating: String($0.first ?? 0), count: 64) })
            try pass.prepare(folder: cloud, device: device)
            return pass
        }
        func sync(_ device: UUID) throws { try prepare(device).commit() }
        func read(_ url: URL) throws -> Marks { try JSONDecoder().decode(Marks.self, from: Data(contentsOf: url)) }
        func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
            if try !condition() { fatalError("Failed line \(line)") }
        }
        func rejected(_ f: () throws -> Void, line: Int = #line) {
            do { try f(); fatalError("Expected refusal at \(line)") } catch {}
        }

        let support = root.appendingPathComponent("support")
        let previous = support.appendingPathComponent(["ro", "seated", "shiori"].joined(separator: "."))
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try fm.copyItem(at: phone, to: previous)
        try fm.createDirectory(at: previous.appendingPathComponent("iCloudState"), withIntermediateDirectories: true)
        let current = try Store.libraryRoot(in: support)
        try check(current.lastPathComponent == "com.seatedro.shiori")
        try check(!fm.fileExists(atPath: current.appendingPathComponent("iCloudState").path))
        try check(read(Store(root: current).path(id, "marks.json")) == marks)
        try fm.removeItem(at: current.appendingPathComponent("settings.json"))
        try check(Store.libraryRoot(in: support) == current)
        try check(!fm.fileExists(atPath: current.appendingPathComponent("settings.json").path))
        try check(Data(contentsOf: previous.appendingPathComponent("settings.json")) == settings)
        print("One-time library copy, opt-out and original library preservation passed")
        try sync(a)
        _ = try prepare(b)
        try check(!fm.fileExists(atPath: right.path))
        try sync(b)
        try sync(a)
        try sync(b)
        let migrated = try Store(root: mac)
        try check(migrated.items.count == 1 && migrated.items[0].series == "Seasons")
        try check(read(right) == marks)
        try check(Data(contentsOf: second.path(id, "book.epub")) == book.bytes)
        try check(Data(contentsOf: second.path(id, "cover-found.jpg")) == Data([2]))
        try check(syncObject(Data(contentsOf: second.path(id, "item.json")))["extension"] as? String == "keep")
        let saved = try syncObject(Data(contentsOf: mac.appendingPathComponent("settings.json")))
        try check(saved["columns"] as? Int == 2 && saved["margin_left"] as? Int == 84 && saved["font_size"] as? Int == 21)
        try check(saved["theme"] as? String == "Custom" && (saved["themes"] as? [SyncObject])?.count == 1)
        try check(!fm.fileExists(atPath: second.path(id, "lookup.json").path))
        try check(fm.contentsOfDirectory(atPath: cloud.path).filter { $0.hasSuffix(".epub") }.count == 1)
        try check(!prepare(a).changed && !prepare(b).changed)
        let copied = root.appendingPathComponent("paired-copy")
        try fm.createDirectory(at: copied, withIntermediateDirectories: true)
        try fm.copyItem(at: phone.appendingPathComponent("Books"), to: copied.appendingPathComponent("Books"))
        let third = UUID()
        try SyncPass.register(in: cloud, device: third)
        let joined = try SyncPass(root: copied, defaults: defaults, bookID: { try Publication($0).info.identity.hash },
                                  coverID: { String(repeating: String($0.first ?? 0), count: 64) })
        try joined.prepare(folder: cloud, device: third)
        try joined.commit()
        try check(Store(root: copied).items.count == 1 && read(Store(root: copied).path(id, "marks.json")) == marks)
        try check(fm.contentsOfDirectory(atPath: cloud.path).filter { $0.hasSuffix(".epub") }.count == 1)
        print("0a77335 → Mac, interrupted download, dedupe, anchor, marks, covers, private layout and no diagnostics passed")

        try migrated.edit("new", id: "", value: "Seasons")
        let shelf = migrated.shelves.visible[0].id
        try sync(b)
        try sync(a)
        let iPhone = try Store(root: phone)
        try iPhone.edit("toggle", id: shelf, value: id)
        let other = String(repeating: "a", count: 64)
        try migrated.edit("toggle", id: shelf, value: other)
        try migrated.edit("rename", id: shelf, value: "Weather")
        var remote = marks
        remote.position?.progress = 0.9
        remote.position?.updated = 20
        remote.highlights[0].note = "Edited on Mac"
        remote.highlights[0].updated = 20
        try JSONEncoder().encode(remote).write(to: right, options: .atomic)
        marks.position?.progress = 0.1
        marks.position?.anchor.start = 1
        marks.position?.updated = 21
        marks.bookmarks[0].deleted = true
        marks.bookmarks[0].updated = 21
        try JSONEncoder().encode(marks).write(to: left, options: .atomic)
        try sync(a)
        try sync(b)
        try sync(a)
        let merged = try read(left)
        try check(merged == read(right) && merged.position == marks.position && merged.bookmarks[0].deleted)
        try check(merged.highlights[0].note == "Edited on Mac")
        let result = try Store(root: phone)
        try check(Set(result.shelves.visible[0].books) == [id, other] && result.shelves.visible[0].name == "Weather")
        try check(result.items[0].progress == 0.1)
        let stale = try prepare(a)
        try Data(contentsOf: left).write(to: left, options: .atomic)
        rejected { try stale.commit() }
        try sync(a)
        print("Concurrent shelf edits, backwards reading, offline note, tombstone and in-flight local edit passed")

        let marker = cloud.appendingPathComponent("Shiori-\(a).json")
        let copy = try Data(contentsOf: marker)
        try fm.removeItem(at: marker)
        rejected { try sync(a) }
        try Data(#"{"version":2,"rows":{}}"#.utf8).write(to: marker)
        rejected { try sync(b) }
        try copy.write(to: marker)
        let voice = second.path(id, "Narration")
        try fm.createDirectory(at: voice, withIntermediateDirectories: true)
        try Data("private narration".utf8).write(to: voice.appendingPathComponent("sample.m4a"))
        try SyncActions(evict: [id]).save(mac)
        try sync(b)
        try sync(b)
        try sync(a)
        try check(Store(root: mac).items.isEmpty && Store(root: phone).items.count == 1)
        try SyncActions(download: true).save(mac)
        let asset = cloud.appendingPathComponent(id + ".epub")
        try Data("damaged".utf8).write(to: asset)
        rejected { try sync(b) }
        try check(Store(root: mac).items.isEmpty)
        try book.bytes.write(to: asset)
        try sync(b)
        try check(read(right) == merged)
        try check(Data(contentsOf: voice.appendingPathComponent("sample.m4a")) == Data("private narration".utf8))
        try check(fm.contentsOfDirectory(atPath: cloud.path).allSatisfy { $0.hasSuffix(".epub") || $0.hasSuffix(".jpg") || $0.hasPrefix("Shiori-") })
        try SyncActions(remove: [id: milliseconds()]).save(phone)
        try sync(a)
        try sync(b)
        try sync(a)
        try check(Store(root: mac).items.isEmpty && Store(root: phone).items.isEmpty)
        try check(Data(contentsOf: asset) == book.bytes && Data(contentsOf: sample) == book.bytes)
        print("Account marker, newer version, removal vs download, damaged asset, retry and recovery passed")

        #if os(macOS)
        let native = root.appendingPathComponent("native")
        let container = native.appendingPathComponent("container")
        try fm.createDirectory(at: container, withIntermediateDirectories: true)
        let source = try Store(root: native.appendingPathComponent("source"))
        let destination = try Store(root: native.appendingPathComponent("destination"))
        try source.add(book.bytes, info: book.info, cover: Data([3]), fallback: "")
        var account: NSString? = "A"
        var requests = 0
        var available = true
        var switchDuringLookup = false
        let legacy = source.root.appendingPathComponent("SyncLink.json")
        try Data("old picker bookmark".utf8).write(to: legacy)
        try SyncActions(remove: [id: 42]).save(source.root)
        func controller(_ store: Store) -> SyncController {
            SyncController(root: store.root, identity: { account }, containerURL: {
                requests += 1
                if switchDuringLookup { account = "B" }
                return available ? container : nil
            })
        }
        func run(_ store: Store, enable: Bool = false, failure: Bool = false) throws {
            let controller = controller(store)
            var completed = false
            controller.run(enable: enable, defaults: defaults, canApply: { true }, reload: {}, finished: { completed = true })
            let end = Date.now.addingTimeInterval(15)
            while !completed && Date.now < end { RunLoop.main.run(until: Date.now.addingTimeInterval(0.05)) }
            if !completed || controller.failed != failure { fatalError(controller.status) }
        }
        let off = controller(source)
        off.run(defaults: defaults, canApply: { true }, reload: {})
        try check(!off.enabled && !off.running && requests == 0)
        try check(SyncController.exchange(code: "123456", phone: true, in: container) {} == nil)
        try check(SyncController.exchange(code: "234567", phone: false, in: container) {} == "123456")
        try check(SyncController.exchange(code: "123456", phone: true, in: container) {} == "234567")
        rejected { _ = try SyncController.exchange(code: "345678", phone: false, in: container) { throw SyncError.account } }
        try check(fm.contentsOfDirectory(atPath: container.path) == ["DeliveryTest-v1"])
        try check(!off.enabled)
        print("Two-way diagnostic codes without library participation passed")
        available = false
        try run(source, enable: true, failure: true)
        try check(!controller(source).enabled)
        available = true
        try run(source, enable: true)
        try run(destination, enable: true)
        try run(source)
        try run(destination)
        try check(Store(root: destination.root).items.map(\.id) == [id])
        try check(Data(contentsOf: legacy) == Data("old picker bookmark".utf8))
        try check(!fm.fileExists(atPath: container.appendingPathComponent("Documents").path))
        let before = requests
        account = nil
        try run(destination, failure: true)
        account = "B"
        try run(source, failure: true)
        try check(requests == before)
        account = "A"
        switchDuringLookup = true
        try run(source, failure: true)
        switchDuringLookup = false
        let link = controller(destination)
        link.disconnect()
        try check(!link.enabled && Store(root: destination.root).items.count == 1)
        try run(destination, enable: true, failure: true)
        account = "A"
        try run(destination, enable: true)
        try check(controller(destination).enabled)
        print("Native private container, legacy opt-out, unavailable build, account isolation, restart and reconnect passed")
        #endif
    }
}
