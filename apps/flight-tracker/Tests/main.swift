import Foundation

let start = Date(timeIntervalSince1970: 1_800_000_000)
let flight = Flight(id: UUID(), number: "EX24", origin: "AAA", destination: "BBB",
                    departure: start, arrival: start.addingTimeInterval(7200))
precondition(flight.isValid)
precondition(flight.progress(at: start.addingTimeInterval(-60)) == 0)
precondition(flight.progress(at: start.addingTimeInterval(1800)) == 0.25)
precondition(flight.progress(at: start.addingTimeInterval(8000)) == 1)
precondition(flight.status(at: start.addingTimeInterval(-61)) == "In 2 min")
precondition(flight.status(at: start.addingTimeInterval(3599)) == "1 h 01 left")
precondition(flight.status(at: flight.arrival) == "Past ETA")
let data = try JSONEncoder().encode([flight])
var restored = try JSONDecoder().decode([Flight].self, from: data)[0]
precondition(restored.id == flight.id && restored.duration == 7200)
restored.departure = restored.arrival
precondition(!restored.isValid)
precondition(Journey(flight: nil, date: start, position: 1, preview: true).status == "Landed")
print("Schedule checks passed")

let airports = Airport.parse(try String(contentsOfFile: "Starboard/Airports.csv", encoding: .utf8))
func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

func plan(_ from: String, _ to: String, _ departure: String, lead: Double = 120,
          duration: Double = 12) -> SleepPlan {
    let departure = date(departure)
    return SleepPlan(origin: airports[from]!.zone, destination: airports[to]!.zone,
                     departure: departure, arrival: departure.addingTimeInterval(duration*3600),
                     bedtime: 1380, wakeTime: 420, start: departure.addingTimeInterval(-lead*3600))
}

let east = plan("JFK", "LHR", "2027-02-09T20:00:00Z")
precondition(east.shift == 300 && east.nights.count == 3)
precondition(east.nights[0].bed == date("2027-02-07T03:15:00Z"))
precondition(east.nights[2].wake == date("2027-02-09T09:45:00Z"))
let west = plan("LHR", "JFK", "2027-02-09T16:00:00Z")
precondition(west.shift == -300 && west.nights.last!.wake == date("2027-02-09T09:15:00Z"))
let dateline = plan("HND", "LAX", "2027-02-09T06:00:00Z")
precondition(dateline.shift == 420)
precondition(plan("LAX", "HND", "2027-02-09T22:00:00Z").shift == -420)
precondition(plan("LHR", "LIS", "2027-02-09T13:00:00Z").shift == 0)
precondition(plan("LHR", "DEL", "2027-02-09T13:00:00Z").shift == 330)
let early = plan("LHR", "JFK", "2027-02-09T06:00:00Z")
precondition(early.early && early.nights.last!.wake == date("2027-02-08T07:00:00Z"))
precondition(plan("LHR", "JFK", "2027-02-09T06:00:00Z", lead: 10).nights.isEmpty)
let short = plan("JFK", "LHR", "2027-02-09T20:00:00Z", lead: 22)
precondition(short.nights.count == 1 && short.nights[0].wake == date("2027-02-09T11:15:00Z"))
let spring = plan("JFK", "LHR", "2027-03-15T19:00:00Z")
let fall = plan("JFK", "LHR", "2027-11-08T19:00:00Z")
precondition(spring.shift == 240 && fall.shift == 300)
precondition(plan("JFK", "BOS", "2027-03-14T06:00:00Z", duration: 2).shift == 0)
for trip in [spring, fall, early, dateline, short, west, east] {
    for night in trip.nights { precondition(night.wake.timeIntervalSince(night.bed) == 28800) }
}
print("Sleep checks passed")

let sample = #"{"flight":"ABC42   ","hex":"aabbcc","seen_pos":3.5,"lat":50.5,"lon":-25.0,"alt_baro":35000}"#
func signal(_ rows: String, pinned: String? = nil, code: String = "ABC42") throws -> Signal {
    let data = Data("{\"now\":1800000000000,\"ac\":[\(rows)]}".utf8)
    return try Signal.parse(data, code: code, pinned: pinned, now: start)
}
let active = try signal(sample)
precondition(active.fix?.time == start.addingTimeInterval(-3.5))
precondition(active.checked(at: start.addingTimeInterval(240)).fix == nil)
let ambiguous = try signal(sample + "," + sample)
let changed = try signal(sample, pinned:"112233")
let unrelated = try signal(sample, code:"ABC420")
let stale = try signal(sample.replacingOccurrences(of:"3.5",with:"400"))
let missing = try signal("")
precondition([ambiguous, changed, unrelated, stale, missing, Signal.offline].allSatisfy { $0.fix == nil })
precondition(!Signal.valid("BA42") && Signal.valid("BAW9HL"))
let ratio = active.fix!.progress(from:airports["JFK"]!, to:airports["LHR"]!)
precondition(ratio > 0.5 && ratio < 0.9)
let (offline, _) = await Signal.request("ABC42", pinned: nil) { _ in
    throw URLError(.notConnectedToInternet)
}
guard case .offline = offline else { fatalError("Expected offline schedule fallback") }
let (limited, delay) = await Signal.request("ABC42", pinned: nil) { request in
    precondition(request.url?.absoluteString == "https://api.adsb.lol/v2/callsign/ABC42")
    return (Data(), HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil,
                                    headerFields: ["Retry-After":"7200"])!)
}
guard case .limited = limited, delay == 7200 else { fatalError("Expected rate limit backoff") }
print("Tracking checks passed")
