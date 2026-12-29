import Foundation

typealias Fill = (UnsafeMutablePointer<UInt8>?, Int, UnsafeMutablePointer<UInt64>) -> Int32

func fetch(_ call: Fill) throws -> Data {
    var size: UInt64 = 0
    guard call(nil, 0, &size) == 1 else { throw Problem.unreadable }
    var bytes = [UInt8](repeating: 0, count: Int(size))
    guard call(&bytes, bytes.count, &size) == 1, size <= bytes.count else { throw Problem.unreadable }
    return Data(bytes.prefix(Int(size)))
}

struct Publication {
    let bytes: Data
    let info: BookInfo
    let cover: Data?

    init(_ url: URL, includeCover: Bool = true) throws {
        let data = try Data(contentsOf: url)
        var book: UInt64 = 0
        let status = data.withUnsafeBytes { book_open($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &book) }
        guard status == 1 else { throw status == -5 ? Problem.protected : Problem.unreadable }
        defer { _ = book_close(book) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let model = try decoder.decode(BookInfo.self, from: fetch { book_info(book, $0, $1, $2) })
        let path = Array(model.cover.utf8)
        cover = path.isEmpty || !includeCover ? nil : try? fetch { book_resource(book, path, path.count, $0, $1, $2) }
        info = model
        bytes = data
    }
}

extension BookInfo.Metadata {
    var isbn: String? {
        let digits = identifier.replacingOccurrences(of: "-", with: "")
        return digits.range(of: "97[89][0-9]{10}(?![0-9])", options: .regularExpression).map { String(digits[$0]) }
    }
    var language: String {
        let code = String(languages.first?.prefix(2) ?? "").lowercased()
        return code.count == 2 && code.allSatisfy({ $0.isASCII && $0.isLetter }) ? code : "en"
    }
}
