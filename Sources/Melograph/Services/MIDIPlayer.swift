import AVFoundation
import AudioToolbox
import Combine
import Foundation

@MainActor
final class MIDIPlayer: ObservableObject {
    @Published var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    @Published var volume: Double = 0.85 {
        didSet { applyVolume() }
    }
    @Published var rate: Float = 1.0 {
        didSet { resyncClock() }
    }
    @Published var looping = false
    @Published private(set) var engineLabel = "—"

    private struct PlaybackNote {
        var note: NoteEvent
        var channel: UInt8
        var program: UInt8
    }

    private var notes: [NoteEvent] = []
    private var playbackNotes: [PlaybackNote] = []
    private(set) var duration: TimeInterval = 0
    private var program: UInt8 = 0
    private var exportMode: MIDIExportMode = .singleTrack
    private var threePartStyle: ThreePartStyle = .unified

    private let bassChannel: UInt8 = 0
    private let harmonyChannel: UInt8 = 1
    private let melodyChannel: UInt8 = 2
    private let bassProgram: UInt8 = 32       // Acoustic Bass
    private let harmonyProgram: UInt8 = 48    // String Ensemble 1

    private let audioEngine = AVAudioEngine()
    private let reverb = AVAudioUnitReverb()
    private let gainNode = AVAudioMixerNode()
    private var synth: AVAudioUnit?
    private var synthReady = false
    private var tick: Timer?
    private var clockAnchor: Date?
    private var clockTime: TimeInterval = 0
    private var lastDispatchTime: TimeInterval = 0
    private var sounding = Set<Int>()
    private var seeking = false

    init() {
        bootstrapAudio()
    }

    func load(
        notes: [NoteEvent],
        duration: TimeInterval,
        program: UInt8,
        mode: MIDIExportMode = .singleTrack,
        threePartStyle: ThreePartStyle = .unified
    ) {
        stop()
        self.notes = notes.sorted { $0.start < $1.start }
        self.duration = max(duration, notes.map(\.end).max() ?? 0)
        self.program = program
        self.exportMode = mode
        self.threePartStyle = threePartStyle
        self.playbackNotes = makePlaybackNotes(
            notes: notes,
            mode: mode,
            melodyProgram: program,
            threePartStyle: threePartStyle
        )
        currentTime = 0
        lastDispatchTime = 0
        sendPrograms()
    }

    func togglePlay() {
        if isPlaying { pause() } else { play() }
    }

    func play() {
        guard !playbackNotes.isEmpty else { return }
        ensureEngineRunning()
        applyVolume()
        sendPrograms()
        if currentTime >= duration { currentTime = 0 }
        lastDispatchTime = currentTime
        clockTime = currentTime
        clockAnchor = Date()
        isPlaying = true
        startHeldNotes(at: currentTime)
        startTick()
    }

    func pause() {
        isPlaying = false
        clockAnchor = nil
        allSoundOff()
        sounding.removeAll()
        stopTick()
    }

    func stop() {
        isPlaying = false
        clockAnchor = nil
        allSoundOff()
        sounding.removeAll()
        stopTick()
        currentTime = 0
        lastDispatchTime = 0
    }

    func seek(to time: TimeInterval) {
        let t = min(max(0, time), max(0, duration))
        currentTime = t
        lastDispatchTime = t
        clockTime = t
        clockAnchor = isPlaying ? Date() : nil
        allSoundOff()
        sounding.removeAll()
        if isPlaying {
            sendPrograms()
            startHeldNotes(at: t)
        }
    }

    func activePitches() -> Set<UInt8> {
        Set(notes.filter { $0.start <= currentTime && currentTime < $0.end }.map(\.pitch))
    }

    func previewOn(_ pitch: UInt8) {
        guard let au = synthAU else { return }
        applyVolume()
        let channel = exportMode == .separated ? melodyChannel : 0
        sendProgram(program, channel: channel)
        MusicDeviceMIDIEvent(au, UInt32(0x90 | channel), UInt32(pitch), 96, 0)
    }

    func previewOff(_ pitch: UInt8) {
        guard let au = synthAU else { return }
        let channel = exportMode == .separated ? melodyChannel : 0
        MusicDeviceMIDIEvent(au, UInt32(0x80 | channel), UInt32(pitch), 0, 0)
    }

    private var synthAU: AudioUnit? { synth?.audioUnit }

    private func makePlaybackNotes(
        notes: [NoteEvent],
        mode: MIDIExportMode,
        melodyProgram: UInt8,
        threePartStyle: ThreePartStyle
    ) -> [PlaybackNote] {
        switch mode {
        case .singleTrack:
            return notes.map { PlaybackNote(note: $0, channel: 0, program: melodyProgram) }
        case .separated:
            let parts = NoteSeparator.separate(notes)
            let bassVoice = threePartStyle == .unified ? melodyProgram : bassProgram
            let harmonyVoice = threePartStyle == .unified ? melodyProgram : harmonyProgram
            var result: [PlaybackNote] = []
            result.reserveCapacity(parts.totalCount)
            result.append(contentsOf: parts.bass.map { PlaybackNote(note: $0, channel: bassChannel, program: bassVoice) })
            result.append(contentsOf: parts.harmony.map { PlaybackNote(note: $0, channel: harmonyChannel, program: harmonyVoice) })
            result.append(contentsOf: parts.melody.map { PlaybackNote(note: $0, channel: melodyChannel, program: melodyProgram) })
            return result.sorted {
                if $0.note.start != $1.note.start { return $0.note.start < $1.note.start }
                if $0.channel != $1.channel { return $0.channel < $1.channel }
                return $0.note.pitch < $1.note.pitch
            }
        }
    }

