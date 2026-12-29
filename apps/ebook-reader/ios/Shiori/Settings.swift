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
    var themes = ReaderTheme.own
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
    var marginBottom = 54.0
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
        // Nothing sets these yet, so they follow the app.
        marginTop = ReaderSettings().marginTop
        marginBottom = ReaderSettings().marginBottom
        themes = ReaderTheme.own + s.themes.filter { t in !ReaderTheme.own.contains { $0.name == t.name } }
    }
}

let builtInThemes = ["Paper", "White", "Sepia", "Slate", "Night"]

extension ReaderTheme {
    /// Themes that this app adds to the engine's, or sets in its own way.
    static let own = [
        ReaderTheme(name: "Paper", dark: false, background: "#f9f5ed", text: "#2d2924", secondary: "#8f877b", link: "#80502f", selection: "#e9dcc2", highlights: ["#f5e19a", "#d3e2b6", "#c6dbe6", "#f1cbc3", "#dccfe6"]),
        ReaderTheme(name: "White", dark: false, background: "#ffffff", text: "#1f1f21", secondary: "#8a8a8f", link: "#2f5f9e", selection: "#d3e2f7", highlights: ["#fff1a8", "#cdeec4", "#c7e3fa", "#f9d0dd", "#e0d4f7"]),
        ReaderTheme(name: "Sepia", dark: false, background: "#eee0c6", text: "#483726", secondary: "#8b7557", link: "#8a4b1a", selection: "#dcc69c", highlights: ["#ecd082", "#c6d39a", "#bccfcd", "#e5b59d", "#d0bccd"]),
        ReaderTheme(name: "Night", dark: true, background: "#0b0a09", text: "#bdb6ab", secondary: "#746e65", link: "#c79a6b", selection: "#403729", highlights: ["#574a12", "#2f4a24", "#254456", "#5a2f32", "#443559"]),
    ]
}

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

    func reload() {
        if let data = try? Data(contentsOf: url), let updated = ReaderSettings(json: data) {
            reader = updated
            saving?.cancel()
            saving = nil
        }
    }

    var pending: Bool { saving != nil }

    private func save() {
        saving?.cancel()
        let data = reader.json, url = url
        saving = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled {
                try? data.write(to: url, options: .atomic)
                saving = nil
            }
        }
    }
}

extension Color {
    /// 0xAARRGGBB
    init(argb: UInt32) {
        self.init(.sRGB, red: Double(argb >> 16 & 255) / 255, green: Double(argb >> 8 & 255) / 255, blue: Double(argb & 255) / 255)
    }
}
