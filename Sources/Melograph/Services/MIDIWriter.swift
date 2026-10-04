import Foundation

enum MIDIWriter {
    static func data(
        notes: [NoteEvent],
        bpm: Double = 120,
        ppq: Int = 480,
        program: UInt8 = 0,
        title: String = "Melograph"
    ) -> Data {
        let timing = Timing(bpm: bpm, ppq: ppq)
        let track = musicalTrack(
            notes: notes,
            title: title,
            channel: 0,
            program: program,
            timing: timing,
            includeTempo: true
        )
        return smf(format: 0, ppq: ppq, tracks: [track])
    }

    /// Writes a Standard MIDI File format 1 file with a conductor track followed by
    /// Bass, Harmony, and Melody tracks. Unified mode uses the selected program for
    /// all three parts; Separated mode gives Bass and Harmony role-specific voices.
    static func multitrackData(
        notes: [NoteEvent],
        bpm: Double = 120,
        ppq: Int = 480,
        melodyProgram: UInt8 = 0,
        style: ThreePartStyle = .unified,
        title: String = "Melograph"
    ) -> Data {
        let timing = Timing(bpm: bpm, ppq: ppq)
        let parts = NoteSeparator.separate(notes)

        let conductor = conductorTrack(title: title, timing: timing)
        let bassProgram: UInt8 = style == .unified ? melodyProgram : 32
        let harmonyProgram: UInt8 = style == .unified ? melodyProgram : 48
        let bass = musicalTrack(
            notes: parts.bass,
            title: "Bass",
            channel: 0,
            program: bassProgram,
            timing: timing,
            includeTempo: false
        )
        let harmony = musicalTrack(
            notes: parts.harmony,
            title: "Harmony",
            channel: 1,
            program: harmonyProgram,
            timing: timing,
            includeTempo: false
        )
        let melody = musicalTrack(
            notes: parts.melody,
            title: "Melody",
            channel: 2,
            program: melodyProgram,
            timing: timing,
            includeTempo: false
        )

        return smf(format: 1, ppq: ppq, tracks: [conductor, bass, harmony, melody])
    }

    /// Format 1 file: a conductor track, then one musical track per voice.
    static func layeredData(
        voices: [(title: String, notes: [NoteEvent], channel: UInt8, program: UInt8)],
        bpm: Double = 120,
        ppq: Int = 480,
        title: String = "Melograph"
    ) -> Data {
        let timing = Timing(bpm: bpm, ppq: ppq)
        var tracks = [conductorTrack(title: title, timing: timing)]
        for voice in voices {
            tracks.append(
                musicalTrack(
                    notes: voice.notes,
                    title: voice.title,
                    channel: voice.channel,
                    program: voice.program,
                    timing: timing,
                    includeTempo: false
                )
            )
        }
        return smf(format: 1, ppq: ppq, tracks: tracks)
    }

    private struct Timing {
        let ppq: Int
        let usPerQuarter: UInt32
        let ticksPerSecond: Double

        init(bpm: Double, ppq: Int) {
            let safeBPM = max(1, bpm)
            self.ppq = ppq
            self.usPerQuarter = UInt32((60_000_000.0 / safeBPM).rounded())
            self.ticksPerSecond = (safeBPM / 60.0) * Double(ppq)
        }
    }

    private struct MIDIEvent {
        var tick: Int
        var bytes: [UInt8]
        var rank: Int
    }

    private static func conductorTrack(title: String, timing: Timing) -> Data {
        var events = commonMetaEvents(title: title, timing: timing)
        return encodeTrack(events: &events)
    }

