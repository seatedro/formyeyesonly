import Foundation
#if canImport(PDFKit)
import PDFKit
#endif

enum Receipt {
    static let limit = 10_000_000

    static func read(_ url: URL) -> [Booking] {
        #if canImport(Darwin)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #endif
        guard let handle = try? FileHandle(forReadingFrom:url) else { return [] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount:limit+1) else { return [] }
        return read(data)
    }

    static func read(_ data: Data) -> [Booking] {
        guard data.count <= limit else { return [] }
        #if canImport(PDFKit)
        if data.starts(with:"%PDF-".utf8) {
            guard let pdf = PDFDocument(data:data), !pdf.isLocked, pdf.pageCount <= 40 else { return [] }
            return Booking.parse(pdf.string ?? "")
        }
        #endif
        let message = String(decoding:data, as:UTF8.self).replacingOccurrences(of:"\r\n",with:"\n")
        return Booking.parse(body(message, depth:0))
    }

    private static func body(_ part: String, depth: Int) -> String {
        guard depth < 6 else { return "" }
        guard let divider = part.range(of:"\n\n"),
              part[..<divider.lowerBound].range(of:#"(?im)^(from|subject|mime-version|content-type|content-transfer-encoding):"#,options:.regularExpression) != nil
        else { return part }
        let header = String(part[..<divider.lowerBound]).replacingOccurrences(of:#"\n[ \t]+"#,with:" ",options:.regularExpression)
        let content = String(part[divider.upperBound...])
        let lower = header.lowercased()
        if lower.contains("content-disposition: attachment") { return "" }
        if lower.contains("content-type: multipart/") {
            guard let field = header.hits(#"(?i)\bboundary\s*=\s*(?:"[^"]+"|[^\s;]+)"#).first,
                  let boundary = field.split(separator:"=",maxSplits:1).last?.trimmingCharacters(in:CharacterSet(charactersIn:" \"\t")),
                  !boundary.isEmpty else { return "" }
            let pieces = content.components(separatedBy:"--"+boundary)
            guard pieces.count <= 200 else { return "" }
            let bodies = pieces.dropFirst().prefix(while:{ !$0.hasPrefix("--") }).map {
                body($0.trimmingCharacters(in:.newlines),depth:depth+1)
            }
            if lower.contains("multipart/alternative") {
                return bodies.first(where:{ !Booking.parse($0).isEmpty }) ?? bodies.first ?? ""
            }
            return bodies.joined(separator:"\n")
        }
        guard !lower.contains("content-type:") || lower.contains("content-type: text/") else { return "" }
        var text = content
        if lower.contains("content-transfer-encoding: base64") {
            guard let decoded = Data(base64Encoded:content,options:.ignoreUnknownCharacters) else { return "" }
            text = String(decoding:decoded,as:UTF8.self)
        } else if lower.contains("content-transfer-encoding: quoted-printable") {
            let bytes = Array(content.replacingOccurrences(of:"=\n",with:"").utf8)
            var output = [UInt8]()
            var i = 0
            while i < bytes.count {
                if bytes[i] == 61, i+2 < bytes.count,
                   let byte = UInt8(String(decoding:bytes[i+1...i+2],as:UTF8.self), radix:16) {
                    output.append(byte)
                    i += 3
                } else {
                    output.append(bytes[i])
                    i += 1
                }
            }
            text = String(decoding:output,as:UTF8.self)
        }
        guard lower.contains("content-type: text/html"), text.utf8.count <= 500_000 else { return text }
        return html(text)
    }

    static func html(_ text: String) -> String {
        return text.replacingOccurrences(of:#"(?is)<(style|script)\b.*?</\1>"#,with:" ",options:.regularExpression)
            .replacingOccurrences(of:#"<[^>]*>"#,with:" ",options:.regularExpression)
            .replacingOccurrences(of:#"(?i)&(nbsp|#160);"#,with:" ",options:.regularExpression)
            .replacingOccurrences(of:"&rarr;",with:"→")
    }
}