    private func bootstrapAudio() {
        let desc = AudioComponentDescription(
            componentType: kAudioUnitType_MusicDevice,
            componentSubType: kAudioUnitSubType_DLSSynth,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        AVAudioUnit.instantiate(with: desc, options: []) { [weak self] unit, _ in
            Task { @MainActor in
                guard let self, let unit else {
                    self?.engineLabel = "No synth"
                    return
                }
                self.attachSynth(unit)
            }
        }
    }

    private func attachSynth(_ unit: AVAudioUnit) {
        synth = unit
        audioEngine.attach(unit)
        audioEngine.attach(reverb)
        audioEngine.attach(gainNode)
        reverb.loadFactoryPreset(.mediumChamber)
        reverb.wetDryMix = 18
        audioEngine.connect(unit, to: reverb, format: nil)
        audioEngine.connect(reverb, to: gainNode, format: nil)
        audioEngine.connect(gainNode, to: audioEngine.mainMixerNode, format: nil)
        applyVolume()
        do {
            audioEngine.prepare()
            try audioEngine.start()
            synthReady = true
            engineLabel = "DLS Synth"
            sendPrograms()
        } catch {
            engineLabel = "No synth"
        }
    }

    private func ensureEngineRunning() {
        if !audioEngine.isRunning {
            try? audioEngine.start()
        }
    }

    private var activeChannels: [UInt8] {
        exportMode == .separated ? [bassChannel, harmonyChannel, melodyChannel] : [0]
    }

    private func applyVolume() {
        let amp = Float(max(0, min(1, volume)))
        gainNode.outputVolume = amp * amp
        guard let au = synthAU else { return }
        let cc = UInt32((amp * 127).rounded())
        for channel in activeChannels {
            MusicDeviceMIDIEvent(au, UInt32(0xB0 | channel), 7, cc, 0)
            MusicDeviceMIDIEvent(au, UInt32(0xB0 | channel), 11, 127, 0)
        }
    }

    private func sendProgram(_ program: UInt8, channel: UInt8) {
        guard let au = synthAU else { return }
        let status = UInt32(0xB0 | channel)
        MusicDeviceMIDIEvent(au, status, 0, 0, 0)   // Bank MSB (GM)
        MusicDeviceMIDIEvent(au, status, 32, 0, 0)  // Bank LSB
        MusicDeviceMIDIEvent(au, UInt32(0xC0 | channel), UInt32(program), 0, 0)
    }

    private func sendPrograms() {
        if exportMode == .separated {
            let bassVoice = threePartStyle == .unified ? program : bassProgram
            let harmonyVoice = threePartStyle == .unified ? program : harmonyProgram
            sendProgram(bassVoice, channel: bassChannel)
            sendProgram(harmonyVoice, channel: harmonyChannel)
            sendProgram(program, channel: melodyChannel)
        } else {
            sendProgram(program, channel: 0)
        }
    }

    private func resyncClock() {
        guard isPlaying else { return }
        clockTime = currentTime
        clockAnchor = Date()
    }

    private func startHeldNotes(at time: TimeInterval) {
        for item in playbackNotes where item.note.start <= time && time < item.note.end {
            startNote(item)
        }
    }

    private func startNote(_ item: PlaybackNote) {
        guard let au = synthAU else { return }
        MusicDeviceMIDIEvent(
            au,
            UInt32(0x90 | item.channel),
            UInt32(item.note.pitch),
            UInt32(item.note.midiVelocity),
            0
        )
        sounding.insert(item.note.id)
    }

    private func stopNote(_ item: PlaybackNote) {
        guard let au = synthAU else { return }
        MusicDeviceMIDIEvent(au, UInt32(0x80 | item.channel), UInt32(item.note.pitch), 0, 0)
        sounding.remove(item.note.id)
    }

    private func allSoundOff() {
        guard let au = synthAU else { return }
        // Clear all three channels, even if the mode has just changed, so switching
        // between Single Track and 3 Parts can never leave a hanging note behind.
        for channel in [UInt8(0), UInt8(1), UInt8(2)] {
            MusicDeviceMIDIEvent(au, UInt32(0xB0 | channel), 123, 0, 0)
            MusicDeviceMIDIEvent(au, UInt32(0xB0 | channel), 120, 0, 0)
        }
    }

    private func dispatchNotes(from t0: TimeInterval, to t1: TimeInterval) {
        if t1 < t0 {
            allSoundOff()
            sounding.removeAll()
            startHeldNotes(at: t1)
            return
        }
        for item in playbackNotes {
            if item.note.start > t0 && item.note.start <= t1 { startNote(item) }
            if item.note.end > t0 && item.note.end <= t1 { stopNote(item) }
        }
    }

    private func startTick() {
        stopTick()
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncPosition()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        tick = timer
    }

    private func stopTick() {
        tick?.invalidate()
        tick = nil
    }

    private func syncPosition() {
        guard isPlaying else { return }
        let now: TimeInterval
        if let clockAnchor {
            now = clockTime + Date().timeIntervalSince(clockAnchor) * TimeInterval(max(0.25, min(2, rate)))
        } else {
            now = currentTime
        }
        if looping, duration > 0, now >= duration {
            allSoundOff()
            sounding.removeAll()
            currentTime = 0
            lastDispatchTime = 0
            clockTime = 0
            clockAnchor = Date()
            sendPrograms()
            startHeldNotes(at: 0)
            return
        }
        if now >= duration {
            stop()
            return
        }
        dispatchNotes(from: lastDispatchTime, to: now)
        lastDispatchTime = now
        currentTime = now
    }
}
