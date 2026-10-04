import Foundation

/// Checks the MIDI reader and the note-velocity XOR. Run with `--xor-self-test`.
enum XORSelfTest {
    static func run() -> Int32 {
        var failures: [String] = []
        func expect(_ condition: Bool, _ message: String) {
            if !condition {
                failures.append(message)
                print("FAIL \(message)")
            }
        }

        expect(UInt8(100) ^ UInt8(64) == 36, "100 XOR 64 should be 36")
        testInstruments(expect)
        for velocity in 1...127 {
            let note = NoteEvent(id: 0, start: 0, duration: 1, pitch: 60, amplitude: 1, velocity: UInt8(velocity))
            expect(note.midiVelocity == UInt8(velocity), "velocity \(velocity) should survive")
        }

        do {
            try testRoundTrip(expect)
            try testRunningStatus(expect)
            try testControlChangeRunningStatus(expect)
            try testTempo(expect)
            try testSMPTE(expect)
            try testXOR(expect)
            try testThereminExport(expect)
            try testGarbage(expect)
        } catch {
            failures.append("threw \(error.localizedDescription)")
            print("FAIL threw \(error.localizedDescription)")
        }

        if failures.isEmpty {
            print("XOR self-test passed")
            return 0
        }
        print("XOR self-test failed (\(failures.count))")
        return 1
    }

    private static func testRoundTrip(_ expect: (Bool, String) -> Void) throws {
        let notes = [
            note(pitch: 60, start: 0, duration: 0.5, velocity: 100),
            note(pitch: 64, start: 0.5, duration: 0.25, velocity: 36),
            note(pitch: 67, start: 0.5, duration: 0.25, velocity: 127),
        ]
        let data = MIDIWriter.data(notes: notes, bpm: 120, program: 81, title: "Round")
        let read = try MIDIReader.read(data: data, title: "Round")
        expect(read.notes.count == 3, "round trip note count \(read.notes.count)")
        expect(read.hasProgram && read.program == 81, "round trip program \(read.program)")
        expect(abs(read.bpm - 120) < 0.01, "round trip bpm \(read.bpm)")
        for (got, want) in zip(read.notes, notes) {
            expect(got.pitch == want.pitch, "pitch \(got.pitch) vs \(want.pitch)")
            expect(got.midiVelocity == want.midiVelocity, "velocity \(got.midiVelocity) vs \(want.midiVelocity)")
            expect(abs(got.start - want.start) < 0.002, "start \(got.start) vs \(want.start)")
            expect(abs(got.duration - want.duration) < 0.002, "duration \(got.duration) vs \(want.duration)")
        }
    }

    private static func testRunningStatus(_ expect: (Bool, String) -> Void) throws {
        // Note on, then a velocity-0 note-on under running status (a note off),
        // then another note that also relies on running status.
        let track = Data([
            0x00, 0xFF, 0x51, 0x03, 0x07, 0xA1, 0x20,
            0x00, 0xC0, 0x05,
            0x00, 0x90, 0x3C, 0x64,
            0x78, 0x3C, 0x00,
            0x00, 0x40, 0x7F,
            0x81, 0x70, 0x40, 0x00,
            0x00, 0xFF, 0x2F, 0x00,
        ])
        let read = try MIDIReader.read(data: smf(tracks: [track]), title: "Run")
        expect(read.notes.count == 2, "running status notes \(describe(read.notes))")
        expect(read.program == 5 && read.hasProgram, "running status program")
        if read.notes.count == 2 {
            expect(read.notes[0].pitch == 60 && read.notes[0].midiVelocity == 100, "first running note")
            expect(abs(read.notes[0].start) < 0.001 && abs(read.notes[0].duration - 0.125) < 0.002, "first running time")
            expect(read.notes[1].pitch == 64 && read.notes[1].midiVelocity == 127, "second running note")
            expect(abs(read.notes[1].start - 0.125) < 0.002 && abs(read.notes[1].duration - 0.25) < 0.002, "second running time")
        }
    }

    private static func testControlChangeRunningStatus(_ expect: (Bool, String) -> Void) throws {
        let track = Data([
            0x00, 0xFF, 0x51, 0x03, 0x07, 0xA1, 0x20,
            0x00, 0xB0, 0x07, 0x40,
            0x00, 0x0A, 0x20,
            0x00, 0x90, 0x3C, 0x40,
            0x78, 0x80, 0x3C, 0x40,
            0x00, 0xFF, 0x2F, 0x00,
        ])
        let read = try MIDIReader.read(data: smf(tracks: [track]), title: "CC")
        expect(read.notes.count == 1, "cc running status should leave one note, got \(describe(read.notes))")
        if let note = read.notes.first {
            expect(note.pitch == 60 && note.midiVelocity == 64, "explicit note-off velocity")
            expect(abs(note.duration - 0.125) < 0.002, "explicit note-off duration \(note.duration)")
        }
    }

