import Foundation

struct Booking: Codable, Identifiable {
    var flight: Flight
    var warning: String?
    var id: UUID { flight.id }

    func duplicates(_ other: Flight) -> Bool {
        flight.origin == other.origin && flight.destination == other.destination &&
        abs(flight.departure.timeIntervalSince(other.departure)) < 60
    }

    private static let month = #"(?:JAN(?:UARY)?|FEB(?:RUARY)?|MAR(?:CH)?|APR(?:IL)?|MAY|JUN(?:E)?|JUL(?:Y)?|AUG(?:UST)?|SEP(?:T(?:EMBER)?)?|OCT(?:OBER)?|NOV(?:EMBER)?|DEC(?:EMBER)?)"#
    private static let day = #"\b(?:20\d\d[-/]\d{1,2}[-/]\d{1,2}|\d{1,2}[ -]?\#(month)[ ,\-]+20\d\d|\#(month) +\d{1,2}[ ,\-]+20\d\d|\d{1,2}/\d{1,2}/20\d\d)\b"#
    private static let time = #"(?<![\d:])(?:[01]?\d|2[0-3]):[0-5]\d(?: *[AP]\.?M\.?)?(?![\d:])"#
    private static let number = #"\b(?:[A-Z][A-Z0-9]|[0-9][A-Z])[ -]?[0-9]{1,4}[A-Z]?\b(?!:)"#
    private static let routePattern = #"\b[A-Z]{3}\b *(?:→|➝|–|—|->?|\bTO\b|/) *\b[A-Z]{3}\b"#