    private static func musicalTrack(
        notes: [NoteEvent],
        title: String,
        channel: UInt8,
        program: UInt8,
        timing: Timing,
        includeTempo: Bool
    ) -> Data {
        let safeChannel = min(15, channel)
        // 255 is the in-app Theremin. Clamping it would store Gunshot (127).
        let writtenProgram = GMInstruments.generalMIDIProgram(program)
        let writtenTitle = GMInstruments.trackTitle(title, program: program)
        var events: [MIDIEvent] = includeTempo ? commonMetaEvents(title: writtenTitle, timing: timing) : []

        if !includeTempo {
            events.append(trackNameEvent(writtenTitle, rank: 2))
        }
        if GMInstruments.isTheremin(program) {
            events.append(instrumentNameEvent("Theremin", rank: 3))
        }
        events.append(
            MIDIEvent(tick: 0, bytes: [0xC0 | safeChannel, writtenProgram], rank: 4)
        )

        for note in notes {
            let start = max(0, Int((note.start * timing.ticksPerSecond).rounded()))
            let end = max(start + 1, Int((note.end * timing.ticksPerSecond).rounded()))
            let pitch = min(127, note.pitch)
            events.append(MIDIEvent(tick: start, bytes: [0x90 | safeChannel, pitch, note.midiVelocity], rank: 10))
            events.append(MIDIEvent(tick: end, bytes: [0x80 | safeChannel, pitch, 0], rank: 9))
        }

        return encodeTrack(events: &events)
    }

    private static func commonMetaEvents(title: String, timing: Timing) -> [MIDIEvent] {
        [
            MIDIEvent(
                tick: 0,
                bytes: [
                    0xFF, 0x51, 0x03,
                    UInt8((timing.usPerQuarter >> 16) & 0xFF),
                    UInt8((timing.usPerQuarter >> 8) & 0xFF),
                    UInt8(timing.usPerQuarter & 0xFF),
                ],
                rank: 0
            ),
            MIDIEvent(tick: 0, bytes: [0xFF, 0x58, 0x04, 4, 2, 24, 8], rank: 1),
            trackNameEvent(title, rank: 2),
        ]
    }

    private static func trackNameEvent(_ name: String, rank: Int) -> MIDIEvent {
        metaTextEvent(0x03, name, rank: rank)
    }

    private static func instrumentNameEvent(_ name: String, rank: Int) -> MIDIEvent {
        metaTextEvent(0x04, name, rank: rank)
    }

    private static func metaTextEvent(_ type: UInt8, _ name: String, rank: Int) -> MIDIEvent {
        let nameBytes = Array(name.utf8.prefix(120))
        return MIDIEvent(
            tick: 0,
            bytes: [0xFF, type, UInt8(nameBytes.count)] + nameBytes,
            rank: rank
        )
    }

    private static func encodeTrack(events: inout [MIDIEvent]) -> Data {
        events.sort {
            if $0.tick != $1.tick { return $0.tick < $1.tick }
            return $0.rank < $1.rank
        }

        var track = Data()
        var lastTick = 0
        for event in events {
            appendVLQ(event.tick - lastTick, to: &track)
            track.append(contentsOf: event.bytes)
            lastTick = event.tick
        }
        appendVLQ(0, to: &track)
        track.append(contentsOf: [0xFF, 0x2F, 0x00])
        return track
    }

    private static func smf(format: UInt16, ppq: Int, tracks: [Data]) -> Data {
        var data = Data()
        data.append(contentsOf: Array("MThd".utf8))
        appendU32(6, to: &data)
        appendU16(format, to: &data)
        appendU16(UInt16(tracks.count), to: &data)
        appendU16(UInt16(ppq), to: &data)

        for track in tracks {
            data.append(contentsOf: Array("MTrk".utf8))
            appendU32(UInt32(track.count), to: &data)
            data.append(track)
        }
        return data
    }

    private static func appendU16(_ value: UInt16, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendU32(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendVLQ(_ value: Int, to data: inout Data) {
        var v = UInt32(max(0, value))
        var bytes: [UInt8] = [UInt8(v & 0x7F)]
        v >>= 7
        while v > 0 {
            bytes.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(contentsOf: bytes.reversed())
    }
}
