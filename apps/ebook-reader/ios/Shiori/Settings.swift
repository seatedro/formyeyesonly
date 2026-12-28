import Observation
import SwiftUI

struct ReaderTheme: Codable, Hashable {
    var name: String
    var dark: Bool
    var background: String
    var text: String
    var secondary: String
    var link: String
    var selection: String
    var highlights: [String]
}

/// The engine's settings (core/settings.blood) with this app's defaults.
struct ReaderSettings: Codable, Equatable {
    var version = 1
    var theme = "Paper"
    var themes: [ReaderTheme] = []
    var fontFamily = ""
    var fontSize = 18.5
    var fontWeight = 400
    var lineHeight = 1.45
    var letterSpacing = 0.0
    var wordSpacing = 0.0
    var paragraphSpacing = 0.0
    var paragraphIndent = 1.4
    var indentFirst = false
    var marginTop = 46.0
    var marginBottom = 40.0
    var marginLeft = 26.0
    var marginRight = 26.0
    var columnWidth = 34.0
    var columns = 0
    var columnGap = 48.0
    var align = "justify"
    var hyphenation = true
    var flow = "pages"
    var bookStyle = "blend"

    var json: Data {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        return (try? e.encode(self)) ?? Data("{\"version\":1}".utf8)
    }

    init() {}

    init?(json: Data) {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        guard let s = try? d.decode(ReaderSettings.self, from: json) else { return nil }
        self = s
    }
}

let builtInThemes = ["Paper", "Sepia", "Slate", "Night"]

struct ReaderFont: Identifiable {
    var name: String
    var family: String
    var id: String { family }

    /// Families that every iPhone has. The empty one is the engine's own choice, Iowan Old Style.
    static let all: [ReaderFont] = [
        ReaderFont(name: "Iowan", family: ""), ReaderFont(name: "Charter", family: "Charter"), ReaderFont(name: "Georgia", family: "Georgia"),
        ReaderFont(name: "Palatino", family: "Palatino"), ReaderFont(name: "Baskerville", family: "Baskerville"), ReaderFont(name: "Hoefler", family: "Hoefler Text"),
        ReaderFont(name: "Avenir", family: "Avenir Next"), ReaderFont(name: "Helvetica", family: "Helvetica Neue"),
    ].filter { $0.family.isEmpty || UIFont.familyNames.contains($0.family) }

    var preview: String { family.isEmpty ? "Iowan Old Style" : family }
}

@MainActor @Observable
final class SettingsStore {
    var reader: ReaderSettings { didSet { if reader != oldValue { save() } } }
    @ObservationIgnored private let url = URL.applicationSupportDirectory.appending(path: "settings.json")
    @ObservationIgnored private var saving: Task<Void, Never>?

    init() { reader = (try? Data(contentsOf: url)).flatMap(ReaderSettings.init(json:)) ?? ReaderSettings() }

    private func save() {
        saving?.cancel()
        let data = reader.json, url = url
        saving = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { try? data.write(to: url, options: .atomic) }
        }
    }
}

extension Color {
    /// 0xAARRGGBB
    init(argb: UInt32) {
        self.init(.sRGB, red: Double(argb >> 16 & 255) / 255, green: Double(argb >> 8 & 255) / 255, blue: Double(argb & 255) / 255)
    }
}
