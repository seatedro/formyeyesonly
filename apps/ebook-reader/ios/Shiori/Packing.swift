import Foundation
import zlib

/// Apple Books keeps EPUBs unpacked, as folders. This packs one into the single file that an EPUB normally is.
/// The same folder always gives the same file.
func pack(_ folder: URL, to file: URL) throws {
    let files = FileManager.default, base = folder.standardizedFileURL.resolvingSymlinksInPath().path + "/"
    var names: [String] = []
    if let all = files.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) {
        for case let url as URL in all where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            if path.hasPrefix(base), !path.hasSuffix("/.DS_Store") { names.append(String(path.dropFirst(base.count))) }
        }
    }
    // An EPUB has its mimetype first.
    names.sort { ($0 == "mimetype" ? 0 : 1, $0) < ($1 == "mimetype" ? 0 : 1, $1) }
    guard names.contains("META-INF/container.xml"), names.count < 65535 else { throw EngineError.notAnEpub }

    files.createFile(atPath: file.path, contents: nil)
    let out = try FileHandle(forWritingTo: file)
    defer { try? out.close() }
    var directory = Data(), offset = 0
    for name in names {
        try autoreleasepool {
            let content = try Data(contentsOf: folder.appending(path: name), options: .mappedIfSafe)
            guard offset + content.count < Int(UInt32.max) - 1_000_000 else { throw EngineError.tooLarge }
            let sum = content.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))) }
            let title = Data(name.precomposedStringWithCanonicalMapping.utf8)
            // Version 2.0, names in UTF-8, not compressed, 1 January 1980.
            var common = Data()
            for v in [20, 0x0800, 0, 0, 0x21] as [UInt16] { common.add(v) }
            for v in [sum, UInt32(content.count), UInt32(content.count)] { common.add(v) }
            common.add(UInt16(title.count))
            common.add(UInt16(0))
            var head = Data()
            head.add(UInt32(0x0403_4b50))
            head += common + title
            try out.write(contentsOf: head)
            try out.write(contentsOf: content)
            directory.add(UInt32(0x0201_4b50))
            directory.add(UInt16(20))
            directory += common
            for v in [0, 0, 0] as [UInt16] { directory.add(v) }
            directory.add(UInt32(0))
            directory.add(UInt32(offset))
            directory += title
            offset += head.count + content.count
        }
    }
    var end = Data()
    end.add(UInt32(0x0605_4b50))
    for v in [0, 0, UInt16(names.count), UInt16(names.count)] as [UInt16] { end.add(v) }
    end.add(UInt32(directory.count))
    end.add(UInt32(offset))
    end.add(UInt16(0))
    try out.write(contentsOf: directory + end)
}

private extension Data {
    mutating func add<T: FixedWidthInteger>(_ value: T) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