    static func parse(_ text: String) -> [Booking] {
        guard text.utf8.count <= 250_000 else { return [] }
        let source = text.replacingOccurrences(of: #"[^\S\n]+"#, with: " ", options:.regularExpression)
            .replacingOccurrences(of: #"(?i)operated by +(?:[a-z]+ +){0,3}\#(number)"#, with:"", options:.regularExpression)
        let matches = source.hits(number).filter {
            !["ON","AT","TO","IN","OF","BY","IS","NO","AM","PM","HR"].contains(String($0.prefix(2)))
        }
        guard matches.count <= 100 else { return [] }
        var result = [Booking]()
        for (index, match) in matches.enumerated() {
            let start = index == 0 ? source.startIndex : matches[index-1].endIndex
            let end = index+1 < matches.count ? matches[index+1].startIndex : source.endIndex
            let before = String(source[start..<match.startIndex].suffix(400))
            let after = String(source[match.endIndex..<end].prefix(1200))
            let code = match.filter { $0.isLetter || $0.isNumber }
            let previous = before.uppercased()
            let prefix = previous.hits(time).last.map { String(previous[$0.endIndex...]) } ?? previous
            var block = after
            if after.hits(time).count < 2 && before.hits(time).count == 2 && matches.count == 1 {
                block = before + after
            } else if let firstTime = after.hits(time).first {
                let header = after[..<firstTime.startIndex].uppercased()
                if let route = prefix.hits(routePattern).last, header.hits(routePattern).isEmpty {
                    block = String(route) + " " + block
                }
                if let date = prefix.hits(day).last, header.hits(day).isEmpty {
                    block = String(date) + " " + block
                }
                if index+1 < matches.count, let last = block.hits(time).last,
                   let newline = block[last.endIndex...].firstIndex(of:"\n") {
                    block = String(block[..<newline])
                }
            }
            if let booking = extract(String(code), block), !result.contains(where: {
                booking.duplicates($0.flight) && booking.flight.arrival == $0.flight.arrival
            }) { result.append(booking) }
        }
        return result
    }

    private static func extract(_ code: String, _ block: String) -> Booking? {
        let upper = block.uppercased()
        let dates = upper.hits(day)
        let times = upper.hits(time)
        guard let first = dates.first, times.count >= 2,
              let departure = components(String(first), String(times[0])) else { return nil }
        let route = upper.hits(routePattern).first
        let codes = route.map { String($0).hits(#"\b[A-Z]{3}\b"#) }
            ?? block.replacingOccurrences(of: "(?i)" + day, with:"", options:.regularExpression)
                .hits(#"\b[A-Z]{3}\b"#).filter {
                    Airport.all[String($0)] != nil &&
                    !["AIR","SUN","MON","TUE","WED","THU","FRI","SAT","DAY","NEW","FOR","THE","AND","BAG","NON","OUR","USD","EUR","GMT","UTC"].contains(String($0))
                }
        guard codes.count == 2, let from = Airport.all[String(codes[0])],
              let to = Airport.all[String(codes[1])],
              let start = local(departure, in:from.zone) else { return nil }
        let offset = String(upper[times[1].endIndex...]).hits(#"^ *\(? *([+-] *[012](?!\d)|NEXT DAY)"#).first.map {
            Int($0.filter { $0.isNumber || $0 == "-" }) ?? 1
        }
        guard var arrival = components(String(dates.dropFirst().first ?? first), String(times[1])) else { return nil }
        var warning: String?
        if dates.count == 1 {
            if let offset {
                arrival = shifted(arrival, offset)
            } else {
                guard let sameDay = local(arrival, in:to.zone) else { return nil }
                if sameDay <= start {
                    arrival = shifted(arrival, 1)
                    warning = "No arrival date. Check the suggested next day."
                } else {
                    warning = "No arrival date. Check the suggested same day."
                }
            }
        }
        guard let finish = local(arrival, in:to.zone) else { return nil }
        let flight = Flight(id:UUID(), number:code, origin:String(codes[0]), destination:String(codes[1]),
                            departure:start, arrival:finish)
        guard flight.isValid, flight.duration <= 24*3600 else { return nil }
        if times.count > 2 || dates.count > 2 {
            warning = "Extra dates or times found. Verify both local times."
        }
        return Booking(flight:flight,warning:warning)
    }

    private static func components(_ date: String, _ clock: String) -> DateComponents? {
        let parts = date.hits(#"[A-Z]+|\d+"#).map(String.init)
        guard parts.count == 3 else { return nil }
        var c = DateComponents()
        if parts[0].count == 4 {
            c.year = Int(parts[0]); c.month = Int(parts[1]); c.day = Int(parts[2])
        } else {
            c.year = Int(parts[2])
            if let a = Int(parts[0]), let b = Int(parts[1]) {
                guard a > 12 || b > 12 || a == b else { return nil }
                c.day = max(a,b); c.month = min(a,b)
            } else {
                let month = parts[0].first?.isLetter == true ? 0 : 1
                guard let m = "JAN FEB MAR APR MAY JUN JUL AUG SEP OCT NOV DEC".split(separator:" ")
                    .firstIndex(of:parts[month].prefix(3)) else { return nil }
                c.month = m+1; c.day = Int(parts[1-month])
            }
        }
        let digits = clock.hits(#"\d+"#)
        guard var hour = Int(digits[0]), let minute = Int(digits[1]) else { return nil }
        if clock.contains("M") {
            guard (1...12).contains(hour) else { return nil }
            hour = hour%12 + (clock.contains("P") ? 12 : 0)
        }
        c.hour = hour; c.minute = minute
        return c
    }

    private static func shifted(_ c: DateComponents, _ days: Int) -> DateComponents {
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = .gmt
        guard let date = cal.date(from:c), let next = cal.date(byAdding:.day,value:days,to:date) else { return c }
        return cal.dateComponents([.year,.month,.day,.hour,.minute], from:next)
    }

    private static func local(_ c: DateComponents, in zone: TimeZone) -> Date? {
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = zone
        guard let date = cal.date(from:c), cal.date(date,matchesComponents:c),
              cal.date(bySettingHour:c.hour!, minute:c.minute!, second:0, of:date,
                       matchingPolicy:.strict, repeatedTimePolicy:.last) == date else { return nil }
        return date
    }
}

extension String {
    func hits(_ pattern: String) -> [Substring] {
        let regex = try! NSRegularExpression(pattern:pattern)
        return regex.matches(in:self, range:NSRange(startIndex...,in:self)).compactMap {
            Range($0.range,in:self).map { self[$0] }
        }
    }
}