    private static func testTempo(_ expect: (Bool, String) -> Void) throws {
        let source = note(pitch: 72, start: 1, duration: 1, velocity: 80)
        let data = MIDIWriter.data(notes: [source], bpm: 60, program: 0, title: "Slow")
        let read = try MIDIReader.read(data: data, title: "Slow")
        expect(abs(read.bpm - 60) < 0.01, "60 bpm read as \(read.bpm)")
        if let note = read.notes.first {
            expect(abs(note.start - 1) < 0.002 && abs(note.duration - 1) < 0.002, "tempo placement \(note.start)+\(note.duration)")
        } else {
            expect(false, "tempo file had no notes")
        }
    }

    private static func testSMPTE(_ expect: (Bool, String) -> Void) throws {
        // 25 fps, 40 ticks per frame. Tick 1000 is exactly one second.
        var track = Data([
            0x00, 0x90, 0x3C, 0x40,
        ])
        track.append(contentsOf: vlq(1000))
        track.append(contentsOf: [0x80, 0x3C, 0x00, 0x00, 0xFF, 0x2F, 0x00])
        let data = smf(tracks: [track], division: 0xE728)
        let read = try MIDIReader.read(data: data, title: "SMPTE")
        expect(read.notes.count == 1, "smpte notes")
        if let note = read.notes.first {
            expect(abs(note.start) < 0.001 && abs(note.duration - 1) < 0.002, "smpte duration \(note.duration)")
        }
    }

    private static func testXOR(_ expect: (Bool, String) -> Void) throws {
        let a = sequence(title: "A", notes: [
            note(pitch: 60, start: 0, duration: 0.5, velocity: 100),
            note(pitch: 67, start: 0, duration: 0.5, velocity: 90),
        ])
        let overlap = sequence(title: "B", notes: [
            note(pitch: 60, start: 0, duration: 0.25, velocity: 100),
        ])
        let partial = try NoteVelocityXOR.interfere(a: a, b: overlap, grid: .sixteenth)
        // C4 is four 1/16 cells; the first two match B and cancel. E4’s four cells pass through.
        expect(partial.cancelled == 2, "overlap cancels two cells, got \(partial.cancelled)")
        expect(partial.passed == 6, "passed cells \(partial.passed) \(describe(partial.notes))")
        let c4 = partial.notes.filter { $0.pitch == 60 }
        expect(c4.count == 1 && abs((c4.first?.start ?? -1) - 0.25) < 0.001, "C4 should remain after the overlap \(describe(partial.notes))")
        expect(c4.first?.midiVelocity == 100, "passed velocity")
        expect(partial.notes.contains { $0.pitch == 67 && $0.midiVelocity == 90 }, "E4 passes through")

        let different = sequence(title: "B", notes: [
            note(pitch: 60, start: 0, duration: 0.5, velocity: 64),
        ])
        let residual = try NoteVelocityXOR.interfere(a: a, b: different, grid: .sixteenth)
        let leftover = residual.notes.filter { $0.pitch == 60 }
        expect(leftover.count == 1 && leftover.first?.midiVelocity == 36, "100 XOR 64 velocity \(describe(leftover))")
        expect(residual.residual == 4, "residual cells \(residual.residual)")
        let exported = MIDIWriter.data(notes: residual.notes, bpm: residual.bpm, program: 81, title: "Interference")
        let heard = try MIDIReader.read(data: exported, title: "Interference")
        expect(
            heard.notes.contains { $0.pitch == 60 && $0.midiVelocity == 36 },
            "export keeps the XOR velocity \(describe(heard.notes))"
        )

        let same = try NoteVelocityXOR.interfere(a: a, b: a, grid: .sixteenth)
        expect(same.notes.isEmpty && same.residual == 0 && same.passed == 0, "identical files cancel \(describe(same.notes))")

        let written = MIDIWriter.data(notes: a.notes, bpm: 120, program: 0, title: "A")
        let reread = try MIDIReader.read(data: written, title: "A")
        let cancelled = try NoteVelocityXOR.interfere(a: a, b: reread, grid: .sixteenth)
        expect(cancelled.notes.isEmpty, "a file XORed with its own export should cancel \(describe(cancelled.notes))")

        let only = try NoteVelocityXOR.interfere(
            a: a,
            b: sequence(title: "Empty", notes: []),
            grid: .eighth
        )
        expect(only.notes.count == 2, "XOR with silence passes both notes \(describe(only.notes))")

        let trio = MIDIWriter.layeredData(
            voices: [
                (title: "Voice A", notes: [note(pitch: 60, start: 0, duration: 0.5, velocity: 70)], channel: 0, program: 0),
                (title: "Voice B", notes: [note(pitch: 62, start: 0, duration: 0.5, velocity: 80)], channel: 1, program: 48),
            ],
            bpm: 120,
            title: "Trio"
        )
        let merged = try MIDIReader.read(data: trio, title: "Trio")
        expect(Set(merged.notes.map(\.pitch)) == Set([60, 62]), "format 1 merges tracks \(describe(merged.notes))")
    }

