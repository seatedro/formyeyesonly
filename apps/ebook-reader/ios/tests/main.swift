import Foundation

// Checks lookups against made-up answers: scripts/test-lookups.sh, on a Mac.

final class Fake: URLProtocol {
    nonisolated(unsafe) static var answers: [(Int, String)] = []
    nonisolated(unsafe) static var asked: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Fake.asked.append(request.url!.absoluteString)
        let (status, body) = Fake.answers.isEmpty ? (200, #"{"docs":[]}"#) : Fake.answers.removeFirst()
        if status < 0 { client?.urlProtocol(self, didFailWithError: URLError(URLError.Code(rawValue: status))); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

func docs(_ books: (String, String)...) -> (Int, String) {
    (200, "{\"docs\":[" + books.map { #"{"key":"/works/OL1W","title":"\#($0.0)","author_name":["\#($0.1)"]}"# }.joined(separator: ",") + "]}")
}

nonisolated(unsafe) var bad = 0
func check(_ what: String, _ ok: Bool, _ got: Any = "") { print(ok ? "ok   \(what)" : "FAIL \(what): \(got)"); if !ok { bad += 1 } }

@discardableResult
func look(_ title: String, _ author: String, isbn: String? = nil, _ answers: (Int, String)...) async -> (match: OpenLibrary.Match?, lookup: Lookup) {
    Fake.answers = answers
    Fake.asked = []
    return await OpenLibrary.look(title: title, author: author, isbn: isbn, language: "en", code: "TESTS")
}

URLProtocol.registerClass(Fake.self)
let title = "Zephyrine Quarry", author = "Odalys Brankovich", isbn = "9780000000002"
var all: [Lookup] = []

var r = await look(title, author, docs((title, author)))
check("a sure match is found", r.match?.details.title == title && r.lookup.outcome == .found && r.lookup.steps[0].candidates[0].chosen, r); all.append(r.lookup)

r = await look(title, author)
check("no answer to a title is nothing", r.match == nil && r.lookup.outcome == .nothing, r); all.append(r.lookup)

r = await look(title, author, docs((title, "Someone Else")))
check("another author is refused", r.match == nil && r.lookup.outcome == .unsure && r.lookup.steps[0].candidates == [.init(title: 1, sameTitle: true, author: .different)], r); all.append(r.lookup)

r = await look(title, author, docs((title, "Kim Brankovich")))
check("only the surname isn't enough", r.lookup.outcome == .unsure && r.lookup.steps[0].candidates[0].author == .sameSurnameOnly, r); all.append(r.lookup)

r = await look(title, author, docs(("Zephyrine Harbour", author)))
check("another title is refused, with its likeness", r.lookup.outcome == .unsure && r.lookup.steps[0].candidates[0].title == 0.33, r); all.append(r.lookup)

for status in [400, 429, 500, 503] {
    r = await look(title, author, (status, "no"))
    check("error \(status) is asked about again", r.lookup.outcome == .refused && r.lookup.outcome.passing && r.lookup.steps[0].result == "http \(status)", r); all.append(r.lookup)
}

r = await look(title, author, isbn: isbn, (500, "no"), docs((title, author)))
check("a failed ISBN falls back to the title", r.lookup.outcome == .found && r.lookup.steps.map(\.by) == ["isbn", "title 1"], r); all.append(r.lookup)

r = await look(title, author, isbn: isbn, (500, "no"))
check("a failed step isn't taken for nothing", r.lookup.outcome == .refused, r); all.append(r.lookup)

r = await look(title, author, isbn: isbn, (-1009, ""))
check("no connection stops at once", r.lookup.outcome == .unreachable && r.lookup.steps.count == 1 && r.lookup.steps[0].result == "network -1009", r); all.append(r.lookup)

r = await look(title, author, (200, "<html>"))
check("an answer that isn't one", r.lookup.outcome == .refused && r.lookup.steps[0].result == "unreadable", r); all.append(r.lookup)

r = await look(title, "")
check("a file without an author isn't asked about", r.lookup.outcome == .unnamed && Fake.asked.isEmpty, r); all.append(r.lookup)

r = await look("Harbour Cycle 02 - \(title) (Retail)", author, docs(), docs(), docs((title, author)))
check("a buried title is found by its part", r.lookup.outcome == .found && r.lookup.steps.count == 3 && r.lookup.question.brackets, r); all.append(r.lookup)

// The report

let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID())/lookups.json")
for (i, var lookup) in all.enumerated() { lookup.code = "C\(i)"; LookupReport.keep(lookup, in: file) }
let text = try String(contentsOf: file, encoding: .utf8).lowercased()
let secrets = [title, author, "someone", "harbour", "retail", isbn, "/works", "openlibrary"].flatMap { $0.lowercased().split(separator: " ") }
check("the report holds none of the words", !secrets.contains { text.contains($0) }, text)
check("the report reads back", LookupReport.read(file).count == all.count)
for i in 0..<200 { var l = all[i % 2]; l.code = "D\(i)"; LookupReport.keep(l, in: file) }
let kept = LookupReport.read(file), size = try Data(contentsOf: file).count
check("the report is bounded, and keeps failures", kept.count == LookupReport.most && !kept.contains { $0.outcome == .found && $0.code != "D199" && $0.code != "D198" }, kept.map(\.code))
check("the report is small", size < 100_000, size)
LookupReport.forget("D199", in: file)
check("a removed book leaves the report", !LookupReport.read(file).contains { $0.code == "D199" })
try? FileManager.default.removeItem(at: file.deletingLastPathComponent())

print(bad == 0 ? "All passed" : "\(bad) failed")
exit(bad == 0 ? 0 : 1)
