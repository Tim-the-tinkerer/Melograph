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
    static let melographOpenXOR = Notification.Name("melographOpenXOR")
}

enum MelographWorkspace: String, CaseIterable, Identifiable {
    case transcribe = "Transcribe"
    case xor = "XOR"

    var id: String { rawValue }
}

enum XORSlot: Equatable {
    case a
    case b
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
            } else if oldValue.scale != settings.scale
                || (settings.scale != .chromatic && oldValue.root != settings.root),
                result != nil {
                applyScale()
            } else if oldValue.preset != settings.preset, result != nil {
                Task { await redecode() }
            }
        }
    }
    @Published var result: Transcription?
    /// When on, a click in the transcription roll removes that note.
    @Published var editingNotes = false
    /// Bumps when a new detection replaces the note list, so Undo cannot put old notes back.
    @Published private(set) var editEpoch = 0
    @Published var originalPlaying = false
    @Published var originalPlayer: AVPlayer?
    @Published var progressText = "Loading model…"
    /// Sensitivity changes re-decode saved activations. That is not a second transcription.
    @Published var isUpdatingNotes = false
    @Published var workspace: MelographWorkspace = .transcribe
    @Published var xorA: MIDISequence?
    @Published var xorB: MIDISequence?
    @Published var xorMix: XORMix?
    @Published var xorError: String?
    @Published var xorGrid: XORGrid = .sixteenth {
        didSet {
            guard oldValue != xorGrid else { return }
            scheduleXORWork(recompute: true, restart: true)
        }
    }
    @Published var xorExport: XORExportMode = .interference
    /// Lead 2 (sawtooth). A distinct timbre so the interference reads as its own voice.
    @Published var xorProgram: UInt8 = 81 {
        didSet {
            guard oldValue != xorProgram else { return }
            scheduleXORWork(recompute: false, restart: false)
        }
    }
    @Published var hearA = false {
        didSet { guard oldValue != hearA else { return }; scheduleXORWork(recompute: false, restart: false) }
    }
    @Published var hearB = false {
        didSet { guard oldValue != hearB else { return }; scheduleXORWork(recompute: false, restart: false) }
    }
    @Published var hearInterference = true {
        didSet {
            guard oldValue != hearInterference else { return }
            scheduleXORWork(recompute: false, restart: false)
        }
    }

    private var originalTick: Timer?
    private var xorTail: Task<Void, Never> = Task {}
    private var originalEndObserver: NSObjectProtocol?
    private var originalCopy: URL?
    private var lastWAV: Data?
    private var lastAudio: LoadedAudio?
    /// Pitches as Basic Pitch detected them. The scale is applied on top of this list.
    private var detectedNotes: [NoteEvent] = []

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
            if isUpdatingNotes { return "Updating notes…" }
            let pct = Int((engine.progress * 100).rounded())
            if engine.backend.contains("cores") {
                return "Transcribing… \(pct)% · \(engine.backend)"
            }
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
        if workspace == .xor {
            presentMIDIPanel(replacing: nil, allowPair: true)
            return
        }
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
        if Self.isMIDIFile(url) {
            appendXOR(items: [(url, nil)])
            return
        }
        if workspace != .transcribe {
            workspace = .transcribe
        }
        midiPlayer.stop()
        stopOriginal()
        editEpoch += 1
        isUpdatingNotes = false
        phase = .loading
        progressText = AudioLoader.looksLikeVideo(url) ? "Reading video…" : "Reading audio…"
        detectedNotes = []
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
            let title = url.deletingPathExtension().lastPathComponent
            detectedNotes = output.notes
            let audible = settings.scale.applied(to: output.notes, root: settings.root)
            let midi = MIDIWriter.data(
                notes: audible,
                program: settings.program,
                title: title
            )
            let transcription = Transcription(
                title: title,
                sourceURL: url,
                originalAudioURL: copy,
                duration: max(audio.duration, output.duration),
                notes: audible,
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
        editEpoch += 1
        isUpdatingNotes = true
        phase = .transcribing
        progressText = "Updating notes…"
        defer { isUpdatingNotes = false }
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
        if workspace == .transcribe {
            seekOriginal(to: time)
        }
    }

    func saveMIDI() {
        if workspace == .xor {
            saveXOR()
            return
        }
        guard let result else { return }
        let mode = settings.exportMode
        let style = settings.threePartStyle
        let program = settings.program
        let panel = NSSavePanel()
        panel.title = "Export MIDI"
        panel.nameFieldStringValue = transcriptionExportName(
            title: result.title,
            mode: mode,
            style: style,
            scale: settings.scale,
            root: settings.root
        )
        panel.allowedContentTypes = [UTType.midi ?? UTType(filenameExtension: "mid") ?? .data]
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let data: Data
                switch mode {
                case .singleTrack:
                    data = result.midiData
                case .separated:
                    data = MIDIWriter.multitrackData(
                        notes: result.notes,
                        melodyProgram: program,
                        style: style,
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
        guard workspace == .transcribe else { return }
        midiPlayer.load(
            notes: transcription.notes,
            duration: transcription.duration,
            program: settings.program,
            mode: settings.exportMode,
            threePartStyle: settings.threePartStyle
        )
    }

    func removeTranscribedNote(id: Int, undoManager: UndoManager?) {
        guard workspace == .transcribe, var current = result else { return }
        guard let index = detectedNotes.firstIndex(where: { $0.id == id }) else { return }
        let removed = detectedNotes.remove(at: index)
        storeNotes(detectedNotes, in: &current)
        undoManager?.registerUndo(withTarget: self) { controller in
            controller.restoreTranscribedNote(removed, undoManager: undoManager)
        }
        undoManager?.setActionName("Remove Note")
    }

    func restoreTranscribedNote(_ note: NoteEvent, undoManager: UndoManager?) {
        guard workspace == .transcribe, var current = result else { return }
        guard !detectedNotes.contains(where: { $0.id == note.id }) else { return }
        detectedNotes.append(note)
        detectedNotes.sort { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.pitch < rhs.pitch
        }
        storeNotes(detectedNotes, in: &current)
        undoManager?.registerUndo(withTarget: self) { controller in
            controller.removeTranscribedNote(id: note.id, undoManager: undoManager)
        }
        undoManager?.setActionName("Remove Note")
    }

    private func storeNotes(_ notes: [NoteEvent], in current: inout Transcription) {
        assignAudibleNotes(notes, to: &current)
        result = current
        midiPlayer.replaceNotes(current.notes, duration: current.duration)
    }

    private func applyNotes(_ notes: [NoteEvent], duration: TimeInterval, backend: String) {
        guard var current = result, let audio = lastAudio else { return }
        current.duration = max(audio.duration, duration)
        current.backend = backend
        assignAudibleNotes(notes, to: &current)
        result = current
        configureMIDIPlayback(current)
    }

    /// Keeps the detected pitches, then shows, plays, and exports the scale-snapped notes.
    private func applyScale() {
        guard workspace == .transcribe, var current = result else { return }
        assignAudibleNotes(detectedNotes, to: &current)
        result = current
        midiPlayer.replaceNotes(current.notes, duration: current.duration)
    }

    private func assignAudibleNotes(_ raw: [NoteEvent], to current: inout Transcription) {
        detectedNotes = raw
        let audible = settings.scale.applied(to: raw, root: settings.root)
        current.notes = audible
        current.program = settings.program
        current.midiData = MIDIWriter.data(notes: audible, program: settings.program, title: current.title)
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

    func setWorkspace(_ next: MelographWorkspace) {
        guard workspace != next else { return }
        if recorder.isRecording {
            recorder.cancel()
        }
        stopAll()
        workspace = next
        switch next {
        case .transcribe:
            if let result {
                configureMIDIPlayback(result)
            }
        case .xor:
            refreshXORPlayback(restart: true)
        }
    }

    func beginXORImport() {
        if workspace != .xor {
            setWorkspace(.xor)
        }
        presentMIDIPanel(replacing: nil, allowPair: true)
    }

    func presentMIDIPanel(replacing slot: XORSlot?, allowPair: Bool) {
        let panel = NSOpenPanel()
        panel.title = allowPair ? "XOR Two MIDI Files" : (slot == .b ? "Choose Voice B" : "Choose Voice A")
        panel.prompt = "Choose"
        panel.allowsMultipleSelection = allowPair
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = Self.midiTypes
        panel.allowsOtherFileTypes = true
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in
                guard let self else { return }
                if allowPair, urls.count >= 2 {
                    self.appendXOR(items: [(urls[0], .a), (urls[1], .b)])
                } else if let url = urls.first {
                    self.appendXOR(items: [(url, slot)])
                }
            }
        }
    }

    func openFiles(_ urls: [URL]) {
        let midis = urls.filter(Self.isMIDIFile)
        let others = urls.filter { !Self.isMIDIFile($0) }
        if !midis.isEmpty && others.isEmpty {
            if midis.count >= 2 {
                appendXOR(items: [(midis[0], .a), (midis[1], .b)])
            } else {
                appendXOR(items: [(midis[0], nil)])
            }
            return
        }
        if let url = others.first ?? urls.first {
            Task { await load(url: url) }
        }
    }

    func clearXOR(_ slot: XORSlot) {
        stopAll()
        switch slot {
        case .a: xorA = nil
        case .b: xorB = nil
        }
        xorError = nil
        recomputeXOR(restart: true)
    }

    var xorStatusLine: String {
        if let xorError { return xorError }
        if let mix = xorMix {
            if mix.notes.isEmpty {
                return "Interference is silent. The two grids match."
            }
            return "\(mix.notes.count) interference notes · \(formatTime(mix.duration))"
        }
        if xorA == nil && xorB == nil {
            return "Drop two MIDI files"
        }
        return "Choose a second MIDI file"
    }

    var xorCanPlay: Bool {
        if hearInterference, let mix = xorMix, !mix.notes.isEmpty { return true }
        if hearA, let notes = xorA?.notes, !notes.isEmpty { return true }
        if hearB, let notes = xorB?.notes, !notes.isEmpty { return true }
        return false
    }

    static func isMIDIFile(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "mid", "midi", "kar": return true
        default: return false
        }
    }

    static var midiTypes: [UTType] {
        if let midi = UTType.midi { return [midi] }
        return [.data]
    }

    func appendXOR(items: [(URL, XORSlot?)]) {
        guard !items.isEmpty else { return }
        if recorder.isRecording {
            recorder.cancel()
        }
        stopAll()
        if workspace != .xor {
            workspace = .xor
        }
        for (index, item) in items.enumerated() {
            let previous = xorTail
            let url = item.0
            let slot = item.1
            let recompute = index == items.count - 1
            xorTail = Task { @MainActor in
                await previous.value
                await self.readXOR(url, slot: slot, recompute: recompute)
            }
        }
    }

    private func readXOR(_ url: URL, slot: XORSlot?, recompute: Bool) async {
        var readError: String?
        do {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let title = url.deletingPathExtension().lastPathComponent
            let sequence = try MIDIReader.read(data: data, title: title)
            let target: XORSlot
            if let slot {
                target = slot
            } else if xorA == nil {
                target = .a
            } else {
                target = .b
            }
            switch target {
            case .a: xorA = sequence
            case .b: xorB = sequence
            }
            xorError = nil
        } catch {
            readError = error.localizedDescription
        }
        if recompute {
            recomputeXOR(restart: true)
        }
        if let readError {
            xorError = readError
        }
    }

    /// UI bindings update published state. Defer playback so that work is not nested inside the update.
    private func scheduleXORWork(recompute: Bool, restart: Bool) {
        Task { @MainActor in
            if recompute {
                self.recomputeXOR(restart: restart)
            } else {
                self.refreshXORPlayback(restart: restart)
            }
        }
    }

    private func recomputeXOR(restart: Bool) {
        guard let a = xorA, let b = xorB else {
            xorMix = nil
            if workspace == .xor {
                midiPlayer.load(voices: [], duration: 0)
            }
            return
        }
        do {
            xorMix = try NoteVelocityXOR.interfere(a: a, b: b, grid: xorGrid)
            xorError = nil
            refreshXORPlayback(restart: restart)
        } catch {
            xorMix = nil
            xorError = error.localizedDescription
            if workspace == .xor {
                midiPlayer.load(voices: [], duration: 0)
            }
        }
    }

    private func refreshXORPlayback(restart: Bool) {
        guard workspace == .xor else { return }
        guard let mix = xorMix, let a = xorA, let b = xorB else {
            midiPlayer.load(voices: [], duration: 0)
            return
        }
        let voices = [
            AuditionVoice(notes: a.notes, channel: 0, program: a.auditionProgram(fallback: 0), enabled: hearA),
            AuditionVoice(notes: b.notes, channel: 1, program: b.auditionProgram(fallback: 48), enabled: hearB),
            AuditionVoice(notes: mix.notes, channel: 2, program: xorProgram, enabled: hearInterference),
        ]
        if restart || !midiPlayer.usesVoices {
            midiPlayer.load(voices: voices, duration: mix.duration)
        } else {
            midiPlayer.updateAudition(voices: voices, duration: mix.duration)
        }
    }

    private func saveXOR() {
        guard let a = xorA, let b = xorB, xorMix != nil else { return }
        let mode = xorExport
        let panel = NSSavePanel()
        panel.title = "Export Interference"
        panel.nameFieldStringValue = xorExportName(a: a, b: b, mode: mode)
        panel.allowedContentTypes = Self.midiTypes
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                guard let self, let mix = self.xorMix, let voiceA = self.xorA, let voiceB = self.xorB else { return }
                do {
                    let data = self.xorMIDIData(
                        mix: mix,
                        a: voiceA,
                        b: voiceB,
                        mode: mode,
                        program: self.xorProgram
                    )
                    try data.write(to: url)
                } catch {
                    self.xorError = error.localizedDescription
                }
            }
        }
    }

    private func transcriptionExportName(
        title: String,
        mode: MIDIExportMode,
        style: ThreePartStyle,
        scale: PitchScale,
        root: Int
    ) -> String {
        let base = safeFileName(title)
        let modeName: String
        switch mode {
        case .singleTrack:
            modeName = "Single Track"
        case .separated:
            modeName = "3 Parts \(style.rawValue)"
        }
        guard scale != .chromatic else { return "\(base) \(modeName).mid" }
        return "\(base) \(modeName) \(scale.selectionLabel(root: root)).mid"
    }

    private func xorExportName(a: MIDISequence, b: MIDISequence, mode: XORExportMode) -> String {
        "\(safeFileName(a.title))-XOR-\(safeFileName(b.title)) \(mode.rawValue).mid"
    }

    private func xorMIDIData(
        mix: XORMix,
        a: MIDISequence,
        b: MIDISequence,
        mode: XORExportMode,
        program: UInt8
    ) -> Data {
        switch mode {
        case .interference:
            return MIDIWriter.data(notes: mix.notes, bpm: mix.bpm, program: program, title: "Interference")
        case .trio:
            return MIDIWriter.layeredData(
                voices: [
                    (title: "Voice A", notes: a.notes, channel: 0, program: a.auditionProgram(fallback: 0)),
                    (title: "Voice B", notes: b.notes, channel: 1, program: b.auditionProgram(fallback: 48)),
                    (title: "Interference", notes: mix.notes, channel: 2, program: program),
                ],
                bpm: mix.bpm,
                title: "\(a.title) XOR \(b.title)"
            )
        }
    }

    private func safeFileName(_ name: String) -> String {
        let cleaned = name
            .components(separatedBy: CharacterSet(charactersIn: "/:\\"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "MIDI" : cleaned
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