    private static func testInstruments(_ expect: (Bool, String) -> Void) {
        expect(GMInstruments.theremin == 255, "theremin sentinel")
        expect(GMInstruments.name(for: GMInstruments.theremin) == "Theremin", "theremin name")
        expect(GMInstruments.generalMIDIProgram(GMInstruments.theremin) == 79, "theremin fallback is ocarina")
        expect(GMInstruments.generalMIDIProgram(GMInstruments.theremin) != 127, "theremin must not become gunshot")
        expect(GMInstruments.generalMIDIProgram(81) == 81, "ordinary programs stay put")
        expect(!GMInstruments.favorites.contains(88), "pad 1 is not pulled out of the pads")
        guard let pads = GMInstruments.families.first(where: { $0.name == "Pad" }) else {
            expect(false, "pad family")
            return
        }
        let padRun = (88...95).map { UInt8($0) }
        expect(pads.programs == padRun, "pad family is programs 88 through 95")
        expect(pads.menuPrograms == padRun, "pad menu keeps pad 1 with pads 2 through 8")
        expect(GMInstruments.families.allSatisfy { !$0.menuPrograms.isEmpty }, "every instrument family has a menu row")

        let tone = ThereminOscillator()
        tone.noteOn(pitch: 69, velocity: 100, noteID: 1)
        let rendered = tone.renderForTest(frames: 48_000, sampleRate: 48_000)
        expect(rendered.contains { abs($0) > 0.02 }, "theremin renders a tone")
        let body = Array(rendered.dropFirst(12_000))
        let hz = zeroCrossingHz(body, rate: 48_000)
        expect(abs(hz - 440) / 440 < 0.015, "theremin stays on A4, heard \(hz)")
        let peak = rendered.map { abs($0) }.max() ?? 0
        expect(peak < 0.55, "theremin peak stays clean \(peak)")
        tone.noteOff(noteID: 1)
        let released = tone.renderForTest(frames: 48_000, sampleRate: 48_000)
        expect(released.last == 0, "theremin release ends in silence")
        tone.noteOn(pitch: 69, velocity: 100, noteID: 1)
        tone.allOff()
        let cleared = tone.renderForTest(frames: 512, sampleRate: 48_000)
        expect(cleared.allSatisfy { $0 == 0 }, "theremin all-off is silent")

        let chord = ThereminOscillator()
        for (id, pitch) in [60, 64, 67, 72, 76, 79].enumerated() {
            chord.noteOn(pitch: UInt8(pitch), velocity: 127, noteID: id)
        }
        let stacked = chord.renderForTest(frames: 24_000, sampleRate: 48_000)
        let chordPeak = stacked.map { abs($0) }.max() ?? 0
        expect(chordPeak < 0.95, "theremin chord stays under the rails \(chordPeak)")
        expect(!stacked.contains { abs($0) >= 0.99 }, "theremin chord is not hard clipped")
    }

    private static func zeroCrossingHz(_ samples: [Float], rate: Double) -> Double {
        guard samples.count > 1 else { return 0 }
        var crossings = 0
        for index in 1..<samples.count where samples[index - 1] <= 0 && samples[index] > 0 {
            crossings += 1
        }
        return Double(crossings) * rate / Double(samples.count)
    }

