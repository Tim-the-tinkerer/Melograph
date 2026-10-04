import Foundation

enum MIDIReadError: Error, LocalizedError {
    case notMIDI
    case truncated
    case tooLong

    var errorDescription: String? {
        switch self {
        case .notMIDI: return "That file isn’t a Standard MIDI file."
        case .truncated: return "This MIDI file is incomplete."
        case .tooLong: return "This MIDI file is too long to read."
        }
    }
}

/// A MIDI file reduced to notes in seconds, plus the tempo and program at the start.
struct MIDISequence: Equatable {
    var title: String
    var notes: [NoteEvent]
    var duration: TimeInterval
    var ppq: Int
    var bpm: Double
    var program: UInt8
    var hasProgram: Bool

    func auditionProgram(fallback: UInt8) -> UInt8 {
        hasProgram ? program : fallback
    }
}

/// Reads Standard MIDI Files (format 0 and 1) into note events.
/// Tempo changes are applied, so note times are seconds from the start of the file.
enum MIDIReader {
    static func read(data: Data, title: String) throws -> MIDISequence {
        guard data.count >= 14 else { throw MIDIReadError.truncated }
        guard ascii(data, 0, "MThd") else { throw MIDIReadError.notMIDI }

        let headerLength = try int32(data, 4)
        guard headerLength >= 6 else { throw MIDIReadError.truncated }
        let headerStart = 8
        guard data.count >= headerStart + headerLength else { throw MIDIReadError.truncated }

        let trackCount = try int16(data, headerStart + 2)
        let division = try int16(data, headerStart + 4)
        guard trackCount >= 0 else { throw MIDIReadError.notMIDI }

        let clock = try Clock(division: division)
        var cursor = headerStart + headerLength
        var tempos: [TempoPoint] = []
        var rawNotes: [RawNote] = []
        var program: UInt8?
        var trackName = ""

        for _ in 0..<trackCount {
            guard cursor + 8 <= data.count else { throw MIDIReadError.truncated }
            guard ascii(data, cursor, "MTrk") else { throw MIDIReadError.notMIDI }
            let length = try int32(data, cursor + 4)
            let body = cursor + 8
            guard length >= 0, body + length <= data.count else { throw MIDIReadError.truncated }
            let parsed = try parseTrack(data: data, start: body, end: body + length)
            tempos.append(contentsOf: parsed.tempos)
            rawNotes.append(contentsOf: parsed.notes)
            if program == nil { program = parsed.program }
            if trackName.isEmpty { trackName = parsed.name }
            cursor = body + length
        }

        tempos.sort { $0.tick < $1.tick }
        let bpm = tempoAtStart(tempos)
        var notes: [NoteEvent] = []
        notes.reserveCapacity(rawNotes.count)
        for raw in rawNotes {
            let start = try clock.seconds(for: raw.startTick, tempos: tempos, bpmFallback: bpm)
            let endTick = max(raw.endTick, raw.startTick + 1)
            let end = try clock.seconds(for: endTick, tempos: tempos, bpmFallback: bpm)
            let duration = max(0.001, end - start)
            guard start < 4 * 60 * 60 else { throw MIDIReadError.tooLong }
            let velocity = min(127, max(1, raw.velocity))
            notes.append(
                NoteEvent(
                    id: notes.count,
                    start: start,
                    duration: duration,
                    pitch: raw.pitch,
                    amplitude: NoteEvent.amplitude(forMIDIVelocity: velocity),
                    velocity: velocity
                )
            )
        }
        notes.sort {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.pitch < $1.pitch
        }
        for index in notes.indices {
            notes[index].id = index
        }
        let duration = notes.map(\.end).max() ?? 0
        let resolvedTitle = title.isEmpty ? (trackName.isEmpty ? "MIDI" : trackName) : title
        return MIDISequence(
            title: resolvedTitle,
            notes: notes,
            duration: duration,
            ppq: clock.ppq,
            bpm: bpm,
            program: program ?? 0,
            hasProgram: program != nil
        )
    }

    private struct RawNote {
        var pitch: UInt8
        var velocity: UInt8
        var startTick: Int
        var endTick: Int
    }

    private struct TempoPoint {
        var tick: Int
        var microsecondsPerQuarter: Int
    }

    private struct ParsedTrack {
        var notes: [RawNote]
        var tempos: [TempoPoint]
        var program: UInt8?
        var name: String
    }

    /// Metrical time uses the tempo map. SMPTE division is absolute ticks per second.
    private struct Clock {
        var ppq: Int
        var ticksPerSecond: Double?

        init(division: Int) throws {
            if division & 0x8000 != 0 {
                // The high byte is a negative SMPTE format: -24, -25, -29, or -30.
                let high = UInt8((division >> 8) & 0xFF)
                let framesCode = Int(-Int8(bitPattern: high))
                let ticksPerFrame = division & 0xFF
                let fps: Double
                switch framesCode {
                case 24: fps = 24
                case 25: fps = 25
                case 29: fps = 29.97
                case 30: fps = 30
                default: throw MIDIReadError.notMIDI
                }
                guard ticksPerFrame > 0 else { throw MIDIReadError.notMIDI }
                ppq = 480
                ticksPerSecond = fps * Double(ticksPerFrame)
            } else {
                guard division > 0 else { throw MIDIReadError.notMIDI }
                ppq = division
                ticksPerSecond = nil
            }
        }

