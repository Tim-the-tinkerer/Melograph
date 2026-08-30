import AppKit
import AVFoundation
import Combine
import Foundation
import UniformTypeIdentifiers

extension Notification.Name {
    static let melographOpenPanel = Notification.Name("melographOpenPanel")
    static let melographOpenURL = Notification.Name("melographOpenURL")
    static let melographSave = Notification.Name("melographSave")
    static let melographTogglePlay = Notification.Name("melographTogglePlay")
    static let melographStop = Notification.Name("melographStop")
    static let melographRecord = Notification.Name("melographRecord")
}

@MainActor
final class MelographController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        case transcribing
        case ready
        case failed(String)
    }

    let engine = TranscriptionEngine.shared
    let midiPlayer = MIDIPlayer()
    let recorder = Recorder()

    @Published var phase: Phase = .idle
    @Published var settings = TranscriptionSettings() {
        didSet {
            if oldValue.program != settings.program, let result {
                applyProgram(result)
            } else if oldValue.exportMode != settings.exportMode, let result {
                configureMIDIPlayback(result)
            } else if oldValue.threePartStyle != settings.threePartStyle, let result {
                configureMIDIPlayback(result)
            } else if oldValue.preset != settings.preset, result != nil {
                Task { await redecode() }
            }
        }
    }
    @Published var result: Transcription?
    @Published var originalPlaying = false
    @Published var originalPlayer: AVPlayer?
    @Published var progressText = "Loading model…"

    private var originalTick: Timer?
    private var originalEndObserver: NSObjectProtocol?
    private var originalCopy: URL?
    private var lastWAV: Data?
    private var lastAudio: LoadedAudio?

    var isBusy: Bool {
        switch phase {
        case .loading, .transcribing: return true
        default: return false
        }
    }

    var statusLine: String {
        switch phase {
        case .idle:
            return engine.isReady ? "Drop audio or video to transcribe" : "Starting transcription engine…"
        case .loading:
            return progressText.isEmpty ? "Reading audio…" : progressText
        case .transcribing:
            let pct = Int((engine.progress * 100).rounded())
            return "Transcribing… \(pct)%"
        case .ready:
            guard let result else { return "Ready" }
            return "\(result.noteCount) notes · \(formatTime(result.duration))"
        case .failed(let message):
            return message
        }
    }

    func bootstrapEngine() {
        Task {
            do {
                try await engine.waitUntilReady()
                if phase == .idle {
                    objectWillChange.send()
                }
            } catch {
                if phase == .idle {
                    phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    func loadSample() async {
        guard let url = Self.sampleURL() else {
            phase = .failed("Couldn’t find the bundled sample audio.")
            return
        }
        await load(url: url)
    }

    private static func sampleURL() -> URL? {
        var candidates: [URL] = []
        // Avoid Bundle.module: its generated accessor asserts if a manually
        // assembled app is missing the SwiftPM resource bundle. build-app.sh copies
        // Sample directly into Contents/Resources, which Bundle.main can resolve.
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

    func openPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Audio or Video"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [
            .audio, .mp3, .wav, .aiff,
            UTType("com.apple.m4a-audio") ?? .mpeg4Audio,
            UTType("org.xiph.flac") ?? .audio,
            .movie, .mpeg4Movie, .quickTimeMovie, .avi,
            UTType("public.mpeg") ?? .movie,
            UTType("com.apple.m4v-video") ?? .mpeg4Movie,
        ]
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                await self?.load(url: url)
            }
        }
    }

    func load(url: URL) async {
        midiPlayer.stop()
        stopOriginal()
        phase = .loading
        progressText = AudioLoader.looksLikeVideo(url) ? "Reading video…" : "Reading audio…"
        result = nil

        do {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            let copy = try copyToTemp(url)
            originalCopy = copy
            let audio = try await AudioLoader.load(url: copy)
            lastAudio = audio
            let wav = WAVWriter.data(samples: audio.samples)
            lastWAV = wav
            phase = .transcribing
            progressText = "Detecting notes…"
            try await engine.waitUntilReady()
            let output = try await engine.transcribe(wav: wav, settings: settings, redecodeOnly: false)
            let midi = MIDIWriter.data(
                notes: output.notes,
                program: settings.program,
                title: url.deletingPathExtension().lastPathComponent
            )
            let transcription = Transcription(
                title: url.deletingPathExtension().lastPathComponent,
                sourceURL: url,
                originalAudioURL: copy,
                duration: max(audio.duration, output.duration),
                notes: output.notes,
                samples: audio.samples,
                sampleRate: audio.sampleRate,
                backend: output.backend,
                midiData: midi,
                program: settings.program,
                containsVideo: audio.containsVideo
            )
            result = transcription
            configureMIDIPlayback(transcription)
            prepareOriginal(copy)
            phase = .ready
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func redecode() async {
        guard lastWAV != nil, lastAudio != nil else { return }
        midiPlayer.stop()
        phase = .transcribing
        progressText = "Updating notes…"
        do {
            let output = try await engine.transcribe(wav: lastWAV!, settings: settings, redecodeOnly: true)
            applyNotes(output.notes, duration: output.duration, backend: output.backend)
            phase = .ready
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func toggleRecord() {
        if recorder.isRecording {
            Task { await finishRecording() }
        } else {
            Task { await beginRecording() }
        }
    }

    func beginRecording() async {
        midiPlayer.stop()
        stopOriginal()
        do {
            _ = try await recorder.start()
            phase = .idle
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func finishRecording() async {
        guard let url = recorder.stop() else { return }
        await load(url: url)
    }

    func toggleMIDI() {
        stopOriginal()
        midiPlayer.togglePlay()
    }

    func toggleOriginal() {
        midiPlayer.stop()
        guard let player = originalPlayer else { return }
        if player.rate > 0 {
            player.pause()
            originalPlaying = false
            stopOriginalTick()
        } else {
            seekOriginal(to: midiPlayer.currentTime)
            player.volume = Float(midiPlayer.volume)
            player.play()
            originalPlaying = true
            startOriginalTick()
        }
    }

    func stopAll() {
        midiPlayer.stop()
        stopOriginal()
    }

    func seek(to time: TimeInterval) {
        midiPlayer.seek(to: time)
        seekOriginal(to: time)
    }

    func saveMIDI() {
        guard let result else { return }
        let panel = NSSavePanel()
        panel.title = "Export MIDI"
        panel.nameFieldStringValue = "\(result.title).mid"
        panel.allowedContentTypes = [UTType.midi ?? UTType(filenameExtension: "mid") ?? .data]
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let data: Data
                switch self.settings.exportMode {
                case .singleTrack:
                    data = result.midiData
                case .separated:
                    data = MIDIWriter.multitrackData(
                        notes: result.notes,
                        melodyProgram: self.settings.program,
                        style: self.settings.threePartStyle,
                        title: result.title
                    )
                }
                try data.write(to: url)
            } catch {
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    func applyProgram(_ transcription: Transcription) {
        var next = transcription
        next.program = settings.program
        next.midiData = MIDIWriter.data(
            notes: transcription.notes,
            program: settings.program,
            title: transcription.title
        )
        result = next
        configureMIDIPlayback(next)
    }

    private func configureMIDIPlayback(_ transcription: Transcription) {
        midiPlayer.load(
            notes: transcription.notes,
            duration: transcription.duration,
            program: settings.program,
            mode: settings.exportMode,
            threePartStyle: settings.threePartStyle
        )
    }

    private func applyNotes(_ notes: [NoteEvent], duration: TimeInterval, backend: String) {
        guard var current = result, let audio = lastAudio else { return }
        current.notes = notes
        current.duration = max(audio.duration, duration)
        current.backend = backend
        current.program = settings.program
        current.midiData = MIDIWriter.data(notes: notes, program: settings.program, title: current.title)
        result = current
        configureMIDIPlayback(current)
    }

    private func copyToTemp(_ url: URL) throws -> URL {
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("melograph-\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.copyItem(at: url, to: dest)
        return dest
    }

    private func prepareOriginal(_ url: URL) {
        if let originalEndObserver {
            NotificationCenter.default.removeObserver(originalEndObserver)
            self.originalEndObserver = nil
        }
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.volume = Float(midiPlayer.volume)
        originalPlayer = player
        originalEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.originalPlaying = false
                self?.stopOriginalTick()
            }
        }
    }

    private func seekOriginal(to time: TimeInterval) {
        let t = CMTime(seconds: max(0, time), preferredTimescale: 600)
        originalPlayer?.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func stopOriginal() {
        originalPlayer?.pause()
        seekOriginal(to: midiPlayer.currentTime)
        originalPlaying = false
        stopOriginalTick()
    }

    private func startOriginalTick() {
        stopOriginalTick()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.originalPlayer else { return }
                player.volume = Float(self.midiPlayer.volume)
                let seconds = CMTimeGetSeconds(player.currentTime())
                if seconds.isFinite {
                    self.midiPlayer.currentTime = seconds
                }
                if player.rate == 0 {
                    self.originalPlaying = false
                    self.stopOriginalTick()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        originalTick = timer
    }

    private func stopOriginalTick() {
        originalTick?.invalidate()
        originalTick = nil
    }

    var threePartRecommendation: String? {
        guard settings.exportMode == .separated, let result else { return nil }
        if result.duration < 60 {
            return "Unified recommended for short clips and speech-heavy audio"
        }
        if settings.preset == .sensitive {
            return "Unified recommended for Sensitive transcriptions"
        }
        return nil
    }

    func formatTime(_ t: TimeInterval) -> String {
        let total = max(0, Int(t.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

extension UTType {
    static var midi: UTType? { UTType("public.midi-audio") }
}
