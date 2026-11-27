import AVFoundation
import AudioToolbox
import Combine
import Foundation

struct AuditionVoice: Equatable {
    var notes: [NoteEvent]
    var channel: UInt8
    var program: UInt8
    var enabled: Bool
}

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
    private var voices: [AuditionVoice] = []
    private var voiceMode = false
    private(set) var duration: TimeInterval = 0
    private var program: UInt8 = 0
    private var exportMode: MIDIExportMode = .singleTrack
    private var threePartStyle: ThreePartStyle = .unified

    var usesVoices: Bool { voiceMode }

    private let bassChannel: UInt8 = 0
    private let harmonyChannel: UInt8 = 1
    private let melodyChannel: UInt8 = 2
    private let bassProgram: UInt8 = 32       // Acoustic Bass
    private let harmonyProgram: UInt8 = 48    // String Ensemble 1

    private let audioEngine = AVAudioEngine()
    private let reverb = AVAudioUnitReverb()
    private let bus = AVAudioMixerNode()
    private let gainNode = AVAudioMixerNode()
    private let theremin = ThereminOscillator()
    private var thereminNode: AVAudioSourceNode?
    private var graphReady = false
    private var synth: AVAudioUnit?
    private var synthReady = false
    private var tick: Timer?
    private var clockAnchor: Date?
    private var clockTime: TimeInterval = 0
    private var lastDispatchTime: TimeInterval = 0
    private var sounding = Set<Int>()
    private var seeking = false

    init() {
        prepareGraph()
        bootstrapAudio()
    }

    static func previewNoteID(_ pitch: UInt8) -> Int {
        -Int(pitch) - 1
    }

    func load(
        notes: [NoteEvent],
        duration: TimeInterval,
        program: UInt8,
        mode: MIDIExportMode = .singleTrack,
        threePartStyle: ThreePartStyle = .unified
    ) {
        stop()
        voiceMode = false
        voices = []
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

    /// Swaps the note list without jumping the playhead back to the start.
    func replaceNotes(_ notes: [NoteEvent], duration: TimeInterval) {
        let wasPlaying = isPlaying
        let time = currentTime
        if wasPlaying {
            isPlaying = false
            clockAnchor = nil
            stopTick()
            allSoundOff()
            sounding.removeAll()
        }
        voiceMode = false
        voices = []
        self.notes = notes.sorted { $0.start < $1.start }
        self.duration = max(duration, notes.map(\.end).max() ?? 0)
        playbackNotes = makePlaybackNotes(
            notes: notes,
            mode: exportMode,
            melodyProgram: program,
            threePartStyle: threePartStyle
        )
        let clamped = min(max(0, time), max(0, self.duration))
        currentTime = clamped
        lastDispatchTime = clamped
        clockTime = clamped
        if wasPlaying {
            isPlaying = true
            clockAnchor = Date()
            sendPrograms()
            startHeldNotes(at: clamped)
            startTick()
        }
    }

    /// Plays several MIDI parts at once. Channel 2 is the interference voice the keyboard follows.
    func load(voices: [AuditionVoice], duration: TimeInterval) {
        stop()
        applyVoices(voices, duration: duration)
    }

    func updateAudition(voices: [AuditionVoice], duration: TimeInterval) {
        let wasPlaying = isPlaying
        let time = min(max(0, currentTime), max(0, duration))
        if wasPlaying {
            isPlaying = false
            clockAnchor = nil
            stopTick()
            allSoundOff()
            sounding.removeAll()
        }
        applyVoices(voices, duration: duration)
        currentTime = time
        lastDispatchTime = time
        clockTime = time
        if wasPlaying {
            isPlaying = true
            clockAnchor = Date()
            sendPrograms()
            startHeldNotes(at: time)
            startTick()
        }
    }

    private func applyVoices(_ voices: [AuditionVoice], duration: TimeInterval) {
        voiceMode = true
        self.voices = voices
        self.duration = max(0, duration)
        playbackNotes = makeVoicePlayback(voices)
        if let interference = voices.first(where: { $0.channel == 2 && $0.enabled }) {
            notes = interference.notes
        } else {
            notes = []
        }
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
        applyVolume()
        ensureEngineRunning()
        let (channel, voiceProgram) = previewRoute()
        if GMInstruments.isTheremin(voiceProgram) {
            theremin.noteOn(pitch: pitch, velocity: 96, noteID: Self.previewNoteID(pitch))
            return
        }
        guard let au = synthAU else { return }
        sendProgram(voiceProgram, channel: channel)
        MusicDeviceMIDIEvent(au, UInt32(0x90 | channel), UInt32(pitch), 96, 0)
    }

    func previewOff(_ pitch: UInt8) {
        theremin.noteOff(noteID: Self.previewNoteID(pitch))
        guard let au = synthAU else { return }
        let (channel, _) = previewRoute()
        MusicDeviceMIDIEvent(au, UInt32(0x80 | channel), UInt32(pitch), 0, 0)
    }

    private func previewRoute() -> (UInt8, UInt8) {
        if voiceMode, let voice = voices.first(where: { $0.channel == 2 }) ?? voices.first {
            return (voice.channel, voice.program)
        }
        let channel: UInt8 = exportMode == .separated ? melodyChannel : 0
        return (channel, program)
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

    private func makeVoicePlayback(_ voices: [AuditionVoice]) -> [PlaybackNote] {
        var result: [PlaybackNote] = []
        var nextID = 0
        for voice in voices where voice.enabled {
            for note in voice.notes {
                var copy = note
                copy.id = nextID
                nextID += 1
                result.append(PlaybackNote(note: copy, channel: voice.channel, program: voice.program))
            }
        }
        return result.sorted {
            if $0.note.start != $1.note.start { return $0.note.start < $1.note.start }
            if $0.channel != $1.channel { return $0.channel < $1.channel }
            return $0.note.pitch < $1.note.pitch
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

    /// DLS keeps the chamber reverb. Theremin goes straight to the volume control
    /// in the engine's own format, so a pure tone is not fuzzed or resampled sideways.
    private func prepareGraph() {
        guard !graphReady else { return }
        graphReady = true
        let node = theremin.makeNode()
        thereminNode = node
        audioEngine.attach(bus)
        audioEngine.attach(reverb)
        audioEngine.attach(gainNode)
        audioEngine.attach(node)
        reverb.loadFactoryPreset(.mediumChamber)
        reverb.wetDryMix = 18
        audioEngine.connect(bus, to: reverb, format: nil)
        audioEngine.connect(reverb, to: gainNode, format: nil)
        audioEngine.connect(node, to: gainNode, format: nil)
        audioEngine.connect(gainNode, to: audioEngine.mainMixerNode, format: nil)
        let mixerRate = audioEngine.mainMixerNode.outputFormat(forBus: 0).sampleRate
        if mixerRate > 0 { theremin.setSampleRate(mixerRate) }
        applyVolume()
        do {
            audioEngine.prepare()
            try audioEngine.start()
            let rate = node.outputFormat(forBus: 0).sampleRate
            if rate > 0 { theremin.setSampleRate(rate) }
            engineLabel = "Theremin"
        } catch {
            engineLabel = "No synth"
        }
    }

    private func attachSynth(_ unit: AVAudioUnit) {
        prepareGraph()
        synth = unit
        audioEngine.attach(unit)
        audioEngine.connect(unit, to: bus, format: nil)
        applyVolume()
        do {
            audioEngine.prepare()
            try audioEngine.start()
            synthReady = true
            if let rate = thereminNode?.outputFormat(forBus: 0).sampleRate, rate > 0 {
                theremin.setSampleRate(rate)
            }
            engineLabel = "DLS + Theremin"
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
        if voiceMode {
            let channels = voices.map(\.channel)
            return channels.isEmpty ? [0] : channels
        }
        return exportMode == .separated ? [bassChannel, harmonyChannel, melodyChannel] : [0]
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
        guard !GMInstruments.isTheremin(program) else { return }
        guard let au = synthAU else { return }
        let status = UInt32(0xB0 | channel)
        MusicDeviceMIDIEvent(au, status, 0, 0, 0)   // Bank MSB (GM)
        MusicDeviceMIDIEvent(au, status, 32, 0, 0)  // Bank LSB
        MusicDeviceMIDIEvent(au, UInt32(0xC0 | channel), UInt32(GMInstruments.generalMIDIProgram(program)), 0, 0)
    }

    private func sendPrograms() {
        if voiceMode {
            for voice in voices {
                sendProgram(voice.program, channel: voice.channel)
            }
            return
        }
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
        if GMInstruments.isTheremin(item.program) {
            theremin.noteOn(pitch: item.note.pitch, velocity: item.note.midiVelocity, noteID: item.note.id)
            sounding.insert(item.note.id)
            return
        }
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
        if GMInstruments.isTheremin(item.program) {
            theremin.noteOff(noteID: item.note.id)
            sounding.remove(item.note.id)
            return
        }
        guard let au = synthAU else { return }
        sounding.remove(item.note.id)
        // A scale can land two notes on one pitch. Hold the key until the last of them ends.
        let stillHeld = playbackNotes.contains { other in
            other.channel == item.channel
                && other.note.pitch == item.note.pitch
                && sounding.contains(other.note.id)
        }
        if stillHeld { return }
        MusicDeviceMIDIEvent(au, UInt32(0x80 | item.channel), UInt32(item.note.pitch), 0, 0)
    }

    private func allSoundOff() {
        theremin.allOff()
        guard let au = synthAU else { return }
        // Clear every channel this player has used, so a mode change cannot leave a note hanging.
        var channels: Set<UInt8> = [0, 1, 2]
        for voice in voices {
            channels.insert(voice.channel)
        }
        for channel in channels {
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
