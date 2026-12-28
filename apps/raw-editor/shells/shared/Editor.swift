import Observation
import QuartzCore
import SwiftUI

@MainActor @Observable
final class Editor {
    let engine = Engine()
    private(set) var photo: Photo?
    private(set) var bins: [[Float]] = []
    private(set) var message = "Open a RAW photo"
    var edits = re_edits() { didSet { if changedAt == nil { changedAt = CACurrentMediaTime() } } }

    @ObservationIgnored let timing = FrameTiming()
    /// When the oldest edit not yet drawn was made.
    @ObservationIgnored private var changedAt: CFTimeInterval?
    @ObservationIgnored private var saving: Task<Void, Never>?

    func takeChange() -> CFTimeInterval? {
        defer { changedAt = nil }
        return changedAt
    }

    func open(_ url: URL) async {
        guard let engine else { return message = "This device can't run the engine" }
        saveNow()
        message = "Opening \(url.lastPathComponent)"
        let start = CACurrentMediaTime()
        do {
            let (photo, edits) = try await Task.detached {
                let photo = try Photo(url, engine: engine)
                return (photo, try photo.loadEdits())
            }.value
            self.edits = edits
            changedAt = start
            self.photo = photo
            message = "\(url.lastPathComponent)  \(photo.info.width) x \(photo.info.height)"
        } catch {
            message = error.localizedDescription
        }
    }

    func show(_ histogram: re_histogram) {
        bins = withUnsafeBytes(of: histogram) { bytes in
            let counts = bytes.bindMemory(to: UInt32.self)
            let top = Float(max(1, counts.sorted()[counts.count * 99 / 100]))
            return (0..<4).map { c in (0..<256).map { min(1, Float(counts[c * 256 + $0]) / top) } }
        }
    }

    /// Saves shortly after the last change.
    func changed() {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { saveNow() }
        }
    }

    func saveNow() {
        guard saving != nil, let photo else { return }
        saving?.cancel()
        saving = nil
        do { try photo.save(edits) } catch { message = error.localizedDescription }
    }

    func export() async {
        guard let photo else { return }
        let url = photo.url.deletingPathExtension().appendingPathExtension("jpg")
        guard !FileManager.default.fileExists(atPath: url.path) else {
            return message = "\(url.lastPathComponent) already exists"
        }
        message = "Exporting"
        let edits = edits
        do {
            try await Task.detached { try photo.exportJPEG(edits, to: url) }.value
            message = "Exported \(url.lastPathComponent)"
        } catch {
            message = error.localizedDescription
        }
    }

    /// Test hooks: `-open PATH` opens a photo at launch, `-sweep N` then moves exposure N times and
    /// writes how long each change took to reach the screen to Documents or the temporary folder.
    func runLaunchArguments() async {
        let arguments = UserDefaults.standard
        guard var path = arguments.string(forKey: "open") else { return }
        if !path.hasPrefix("/") { path = URL.documentsDirectory.appending(path: path).path }
        await open(URL(filePath: path))
        let count = arguments.integer(forKey: "sweep")
        guard count > 0, photo != nil else { return }
        // Opened again to time it, because a window that is still appearing reports no frame times.
        try? await Task.sleep(for: .seconds(1))
        _ = timing.drain()
        await open(photo!.url)
        try? await Task.sleep(for: .milliseconds(700))
        let first = timing.drain()
        let before = edits
        for i in 0..<count {
            edits.exposure = before.exposure + sin(Float(i) / 20)
            try? await Task.sleep(for: .milliseconds(12))
        }
        try? await Task.sleep(for: .milliseconds(300))
        let times = timing.drain().sorted()
        edits = before
        func at(_ q: Double) -> Double { times.isEmpty ? .nan : times[Int(Double(times.count - 1) * q)] }
        let report = String(format: "%@ first image %.0f ms; %d changes, %d frames, p50 %.1f ms, p95 %.1f ms, max %.1f ms\n",
                            photo!.url.lastPathComponent, first.first ?? .nan, count, times.count, at(0.5), at(0.95), at(1))
        try? report.write(to: .temporaryDirectory.appending(path: "raw-editor-timing.txt"), atomically: true, encoding: .utf8)
        print(report)
    }
}

/// Milliseconds from an edit to the moment its frame was shown.
final class FrameTiming: @unchecked Sendable {
    private let lock = NSLock()
    private var times: [Double] = []
    /// The oldest change whose frame was replaced before it was shown.
    private var waiting: CFTimeInterval?

    /// `changed` is nil for a frame drawn without a new edit; `at` is nil for one that was never shown.
    func shown(_ changed: CFTimeInterval?, at: CFTimeInterval?) {
        lock.withLock {
            let oldest = [waiting, changed].compactMap { $0 }.min()
            waiting = at == nil ? oldest : nil
            if let at, let oldest { times.append((at - oldest) * 1000) }
        }
    }

    func drain() -> [Double] { lock.withLock { defer { times = []; waiting = nil }; return times } }
}
