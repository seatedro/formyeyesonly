import Foundation

struct Flight: Codable, Identifiable {
    let id: UUID
    var number: String
    var origin: String
    var destination: String
    var departure: Date
    var arrival: Date
    var callsign: String?
    var planStart: Date?
    var from: Airport? { Airport.all[origin] }
    var to: Airport? { Airport.all[destination] }

    var duration: TimeInterval { arrival.timeIntervalSince(departure) }
    var isValid: Bool {
        !number.isEmpty && !origin.isEmpty && !destination.isEmpty &&
        origin != destination && duration >= 60
    }

    func progress(at date: Date) -> Double {
        min(1, max(0, date.timeIntervalSince(departure) / duration))
    }

    func status(at date: Date) -> String {
        if date < departure { return "In " + Self.interval(departure.timeIntervalSince(date)) }
        if date >= arrival { return "Past ETA" }
        return Self.interval(arrival.timeIntervalSince(date)) + " left"
    }

    static func interval(_ seconds: TimeInterval) -> String {
        let minutes = Int(ceil(seconds / 60))
        if minutes < 60 { return "\(minutes) min" }
        return String(format: "%d h %02d", minutes / 60, minutes % 60)
    }
}

struct Journey {
    let flight: Flight?
    let date: Date
    let position: Double
    let preview: Bool

    var status: String {
        if let flight, !preview { return flight.status(at: date) }
        if position >= 1 { return flight == nil ? "Landed" : "Arrival" }
        return Flight.interval((flight?.duration ?? 46560)*(1-position)) + " left"
    }

    var region: String {
        if flight != nil { return "\(Int(position*100))% of schedule" }
        let stops = [(0.0,"Lisbon airport"),(0.02,"Portugal"),(0.07,"Asturias"),(0.16,"North Sea"),
                     (0.22,"Norway"),(0.32,"Barents Sea"),(0.48,"Kara Sea"),(0.55,"Siberia"),
                     (0.74,"The Amur"),(0.88,"Sea of Japan"),(0.96,"Tokyo Bay"),(1,"Haneda airport")]
        return stops.last { position >= $0.0 }!.1
    }

    var detail: String {
        if let flight {
            let upcoming = date < flight.departure && !preview
            let event = upcoming ? "Departs" : "Arrival"
            let time = upcoming ? flight.departure : flight.arrival
            let airport = upcoming ? flight.from : flight.to
            return event + " · " + time.localTime(in: airport?.zone ?? .current)
        }
        let altitude = Int(min(1, position*9, (1-position)*9)*115)*100
        return altitude == 0 ? "On the ground" : "\(altitude.formatted()) m up"
    }

    var clock: String {
        if let flight {
            let time = preview ? flight.departure.addingTimeInterval(position*flight.duration) : date
            return time.formatted(date: .omitted, time: .shortened) + (preview ? " preview" : " local")
        }
        let minutes = (720 + Int(776*position) + Int((position*8).rounded())*60) % 1440
        let suffix = position == 0 || position == 1 ? "local time" : "down there"
        return String(format: "%02d:%02d ", minutes/60, minutes%60) + suffix
    }
}

extension Date {
    func localTime(in zone: TimeZone, dated: Bool = false) -> String {
        var style = Date.FormatStyle(date: dated ? .abbreviated : .omitted, time: .shortened)
        style.timeZone = zone
        return formatted(style)
    }
}
