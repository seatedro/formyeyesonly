import Foundation

struct Airport {
    let lat: Double
    let lon: Double
    let zone: TimeZone

    static let all: [String: Airport] = {
        guard let url = Bundle.main.url(forResource: "Airports", withExtension: "csv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        return parse(text)
    }()

    static func parse(_ text: String) -> [String: Airport] {
        var airports = [String: Airport]()
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: ",")
            guard fields.count == 4, let lat = Double(fields[1]), let lon = Double(fields[2]),
                  let zone = TimeZone(identifier: String(fields[3])) else { continue }
            airports[String(fields[0])] = Airport(lat: lat, lon: lon, zone: zone)
        }
        return airports
    }

    func distance(lat: Double, lon: Double) -> Double {
        let rad = Double.pi / 180
        let a = pow(sin((lat-self.lat)*rad/2), 2)
            + cos(self.lat*rad) * cos(lat*rad) * pow(sin((lon-self.lon)*rad/2), 2)
        return 12742 * asin(sqrt(min(1, a)))
    }
}
