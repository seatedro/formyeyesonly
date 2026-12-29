import Foundation

struct Fix {
    let hex: String
    let lat: Double
    let lon: Double
    let time: Date
    let altitude: String

    func progress(from: Airport, to: Airport) -> Double {
        let covered = from.distance(lat: lat, lon: lon)
        let remaining = to.distance(lat: lat, lon: lon)
        return covered / max(covered + remaining, 0.001)
    }
}

enum Signal {
    case waiting, offline, ambiguous, missing, limited, stale(Date), position(Fix)

    static func valid(_ code: String) -> Bool {
        code.range(of: "^[A-Z]{3}[A-Z0-9]{1,5}$", options: .regularExpression) != nil
    }

    func checked(at now: Date) -> Signal {
        if case let .position(fix) = self {
            let age = now.timeIntervalSince(fix.time)
            if age > 240 || age < -10 { return .stale(fix.time) }
        }
        return self
    }

    var fix: Fix? {
        if case let .position(value) = self { return value }
        return nil
    }

    var title: String {
        switch self {
        case .waiting: "Waiting"
        case .offline: "Offline"
        case .ambiguous: "Unverified"
        case .missing: "No signal"
        case .limited: "Rate limited"
        case .stale: "Stale"
        case .position: "Live ADS-B"
        }
    }

    static func parse(_ data: Data, code: String, pinned: String?, now: Date) throws -> Signal {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stamp = json["now"] as? Double,
              let aircraft = json["ac"] as? [[String: Any]] else { return .missing }
        let matches = aircraft.filter {
            ($0["flight"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == code
        }
        guard matches.count <= 1 else { return .ambiguous }
        guard let match = matches.first, let hex = match["hex"] as? String,
              hex.range(of: "^[a-fA-F0-9]{6}$", options: .regularExpression) != nil,
              let lat = match["lat"] as? Double, (-90...90).contains(lat),
              let lon = match["lon"] as? Double, (-180...180).contains(lon),
              let age = match["seen_pos"] as? Double, age >= 0 else { return .missing }
        if let pinned, pinned != hex { return .ambiguous }
        let timestamp = Date(timeIntervalSince1970: stamp / 1000 - age)
        let altitude: String
        if let feet = match["alt_baro"] as? Int {
            altitude = "\(feet.formatted()) ft"
        } else {
            altitude = (match["alt_baro"] as? String) == "ground" ? "On ground" : "Altitude unknown"
        }
        return Signal.position(Fix(hex: hex, lat: lat, lon: lon, time: timestamp,
                                   altitude: altitude)).checked(at: now)
    }

    static func request(_ code: String, pinned: String?,
                        load: (URLRequest) async throws -> (Data, URLResponse) = {
                            try await URLSession.shared.data(for: $0)
                        }) async -> (Signal, TimeInterval) {
        guard valid(code), let url = URL(string: "https://api.adsb.lol/v2/callsign/\(code)") else {
            return (.missing, 195)
        }
        do {
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            let (data, response) = try await load(request)
            guard let http = response as? HTTPURLResponse else { return (.offline, 195) }
            if http.statusCode == 429 {
                let delay = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 3600
                return (.limited, max(delay, 195))
            }
            guard http.statusCode == 200 else { return (.offline, 195) }
            return (try parse(data, code: code, pinned: pinned, now: Date()), 195)
        } catch {
            return (.offline, 195)
        }
    }
}
