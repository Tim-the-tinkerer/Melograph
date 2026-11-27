import AppKit
import Foundation

enum TranscriptionSelfTest {
    @MainActor
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            let engine = TranscriptionEngine.shared
            _ = engine.makeWebView()
            do {
                let readyStart = Date()
                try await engine.waitUntilReady()
                let readySeconds = Date().timeIntervalSince(readyStart)
                if let seconds = longSecondsOverride() {
                    try await runLong(engine, seconds: seconds)
                }
                guard let sample = sampleURL() else {
                    fail("Couldn’t find the C major sample.")
                }
                let sampleWAV = try Data(contentsOf: sample)
                let sampleResult = try await transcribe(engine, wav: sampleWAV, label: "sample")
                guard sampleResult.notes.count >= 1 else {
                    fail("Sample produced no notes.")
                }
                guard sampleResult.backend.contains("cores") else {
                    fail("Transcription did not use multiple cores (backend \(sampleResult.backend)).")
                }

                let audio = try await AudioLoader.load(url: sample)
                var repeated: [Float] = []
                repeated.reserveCapacity(audio.samples.count * 12)
                for _ in 0..<12 {
                    repeated.append(contentsOf: audio.samples)
                }
                let longWAV = WAVWriter.data(samples: repeated, sampleRate: Int(audio.sampleRate.rounded()))
                let longResult = try await transcribe(engine, wav: longWAV, label: "long")
                guard longResult.notes.count > sampleResult.notes.count else {
                    fail("Repeated audio produced \(longResult.notes.count) notes, sample had \(sampleResult.notes.count).")
                }
                let pitches = sampleResult.notes.map { Int($0.pitch) }
                let expectedPitches = [64, 60, 67, 67, 64, 60, 69]
                guard pitches == expectedPitches else {
                    fail("Sample pitches \(pitches) != \(expectedPitches).")
                }
                let balancedAgain = try await transcribe(
                    engine,
                    wav: longWAV,
                    label: "redecode",
                    settings: TranscriptionSettings(),
                    redecodeOnly: true
                )
                guard sameNotes(balancedAgain.notes, longResult.notes) else {
                    fail("Balanced redecode changed the notes (\(balancedAgain.notes.count) vs \(longResult.notes.count)).")
                }
                var sensitive = TranscriptionSettings()
                sensitive.preset = .sensitive
                let sensitiveResult = try await transcribe(
                    engine,
                    wav: longWAV,
                    label: "sensitive",
                    settings: sensitive,
                    redecodeOnly: true
                )
                var strict = TranscriptionSettings()
                strict.preset = .strict
                let strictResult = try await transcribe(
                    engine,
                    wav: longWAV,
                    label: "strict",
                    settings: strict,
                    redecodeOnly: true
                )
                let redecodeLimit: TimeInterval = 1
                if balancedAgain.seconds > redecodeLimit || sensitiveResult.seconds > redecodeLimit || strictResult.seconds > redecodeLimit {
                    fail(
                        "Redecode was slow: balanced \(format(balancedAgain.seconds))s, " +
                        "sensitive \(format(sensitiveResult.seconds))s, strict \(format(strictResult.seconds))s."
                    )
                }
                print(
                    "ready=\(format(readySeconds))s backend=\(sampleResult.backend) " +
                    "sampleNotes=\(sampleResult.notes.count) pitches=\(pitches.map(String.init).joined(separator: ",")) " +
                    "longNotes=\(longResult.notes.count) longSeconds=\(format(longResult.seconds)) " +
                    "longDuration=\(format(longResult.duration)) " +
                    "redecode=\(format(balancedAgain.seconds))s " +
                    "sensitive=\(format(sensitiveResult.seconds))s notes=\(sensitiveResult.notes.count) " +
                    "strict=\(format(strictResult.seconds))s notes=\(strictResult.notes.count)"
                )
                fflush(stdout)
                exit(0)
            } catch {
                fail(error.localizedDescription)
            }
        }
        app.run()
    }

    @MainActor
    private static func transcribe(
        _ engine: TranscriptionEngine,
        wav: Data,
        label: String,
        settings: TranscriptionSettings = TranscriptionSettings(),
        redecodeOnly: Bool = false
    ) async throws -> (notes: [NoteEvent], duration: TimeInterval, backend: String, seconds: TimeInterval) {
        let start = Date()
        let output = try await engine.transcribe(
            wav: wav,
            settings: settings,
            redecodeOnly: redecodeOnly
        )
        let seconds = Date().timeIntervalSince(start)
        print("\(label) backend=\(output.backend) notes=\(output.notes.count) seconds=\(format(seconds))")
        fflush(stdout)
        return (output.notes, output.duration, output.backend, seconds)
    }

    private static func sampleURL() -> URL? {
        var candidates: [URL] = []
        if let root = Bundle.main.resourceURL {
            candidates.append(root.appendingPathComponent("Sample/c-major.wav"))
            candidates.append(root.appendingPathComponent("Melograph_Melograph.bundle/Sample/c-major.wav"))
        }
        candidates.append(
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Sources/Melograph/Sample/c-major.wav")
        )
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func sameNotes(_ a: [NoteEvent], _ b: [NoteEvent]) -> Bool {
        guard a.count == b.count else { return false }
        for index in a.indices {
            if a[index].pitch != b[index].pitch { return false }
            if abs(a[index].start - b[index].start) > 0.0001 { return false }
            if abs(a[index].duration - b[index].duration) > 0.0001 { return false }
        }
        return true
    }

    private static func format(_ value: TimeInterval) -> String {
        String(format: "%.2f", value)
    }

    /// `MELOGRAPH_LONG_SECONDS=380` transcribes that much repeated sample audio and exits.
    /// Used to watch the web process footprint on a file long enough to hit the old limit.
    private static func longSecondsOverride() -> Double? {
        guard let raw = ProcessInfo.processInfo.environment["MELOGRAPH_LONG_SECONDS"],
              let seconds = Double(raw), seconds >= 1 else { return nil }
        return seconds
    }

    @MainActor
    private static func runLong(_ engine: TranscriptionEngine, seconds: Double) async throws {
        guard let sample = sampleURL() else {
            fail("Couldn’t find the C major sample.")
        }
        let audio = try await AudioLoader.load(url: sample)
        let clip = max(audio.duration, 0.1)
        let times = max(1, Int((seconds / clip).rounded(.up)))
        var repeated: [Float] = []
        repeated.reserveCapacity(audio.samples.count * times)
        for _ in 0..<times {
            repeated.append(contentsOf: audio.samples)
        }
        let wav = WAVWriter.data(samples: repeated, sampleRate: Int(audio.sampleRate.rounded()))
        let result = try await transcribe(engine, wav: wav, label: "mem")
        print(
            "mem seconds=\(format(result.seconds)) duration=\(format(result.duration)) " +
            "notes=\(result.notes.count) backend=\(result.backend) repeats=\(times)"
        )
        fflush(stdout)
        exit(0)
    }

    private static func fail(_ message: String) -> Never {
        fputs("transcribe self-test failed: \(message)\n", stderr)
        if let log = try? String(
            contentsOf: FileManager.default.temporaryDirectory.appendingPathComponent("melograph-worker.log"),
            encoding: .utf8
        ) {
            let tail = log.split(separator: "\n").suffix(40).joined(separator: "\n")
            fputs(tail + "\n", stderr)
        }
        exit(1)
    }
}
