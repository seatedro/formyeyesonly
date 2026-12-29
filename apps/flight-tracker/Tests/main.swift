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
