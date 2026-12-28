import Foundation

/// Listens to files from the command line, to compare Apple's recogniser with others. It opens no window.
@main
struct Tool {
    static let usage = """
        usage: listen --status LANGUAGE
               listen LANGUAGE OUT.json AUDIO...
        LANGUAGE is like en-US. OUT.json is saved after each file, and files already in it are skipped.
        Exit codes: 1 a file failed, 2 wrong usage, 3 the speech model isn't installed, 4 no recogniser for this device or language.

        """

    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.count >= 2 else { stop(2, usage) }
        let status = args[0] == "--status"
        guard status || args.count >= 3 else { stop(2, usage) }
        do {
            let listener = try await Listener(language: status ? args[1] : args[0])
            if status { print("ready: \(listener.locale.identifier(.bcp47)), \(ProcessInfo.processInfo.operatingSystemVersionString)"); return }
            try await run(listener, URL(fileURLWithPath: args[1]), args[2...].map { URL(fileURLWithPath: $0) })
        } catch ListeningError.modelMissing(let language) {
            stop(3, "The speech model for \(language) isn't installed, and this tool doesn't download it.\n")
        } catch ListeningError.unavailable {
            stop(4, "SpeechTranscriber isn't available on this device.\n")
        } catch ListeningError.unsupportedLanguage(let language) {
            stop(4, "SpeechTranscriber doesn't know the language \(language).\n")
        } catch {
            stop(1, "\(error)\n")
        }
    }

    static func run(_ listener: Listener, _ out: URL, _ files: [URL]) async throws {
        let language = listener.locale.identifier(.bcp47)
        var heard = Heard(language: language)
        if FileManager.default.fileExists(atPath: out.path) {
            heard = try JSONDecoder().decode(Heard.self, from: Data(contentsOf: out))
            guard heard.recogniser == Listener.name, heard.language == language else { stop(2, "\(out.path) holds something else.\n") }
        }
        print("file\tseconds of audio\tseconds taken\ttimes real time\twords\theat")
        for file in files where !heard.tracks.contains(where: { $0.name == file.lastPathComponent }) {
            let clock = ContinuousClock()
            let start = clock.now
            let track = try await listener.listen(to: file)
            let took = Double((clock.now - start).components.seconds) + Double((clock.now - start).components.attoseconds) / 1e18
            heard.tracks.append(track)
            try JSONEncoder().encode(heard).write(to: out, options: .atomic)
            let audio = Double(track.duration) / 1000
            print([track.name, format(audio), format(took), format(audio / max(took, 0.001)), "\(track.words.count)", heat()].joined(separator: "\t"))
            fflush(nil)
        }
    }

    static func format(_ x: Double) -> String { String(format: "%.1f", x) }

    static func heat() -> String {
        #if canImport(Darwin)
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
        #else
        return "unknown"
        #endif
    }

    static func stop(_ code: Int32, _ message: String) -> Never {
        FileHandle.standardError.write(Data(message.utf8))
        exit(code)
    }
}
