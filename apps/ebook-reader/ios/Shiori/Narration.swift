import AVFoundation
import Observation

@MainActor @Observable
final class Narration: NSObject, AVAudioPlayerDelegate {
    private weak var reader: ReaderModel?
    private let folder: URL
    private var player: AVAudioPlayer?
    private var times: ReadingTimes?
    private(set) var recording: Recording?
    private(set) var playing = false
    private(set) var copying = false
    private(set) var status = ""
    private(set) var preparing = false
    private(set) var elapsed = 0.0
    private(set) var duration = 0.0
    var open = false
    var message: String?
    @ObservationIgnored private var tick: Task<Void, Never>?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var lastSave = Date.now
    @ObservationIgnored private(set) var passage: ReadingTimes.Passage?

    var matched: Bool { times?.matches == true }
    var following: Bool { recording?.follow == true }
    var showWord: Bool { recording?.sentencesOnly == false && (recording?.speed ?? 1) <= 1.7 }

    init(reader: ReaderModel) {
        self.reader = reader
        folder = reader.item.folder.appending(path: "Narration")
        super.init()
        recording = Recording.load(in: folder)
        if recording != nil {
            loadPlayer()
            prepare()
        }
    }

    func attach(_ urls: [URL]) {
        guard recording == nil, !copying, !urls.isEmpty else { return }
        copying = true
        work = Task.detached(priority: .userInitiated) { [weak self, folder] in
            do {
                let recording = try await Recording.attach(urls, in: folder)
                await self?.attached(recording)
            } catch {
                await self?.failedImport((error as? AudioError)?.localizedDescription ?? AudioError.unreadable.localizedDescription)
            }
        }
    }

    private func failedImport(_ text: String) {
        guard !Task.isCancelled else { return }
        copying = false
        message = text
    }

    private func attached(_ value: Recording) {
        guard !Task.isCancelled else { return }
        copying = false
        recording = value
        open = true
        loadPlayer()
        prepare()
    }

    private func loadPlayer() {
        guard let recording else { return }
        do {
            let audio = try AVAudioPlayer(contentsOf: folder.appending(path: recording.files[recording.track]))
            audio.delegate = self
            audio.enableRate = true
            audio.rate = recording.speed
            audio.currentTime = recording.seconds
            duration = audio.duration
            elapsed = audio.currentTime
            player = audio
        } catch {
            player = nil
            message = AudioError.unreadable.localizedDescription
        }
    }

    func prepare() {
        guard let recording, let reader, !preparing else { return }
        preparing = true
        status = "Checking chapter timings…"
        let language = reader.book.info.metadata.languages.first ?? Locale.current.identifier
        work = Task.detached(priority: .utility) { [weak self, folder, file = reader.item.file] in
            do {
                let book = try Book(url: file)
                var cache = [Int: HeardTrack]()
                func path(_ i: Int) -> URL { folder.appending(path: "part-\(i).json") }
                for i in recording.parts.indices {
                    cache[i] = try? JSONDecoder().decode(HeardTrack.self, from: Data(contentsOf: path(i)))
                }
                if !cache.isEmpty {
                    let times = try book.align(recording.transcript(cache, language: language))
                    await self?.receive(times)
                }
                if cache.count < recording.parts.count {
                    guard #available(iOS 26, *) else { throw ListeningError.unavailable }
                    let listener = try await Listener(language: language)
                    while let i = await self?.nextPart(skipping: Set(cache.keys)) {
                        try Task.checkCancellation()
                        await self?.progress(cache.count, of: recording.parts.count)
                        let part = try await recording.hear(i, in: folder, using: listener)
                        try Task.checkCancellation()
                        try JSONEncoder().encode(part).write(to: path(i), options: .atomic)
                        cache[i] = part
                        let times = try book.align(recording.transcript(cache, language: language))
                        await self?.receive(times)
                    }
                }
                await self?.finished(nil)
            } catch ListeningError.modelMissing(let locale) {
                await self?.finished("Apple’s \(locale) speech model isn’t installed. You can listen without highlights. Shiori won’t download a model.")
            } catch ListeningError.unsupportedLanguage(let language) {
                await self?.finished("Apple Speech doesn’t support \(language). You can still listen.")
            } catch ListeningError.unavailable {
                await self?.finished("Following needs Apple Speech on a supported iPhone with iOS 26 or later. You can still listen.")
            } catch {
                await self?.finished("Couldn’t prepare the next chapter. You can still listen.")
            }
        }
    }

    private func nextPart(skipping ready: Set<Int>) -> Int? {
        guard var recording else { return nil }
        recording.seconds = elapsed
        return recording.order().first { !ready.contains($0) }
    }

