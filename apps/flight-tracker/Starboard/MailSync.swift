import Foundation

struct MailCandidate {
    let id: String
    let received: Date
    let bookings: [Booking]
    let numbers: Set<String>
    let cancelled: Bool
    let changed: Bool
    let confident: Bool
    let relevant: Bool

    init(id: String, received: Date, subject: String, text: String, authenticated: Bool,
         attachments: [Booking] = []) {
        self.id = id
        self.received = received
        let title = subject.lowercased()
        let summary = title + "\n" + text.prefix(4000).lowercased()
        cancelled = !summary.hits(#"\b(?:cancelled|canceled|flight cancellation|booking cancellation|cancellation confirmation|refund issued)\b"#).isEmpty
        changed = !summary.hits(#"\b(?:rescheduled|rebooked|schedule change|new departure|time change|flight change|has changed|updated itinerary|revised itinerary)\b"#).isEmpty
        let confirmation = !title.hits(#"\b(?:confirmed|confirmation|itinerary|e-?ticket|reservation|ticket receipt)\b"#).isEmpty
        bookings = Booking.parse(text) + attachments
        numbers = Set(summary.uppercased().hits(#"\b(?:[A-Z][A-Z0-9]|[0-9][A-Z])[ -]?[0-9]{1,4}[A-Z]?\b"#)
            .map { String($0.filter { $0.isLetter || $0.isNumber }) })
        relevant = !bookings.isEmpty || ((changed || cancelled || confirmation) &&
            !summary.hits(#"\b(?:flights?|airlines?|boarding|e-?ticket|airways)\b"#).isEmpty)
        confident = confirmation && authenticated &&
            summary.hits(#"\b(?:sample|example|quote|offer|unconfirmed|pending|not confirmed|waitlist)\b"#).isEmpty
    }
}

protocol MailProvider {
    func messages(since: Date, excluding: Set<String>) async throws -> [MailCandidate]
    func revoke() async throws
}

struct MailReview: Codable, Identifiable {
    enum Reason: String, Codable {
        case uncertain = "Check itinerary"
        case changed = "Possible schedule change"
        case cancelled = "Possible cancellation"
        case incomplete = "Couldn’t read a complete schedule"
    }

    var id = UUID()
    let received: Date
    let reason: Reason
    let booking: Booking?
    let original: Flight?
}

struct MailSync: Codable {
    var checked: Date?
    var processed = [String:Date]()
    var reviews = [MailReview]()
    var added = 0

    mutating func apply(_ messages: [MailCandidate], to flights: inout [Flight], at now: Date) {
        added = 0
        for message in messages.sorted(by:{ $0.received < $1.received }) {
            guard processed[message.id] == nil else { continue }
            processed[message.id] = message.received
            guard message.relevant else { continue }
            if message.bookings.isEmpty {
                let matches = flights.filter {
                    $0.arrival > now && message.numbers.contains($0.number.replacingOccurrences(of:" ",with:""))
                }
                reviews.append(MailReview(received:message.received,
                                          reason:message.cancelled ? .cancelled : message.changed ? .changed : .incomplete,
                                          booking:nil, original:matches.count == 1 ? matches.first : nil))
            }
            for booking in message.bookings {
                let f = booking.flight
                guard f.arrival > now else { continue }
                let exact = flights.first(where:booking.duplicates)
                let nearby = flights.filter {
                    $0.origin == f.origin && $0.destination == f.destination &&
                    abs($0.departure.timeIntervalSince(f.departure)) < 36*3600
                }
                let original = exact ?? (nearby.count == 1 ? nearby.first : nil)
                if !message.cancelled, let exact, abs(exact.arrival.timeIntervalSince(f.arrival)) < 60 { continue }
                let reason: MailReview.Reason
                if message.cancelled { reason = .cancelled }
                else if message.changed || !nearby.isEmpty { reason = .changed }
                else if !message.confident || booking.warning != nil {
                    reason = .uncertain
                } else {
                    flights.insert(f,at:0)
                    added += 1
                    continue
                }
                if !reviews.contains(where:{ review in
                    guard let previous = review.booking else { return false }
                    return review.reason == reason && booking.duplicates(previous.flight) &&
                        previous.flight.arrival == f.arrival
                }) {
                    reviews.append(MailReview(received:message.received,reason:reason,
                                              booking:booking,original:original))
                }
            }
        }
        if added > 0 { flights[0..<added].sort { $0.departure < $1.departure } }
        checked = now
        processed = processed.filter { $0.value > now.addingTimeInterval(-7*86400) }
    }
}
