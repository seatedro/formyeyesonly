import Foundation

let clock = ISO8601DateFormatter().date(from:"2027-04-02T15:00:00Z")!
let itinerary = """
BA286 SFO → LHR 2027-06-15 19:20 13:45 +1
BA456 LHR → CDG 2027-06-16 14:55 2027-06-16 17:00
"""
func message(_ id: String, _ subject: String, _ text: String, trusted: Bool = true) -> MailCandidate {
    MailCandidate(id:id,received:clock,subject:subject,text:text,authenticated:trusted)
}

var saved = [Flight]()
var sync = MailSync()
let first = message("1","Flight confirmation",itinerary)
let duplicate = message("2","Your ticket receipt",itinerary)
let promo = message("3","Hotel reservation confirmed","A room for two.")
sync.apply([first,duplicate,promo],to:&saved,at:clock)
precondition(saved.count == 2 && sync.added == 2 && sync.reviews.isEmpty)
precondition(saved.allSatisfy { $0.callsign == nil })
let before = saved.map(\.id)
sync.apply([first,duplicate],to:&saved,at:clock)
precondition(saved.map(\.id) == before && sync.added == 0)
let change = message("4","Flight schedule change","BA286 SFO → LHR 2027-06-15 20:20 14:45 +1")
let cancel = message("5","Flight cancelled","Your flight BA 456 has been cancelled.")
let warning = message("6","Flight confirmation","AA102 JFK-LAX 2027-08-12 07:00 10:00")
let spoof = message("7","Flight confirmation","Private Passenger\nAA123 LAX-HND 2027-08-13 07:00 12:00 +1",trusted:false)
let expired = message("8","Flight confirmation","AA130 JFK-LAX 2026-08-09 07:00 2026-08-09 10:30")
sync.apply([change,cancel,warning,spoof,expired],to:&saved,at:clock)
precondition(saved.map(\.id) == before && sync.reviews.count == 4)
precondition(sync.reviews.first { $0.reason == .changed }?.original?.number == "BA286")
precondition(sync.reviews.first { $0.reason == .cancelled }?.original?.number == "BA456")
precondition(sync.reviews.filter { $0.reason == .uncertain }.count == 2)
let persisted = try JSONEncoder().encode(sync)
precondition(!String(decoding:persisted,as:UTF8.self).contains("Private Passenger"))
var restored = try JSONDecoder().decode(MailSync.self,from:persisted)
restored.apply([change,cancel,warning,spoof],to:&saved,at:clock)
precondition(restored.reviews.count == 4 && saved.count == 2)
print("Inbox reconciliation checks passed")

#if canImport(Security)
final class FakeGmail: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        precondition(url.host == "gmail.googleapis.com" && request.httpMethod == "GET")
        precondition(request.value(forHTTPHeaderField:"Authorization") == "Bearer synthetic")
        let json: [String:Any]
        if url.lastPathComponent == "messages" {
            let query = URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!
            precondition(query.contains { $0.name == "q" && $0.value!.contains("after:") })
            if query.contains(where:{ $0.name == "pageToken" && $0.value == "second" }) {
                json = ["messages":[["id":"fresh"]]]
            } else {
                json = ["messages":[["id":"known"]],"nextPageToken":"second"]
            }
        } else {
            precondition(url.lastPathComponent == "fresh")
            let html = "<div>BA286 SFO to LHR 2027-06-15 19:20 13:45 +1</div>"
            let htmlData = Data(html.utf8).base64EncodedString().replacingOccurrences(of:"=",with:"")
            json = ["internalDate":"1800000000000","payload":[
                "mimeType":"text/html","headers":[["name":"Subject","value":"Flight confirmation"],
                    ["name":"Authentication-Results","value":"mx.google.com; dmarc=pass"]],
                "body":["size":html.count,"data":htmlData]
            ]]
        }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:nil)!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:json))
        client?.urlProtocolDidFinishLoading(self)
    }
}

let configuration = URLSessionConfiguration.ephemeral
configuration.protocolClasses = [FakeGmail.self]
let api = GmailAPI(access:"synthetic",session:URLSession(configuration:configuration))
let page = try await api.fetch(since:clock,excluding:["known"])
precondition(page.count == 1 && page.first?.bookings.first?.flight.number == "BA286" && page.first?.confident == true)
print("Synthetic Gmail pagination, query and decoding checks passed")
#endif
