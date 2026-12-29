import Foundation

@main
struct RecordingTests {
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        var recording = Recording(files: ["1.mp3", "2.m4b"], parts: [
            .init(track: 0, start: 0, end: 32000),
            .init(track: 1, start: 0, end: 5000),
            .init(track: 1, start: 5000, end: 20000)
        ])
        precondition(recording.order() == [0, 1, 2])
        recording.track = 1
        recording.seconds = 5
        recording.speed = 1.5
        recording.follow = false
        try recording.save(in: dir)
        let resumed = Recording.load(in: dir)!
        precondition(resumed.order() == [2, 0, 1])
        precondition(resumed.speed == 1.5 && !resumed.follow && resumed.seconds == 5)
        let a = HeardTrack(name: "a", duration: 5000, words: ["Before"], starts: [100], ends: [800])
        let b = HeardTrack(name: "b", duration: 15000, words: ["After"], starts: [250], ends: [600])
        let partial = recording.transcript([2: b], language: "en")
        precondition(partial.tracks[0].words.isEmpty && partial.tracks[1].starts == [5250])
        let track = recording.transcript([2: b, 1: a], language: "en").tracks[1]
        precondition(track.words == ["Before", "After"])
        precondition(track.starts == [100, 5250] && track.ends == [800, 5600])
        precondition(track.duration == 20000)
        print("Recording tests passed")
    }
}