    private static func testThereminExport(_ expect: (Bool, String) -> Void) throws {
        let notes = [note(pitch: 69, start: 0, duration: 0.5, velocity: 90)]
        let single = MIDIWriter.data(notes: notes, program: GMInstruments.theremin, title: "Interference")
        let read = try MIDIReader.read(data: single, title: "")
        expect(read.hasProgram && read.program == 79, "theremin file program \(read.program)")
        expect(read.title == "Interference (Theremin)", "theremin file title \(read.title)")
        let instrumentMeta = Data([0xFF, 0x04, 0x08]) + Data("Theremin".utf8)
        expect(single.range(of: instrumentMeta) != nil, "theremin instrument name is written")
        expect(read.notes.count == 1 && read.notes[0].pitch == 69, "theremin file keeps the note")
        expect(!programChanges(single).contains(127), "single-track theremin is not gunshot \(programChanges(single))")

        let unified = MIDIWriter.multitrackData(
            notes: notes,
            melodyProgram: GMInstruments.theremin,
            style: .unified,
            title: "Song"
        )
        expect(unified.range(of: Data("Melody (Theremin)".utf8)) != nil, "unified melody is named Theremin")
        expect(unified.range(of: Data("Bass (Theremin)".utf8)) != nil, "unified bass is named Theremin")
        expect(programChanges(unified).allSatisfy { $0 == 79 }, "unified theremin exports as ocarina \(programChanges(unified))")

        let separated = MIDIWriter.multitrackData(
            notes: notes,
            melodyProgram: GMInstruments.theremin,
            style: .separated,
            title: "Song"
        )
        expect(separated.range(of: Data("Melody (Theremin)".utf8)) != nil, "separated melody is named Theremin")
        expect(separated.range(of: Data("Bass (Theremin)".utf8)) == nil, "separated bass keeps its own name")
        let separatedPrograms = programChanges(separated)
        expect(separatedPrograms.contains(79) && separatedPrograms.contains(32) && separatedPrograms.contains(48), "separated programs \(separatedPrograms)")
        expect(!separatedPrograms.contains(127), "separated theremin is not gunshot")

        let layered = MIDIWriter.layeredData(
            voices: [(title: "Interference", notes: notes, channel: 2, program: GMInstruments.theremin)],
            title: "Mix"
        )
        expect(layered.range(of: Data("Interference (Theremin)".utf8)) != nil, "xor theremin track name")
        expect(programChanges(layered) == [79], "xor theremin program \(programChanges(layered))")
    }

    private static func programChanges(_ data: Data) -> [UInt8] {
        let bytes = [UInt8](data)
        var found: [UInt8] = []
        var index = 0
        while index + 1 < bytes.count {
            let status = bytes[index]
            if (0xC0...0xCF).contains(status) {
                found.append(bytes[index + 1])
                index += 2
            } else {
                index += 1
            }
        }
        return found
    }

    private static func testGarbage(_ expect: (Bool, String) -> Void) throws {
        do {
            _ = try MIDIReader.read(data: Data("HELLO".utf8), title: "Nope")
            expect(false, "garbage should throw")
        } catch is MIDIReadError {
            expect(true, "garbage throws")
        }
    }

    private static func note(pitch: UInt8, start: TimeInterval, duration: TimeInterval, velocity: UInt8) -> NoteEvent {
        NoteEvent(
            id: Int(pitch),
            start: start,
            duration: duration,
            pitch: pitch,
            amplitude: NoteEvent.amplitude(forMIDIVelocity: velocity),
            velocity: velocity
        )
    }

    private static func sequence(title: String, notes: [NoteEvent]) -> MIDISequence {
        MIDISequence(
            title: title,
            notes: notes,
            duration: notes.map(\.end).max() ?? 0,
            ppq: 480,
            bpm: 120,
            program: 0,
            hasProgram: false
        )
    }

    private static func describe(_ notes: [NoteEvent]) -> String {
        notes.map {
            "\($0.pitch)@\(String(format: "%.3f", $0.start))+\(String(format: "%.3f", $0.duration))v\($0.midiVelocity)"
        }.joined(separator: ", ")
    }

    private static func vlq(_ value: Int) -> [UInt8] {
        var v = value
        var bytes: [UInt8] = [UInt8(v & 0x7F)]
        v >>= 7
        while v > 0 {
            bytes.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        return bytes.reversed()
    }

    private static func smf(tracks: [Data], division: Int = 480) -> Data {
        var data = Data()
        data.append(contentsOf: Array("MThd".utf8))
        data.append(contentsOf: [0, 0, 0, 6, 0, 0, 0, UInt8(tracks.count)])
        data.append(UInt8((division >> 8) & 0xFF))
        data.append(UInt8(division & 0xFF))
        for track in tracks {
            data.append(contentsOf: Array("MTrk".utf8))
            let length = track.count
            data.append(UInt8((length >> 24) & 0xFF))
            data.append(UInt8((length >> 16) & 0xFF))
            data.append(UInt8((length >> 8) & 0xFF))
            data.append(UInt8(length & 0xFF))
            data.append(track)
        }
        return data
    }
}