        func seconds(for tick: Int, tempos: [TempoPoint], bpmFallback: Double) throws -> TimeInterval {
            if let ticksPerSecond {
                return Double(tick) / ticksPerSecond
            }
            guard tick >= 0 else { throw MIDIReadError.truncated }
            if tick > 40_000_000 { throw MIDIReadError.tooLong }
            var lastTick = 0
            var microseconds = 0.0
            var microsecondsPerQuarter = 60_000_000.0 / max(1, bpmFallback)
            for point in tempos where point.tick < tick {
                let span = point.tick - lastTick
                microseconds += Double(span) * microsecondsPerQuarter / Double(ppq)
                lastTick = point.tick
                if point.microsecondsPerQuarter > 0 {
                    microsecondsPerQuarter = Double(point.microsecondsPerQuarter)
                }
            }
            microseconds += Double(tick - lastTick) * microsecondsPerQuarter / Double(ppq)
            let seconds = microseconds / 1_000_000.0
            if seconds > 4 * 60 * 60 { throw MIDIReadError.tooLong }
            return seconds
        }
    }

    private static func tempoAtStart(_ tempos: [TempoPoint]) -> Double {
        let microseconds = tempos.first(where: { $0.tick == 0 })?.microsecondsPerQuarter
            ?? tempos.first?.microsecondsPerQuarter
            ?? 500_000
        guard microseconds > 0 else { return 120 }
        return 60_000_000.0 / Double(microseconds)
    }

    private static func parseTrack(data: Data, start: Int, end: Int) throws -> ParsedTrack {
        var index = start
        var tick = 0
        var running: UInt8?
        var open: [Int: (start: Int, velocity: UInt8)] = [:]
        var notes: [RawNote] = []
        var tempos: [TempoPoint] = []
        var program: UInt8?
        var name = ""

        func byte() throws -> UInt8 {
            guard index < end else { throw MIDIReadError.truncated }
            let value = data[index]
            index += 1
            return value
        }

        func vlq() throws -> Int {
            var value = 0
            for _ in 0..<5 {
                let next = try byte()
                value = (value << 7) | Int(next & 0x7F)
                if value < 0 { throw MIDIReadError.tooLong }
                if next & 0x80 == 0 { return value }
            }
            throw MIDIReadError.truncated
        }

        while index < end {
            let delta = try vlq()
            tick += delta
            if tick > 40_000_000 { throw MIDIReadError.tooLong }
            guard index < end else { break }

            let peeked = data[index]
            let status: UInt8
            if peeked & 0x80 != 0 {
                index += 1
                status = peeked
                if status < 0xF0 {
                    running = status
                }
            } else if let running {
                status = running
            } else {
                throw MIDIReadError.notMIDI
            }

            if status == 0xFF {
                running = nil
                let metaType = try byte()
                let length = try vlq()
                guard length >= 0, index + length <= end, length < 16_000_000 else { throw MIDIReadError.truncated }
                let payload = Array(data[index..<(index + length)])
                index += length
                if metaType == 0x2F { break }
                if metaType == 0x51, payload.count >= 3 {
                    let microseconds = (Int(payload[0]) << 16) | (Int(payload[1]) << 8) | Int(payload[2])
                    tempos.append(TempoPoint(tick: tick, microsecondsPerQuarter: microseconds))
                } else if metaType == 0x03, name.isEmpty {
                    name = String(decoding: payload.prefix(120), as: UTF8.self)
                }
                continue
            }

            if status == 0xF0 || status == 0xF7 {
                running = nil
                let length = try vlq()
                guard length >= 0, index + length <= end, length < 16_000_000 else { throw MIDIReadError.truncated }
                index += length
                continue
            }

            if status >= 0xF0 {
                let extra: Int
                switch status {
                case 0xF1, 0xF3: extra = 1
                case 0xF2: extra = 2
                default: extra = 0
                }
                guard index + extra <= end else { throw MIDIReadError.truncated }
                index += extra
                continue
            }

            let kind = status & 0xF0
            let channel = Int(status & 0x0F)
            let data1 = try byte()
            let data2: UInt8? = (kind == 0xC0 || kind == 0xD0) ? nil : try byte()

            if kind == 0xC0, program == nil {
                program = data1
            }

            let key = (channel << 8) | Int(data1)
            if kind == 0x90, let velocity = data2, velocity > 0 {
                if let previous = open.removeValue(forKey: key), tick > previous.start {
                    notes.append(RawNote(pitch: data1, velocity: previous.velocity, startTick: previous.start, endTick: tick))
                }
                open[key] = (tick, velocity)
            } else if kind == 0x80 || (kind == 0x90 && data2 == 0) {
                if let previous = open.removeValue(forKey: key) {
                    notes.append(RawNote(pitch: data1, velocity: previous.velocity, startTick: previous.start, endTick: max(tick, previous.start)))
                }
            }
        }

        for (key, previous) in open where tick > previous.start {
            let pitch = UInt8(key & 0xFF)
            notes.append(RawNote(pitch: pitch, velocity: previous.velocity, startTick: previous.start, endTick: tick))
        }
        return ParsedTrack(notes: notes, tempos: tempos, program: program, name: name)
    }

    private static func ascii(_ data: Data, _ offset: Int, _ text: String) -> Bool {
        guard offset + text.count <= data.count else { return false }
        return String(decoding: data[offset..<(offset + text.count)], as: UTF8.self) == text
    }

    private static func int16(_ data: Data, _ offset: Int) throws -> Int {
        guard offset + 2 <= data.count else { throw MIDIReadError.truncated }
        return (Int(data[offset]) << 8) | Int(data[offset + 1])
    }

    private static func int32(_ data: Data, _ offset: Int) throws -> Int {
        guard offset + 4 <= data.count else { throw MIDIReadError.truncated }
        return (Int(data[offset]) << 24) | (Int(data[offset + 1]) << 16)
            | (Int(data[offset + 2]) << 8) | Int(data[offset + 3])
    }
}