    private func progress(_ count: Int, of total: Int) {
        if !Task.isCancelled { status = "Preparing part \(count + 1) of \(total) on this iPhone…" }
    }

    private func receive(_ value: ReadingTimes) {
        guard !Task.isCancelled else { return }
        times = value
        if !playing, let recording, following {
            let heard = value.spoken(track: recording.track, at: Int(elapsed * 1000)).passage
            if let page = reader?.page {
                if heard?.section != page.section || !page.range.contains(heard?.word.lowerBound ?? -1) {
                    self.recording?.follow = false
                }
            } else if heard?.section != reader?.place.section || heard?.word.lowerBound != reader?.place.offset {
                self.recording?.follow = false
            }
        }
        refresh()
    }

    private func finished(_ problem: String?) {
        guard !Task.isCancelled else { return }
        preparing = false
        status = problem ?? (matched ? "Tap a word to listen from there." : "This recording doesn’t seem to match this edition. Audio only.")
    }

    func remove() {
        pause()
        work?.cancel()
        preparing = false
        do { try FileManager.default.removeItem(at: folder) }
        catch { message = "Couldn’t remove the recording."; return }
        player = nil
        times = nil
        recording = nil
        passage = nil
        reader?.pager?.markVoice()
        open = false
    }

    func leavePage() {
        guard recording != nil else { return }
        recording?.follow = false
        reader?.pager?.markVoice()
    }

    func rejoin() {
        recording?.follow = true
        refresh()
    }

    @discardableResult
    func seekWord(_ offset: Int) -> Bool {
        guard let page = reader?.page, let moment = times?.moment(section: page.section, offset: offset, onPage: page.range) else { return false }
        open = true
        seek(track: moment.track, seconds: moment.seconds, play: true)
        return true
    }

    func toggle() {
        if playing { pause(); return }
        if !following, let page = reader?.page, seekWord(page.range.lowerBound) { return }
        rejoin()
        play()
    }

    func seek(track: Int, seconds: Double, play: Bool, follow: Bool = true) {
        guard let recording, recording.files.indices.contains(track) else { return }
        if track != recording.track {
            player?.stop()
            self.recording?.track = track
            self.recording?.seconds = 0
            loadPlayer()
        }
        player?.currentTime = max(0, min(seconds, max(0, duration - 0.05)))
        self.recording?.follow = follow
        if play { self.play() } else { refresh() }
        save()
    }

    func speed(_ rate: Float) {
        recording?.speed = rate
        player?.rate = rate
        refresh()
        save()
    }

    func sentences(_ only: Bool) {
        recording?.sentencesOnly = only
        reader?.pager?.markVoice()
        save()
    }

    private func play() {
        guard let player else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            guard player.play() else { throw AudioError.unreadable }
            playing = true
            refresh()
        } catch {
            pause()
            message = "Couldn’t start audio playback."
        }
    }

    func pause() {
        guard recording != nil else { return }
        tick?.cancel()
        player?.pause()
        if playing { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        playing = false
        refresh()
        save()
        if following && passage != nil { reader?.write() }
    }

    func save() {
        guard let player else { return }
        recording?.seconds = player.currentTime
        try? recording?.save(in: folder)
        lastSave = .now
    }

    func close() {
        work?.cancel()
        player?.delegate = nil
        preparing = false
        copying = false
        pause()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let audio = self.player, audio.delegate != nil, ObjectIdentifier(audio) == id, let recording = self.recording else { return }
            let next = recording.track + 1
            if flag, next < recording.files.count {
                self.seek(track: next, seconds: 0, play: true, follow: recording.follow)
            } else {
                self.pause()
                if !flag { self.message = AudioError.unreadable.localizedDescription }
            }
        }
    }

    private func refresh() {
        tick?.cancel()
        guard let player, let recording else { return }
        let ms = Int(player.currentTime * 1000)
        if playing, !player.isPlaying {
            pause()
            return
        }
        elapsed = player.currentTime
        let current = times?.spoken(track: recording.track, at: ms)
        passage = current?.passage
        if following, let passage { reader?.followVoice(passage) }
        reader?.pager?.markVoice()
        guard playing else { return }
        if Date.now.timeIntervalSince(lastSave) > 10 {
            save()
            if following && passage != nil { reader?.write() }
        }
        let until = min(current?.until ?? .max, ms + 500)
        let delay = max(15, Int(Double(until - ms) / Double(recording.speed)))
        tick = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            if !Task.isCancelled { self?.refresh() }
        }
    }
}
