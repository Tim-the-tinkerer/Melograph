import Foundation

/// How finely both MIDI files are sampled before the XOR.
/// The grid is in musical time at Voice A’s opening tempo, measured in seconds from the start.
enum XORGrid: String, CaseIterable, Identifiable {
    case eighth = "1/8"
    case sixteenth = "1/16"
    case thirtySecond = "1/32"
    case sixtyFourth = "1/64"

    var id: String { rawValue }

    var divisionsPerQuarter: Int {
        switch self {
        case .eighth: return 2
        case .sixteenth: return 4
        case .thirtySecond: return 8
        case .sixtyFourth: return 16
        }
    }

    var detail: String {
        switch self {
        case .eighth: return "Broad strokes. Short disagreements disappear."
        case .sixteenth: return "Matching notes cancel. Disagreements stay."
        case .thirtySecond: return "Finer timing. Drift between the parts starts to stutter."
        case .sixtyFourth: return "Tightest grid. The third voice gets glitchier."
        }
    }
}

enum XORExportMode: String, CaseIterable, Identifiable {
    case interference = "Interference"
    case trio = "With Sources"

    var id: String { rawValue }

    var detail: String {
        switch self {
        case .interference: return "One MIDI track of the third voice"
        case .trio: return "Voice A, Voice B, and the interference on separate tracks"
        }
    }
}

enum XORError: Error, LocalizedError {
    case tooLong(XORGrid)

    var errorDescription: String? {
        switch self {
        case .tooLong(let grid):
            return "This pair is too long for a \(grid.rawValue) grid. Try a coarser grid."
        }
    }
}

/// The third voice, plus how many grid cells cancelled, glitched, or passed through.
struct XORMix: Equatable {
    var notes: [NoteEvent]
    var duration: TimeInterval
    var bpm: Double
    var grid: XORGrid
    var cancelled: Int
    var residual: Int
    var passed: Int
}

/// XOR of two note-velocity matrices.
///
/// Each file is sampled onto one pitch-by-time grid. A cell holds the velocity
/// sounding there, from 0 to 127. Cells are combined with a bitwise XOR:
/// identical velocities cancel, a note in only one file passes through, and
/// two different velocities leave the leftover bits as a new velocity.
enum NoteVelocityXOR {
    static func interfere(a: MIDISequence, b: MIDISequence, grid: XORGrid) throws -> XORMix {
        let bpm = max(1, a.bpm)
        let cell = 60.0 / bpm / Double(grid.divisionsPerQuarter)
        let columns = columnCount(a: a, b: b, cell: cell)
        if columns > 400_000 { throw XORError.tooLong(grid) }

        var left = [UInt8](repeating: 0, count: columns * 128)
        var right = [UInt8](repeating: 0, count: columns * 128)
        paint(a.notes, into: &left, columns: columns, cell: cell)
        paint(b.notes, into: &right, columns: columns, cell: cell)

        var cancelled = 0
        var residual = 0
        var passed = 0
        var mixed = [UInt8](repeating: 0, count: columns * 128)
        if columns > 0 {
            for index in 0..<mixed.count {
                let av = left[index]
                let bv = right[index]
                let value = av ^ bv
                mixed[index] = value
                if av > 0 && bv > 0 && value == 0 {
                    cancelled += 1
                } else if av > 0 && bv > 0 {
                    residual += 1
                } else if av > 0 || bv > 0 {
                    passed += 1
                }
            }
        }

        var notes: [NoteEvent] = []
        if columns > 0 {
            for pitch in 0..<128 {
                var runStart: Int?
                var runVelocity: UInt8 = 0
                for column in 0...columns {
                    let velocity: UInt8 = column < columns ? mixed[column * 128 + pitch] : 0
                    if let start = runStart {
                        if velocity != runVelocity {
                            appendNote(&notes, pitch: pitch, start: start, end: column, velocity: runVelocity, cell: cell)
                            runStart = velocity > 0 ? column : nil
                            runVelocity = velocity
                        }
                    } else if velocity > 0 {
                        runStart = column
                        runVelocity = velocity
                    }
                }
            }
        }
        notes.sort {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.pitch != $1.pitch { return $0.pitch < $1.pitch }
            return $0.velocity ?? 0 < $1.velocity ?? 0
        }
        for index in notes.indices {
            notes[index].id = index
        }

        let span = max(a.duration, b.duration)
        let duration = max(span, Double(columns) * cell)
        return XORMix(
            notes: notes,
            duration: duration,
            bpm: bpm,
            grid: grid,
            cancelled: cancelled,
            residual: residual,
            passed: passed
        )
    }

    static func cellRange(for note: NoteEvent, cell: Double) -> Range<Int> {
        guard cell > 0, note.duration > 0 else { return 0..<0 }
        let startCell = Int((note.start / cell).rounded())
        let length = max(1, Int((note.duration / cell).rounded()))
        let start = max(0, startCell)
        return start..<(start + length)
    }

    private static func columnCount(a: MIDISequence, b: MIDISequence, cell: Double) -> Int {
        let span = max(a.duration, b.duration)
        var columns = span > 0 ? Int((span / cell).rounded(.up)) : 0
        for note in a.notes + b.notes {
            let end = cellRange(for: note, cell: cell).upperBound
            if end > columns { columns = end }
        }
        return max(0, columns)
    }

    private static func paint(_ notes: [NoteEvent], into grid: inout [UInt8], columns: Int, cell: Double) {
        guard columns > 0 else { return }
        for note in notes {
            let pitch = Int(note.pitch)
            guard pitch >= 0, pitch < 128 else { continue }
            let velocity = note.midiVelocity
            for column in cellRange(for: note, cell: cell) where column < columns {
                let index = column * 128 + pitch
                if velocity > grid[index] {
                    grid[index] = velocity
                }
            }
        }
    }

    private static func appendNote(
        _ notes: inout [NoteEvent],
        pitch: Int,
        start: Int,
        end: Int,
        velocity: UInt8,
        cell: Double
    ) {
        guard end > start, velocity > 0, pitch >= 0, pitch < 128 else { return }
        notes.append(
            NoteEvent(
                id: notes.count,
                start: Double(start) * cell,
                duration: Double(end - start) * cell,
                pitch: UInt8(pitch),
                amplitude: NoteEvent.amplitude(forMIDIVelocity: velocity),
                velocity: velocity
            )
        )
    }
}
