import AVFoundation
import Foundation
import Speech

/// One audio file and the words heard in it. `include/book_sync.h` describes the form. Times are in milliseconds.
public struct HeardTrack: Codable, Sendable {
    public var name: String
    public var duration: Int
    public var words: [String] = []
    public var starts: [Int] = []
    public var ends: [Int] = []
}

/// What `book_sync_align` reads.
public struct Heard: Codable, Sendable {
    public var version = 1
    public var recogniser = Listener.name
    public var language: String
    /// Apple leaves no gaps between words, so a pause counts as part of the word after it.
    public var pausesInWords = true
    public var tracks: [HeardTrack] = []

    enum CodingKeys: String, CodingKey { case version, recogniser, language, pausesInWords = "pauses_in_words", tracks }

    public init(language: String) { self.language = language }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        recogniser = try c.decode(String.self, forKey: .recogniser)
        language = try c.decode(String.self, forKey: .language)
        // Files saved before this was known are Apple's too.
        pausesInWords = try c.decodeIfPresent(Bool.self, forKey: .pausesInWords) ?? true
        tracks = try c.decode([HeardTrack].self, forKey: .tracks)
    }
}

public enum ListeningError: Error, Equatable {
    /// This device has no SpeechTranscriber.
    case unavailable
    case unsupportedLanguage(String)
    /// The system has no speech model for the language yet. Nothing here downloads one, because that is for a person to decide.
    case modelMissing(String)
}

/// Turns a recording into timed words with Apple's on-device recogniser. It shows nothing, asks for no permission and downloads nothing.
public struct Listener: Sendable {
    public static let name = "Apple SpeechTranscriber"
    public let locale: Locale

    @available(iOS 26, macOS 26, *)
    public init(language: String) async throws {
        guard SpeechTranscriber.isAvailable else { throw ListeningError.unavailable }
        let wanted = Locale(identifier: language)
        guard let found = await SpeechTranscriber.supportedLocale(equivalentTo: wanted),
              found.language.languageCode == wanted.language.languageCode
        else { throw ListeningError.unsupportedLanguage(language) }
        locale = found
        if await status() == .installed { return }
        // Another app may have brought the model. This app then only has to say that it uses it.
        let installed = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
        guard installed.contains(found.identifier(.bcp47)) else { throw ListeningError.modelMissing(found.identifier(.bcp47)) }
        try await AssetInventory.reserve(locale: found)
        guard await status() == .installed else { throw ListeningError.modelMissing(found.identifier(.bcp47)) }
    }

    @available(iOS 26, macOS 26, *)
    private func status() async -> AssetInventory.Status { await AssetInventory.status(forModules: [transcriber()]) }

    @available(iOS 26, macOS 26, *)
    private func transcriber() -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
    }

    private static func duration(of url: URL) throws -> Int {
        let file = try AVAudioFile(forReading: url)
        return Int(Double(file.length) / file.processingFormat.sampleRate * 1000)
    }

    /// Listens to a whole file. Cancelling the task stops it.
    @available(iOS 26, macOS 26, *)
    public func listen(to url: URL) async throws -> HeardTrack {
        let empty = HeardTrack(name: url.lastPathComponent, duration: try Self.duration(of: url))
        let transcriber = transcriber()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let hearing = Task {
            var track = empty
            for try await result in transcriber.results where result.isFinal { track.add(result.text) }
            return track
        }
        return try await withTaskCancellationHandler {
            do {
                if let end = try await analyzer.analyzeSequence(from: AVAudioFile(forReading: url)) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } catch {
                hearing.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }
            let track = try await hearing.value
            try Task.checkCancellation()
            return track
        } onCancel: {
            hearing.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}

@available(iOS 26, macOS 26, *)
extension HeardTrack {
    mutating func add(_ text: AttributedString) {
        for run in text.runs {
            let piece = String(text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard piece.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            if let range = run.audioTimeRange, range.start.seconds.isFinite, range.end.seconds.isFinite {
                words.append(piece)
                starts.append(max(0, Int(range.start.seconds * 1000)))
                ends.append(max(0, Int(range.end.seconds * 1000)))
            } else if !words.isEmpty {
                // Without a time of its own it shares that of the words before it.
                words[words.count - 1] += " " + piece
            }
        }
    }
}
