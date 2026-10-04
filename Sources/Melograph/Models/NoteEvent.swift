import Foundation

struct NoteEvent: Identifiable, Equatable, Codable, Hashable {
    var id: Int
    var start: TimeInterval
    var duration: TimeInterval
    var pitch: UInt8
    var amplitude: Double
    /// Exact MIDI velocity for notes that came from a file or the XOR grid.
    /// Transcription leaves this nil and uses the amplitude curve.
    var velocity: UInt8? = nil

    var end: TimeInterval { start + max(0, duration) }

    var midiVelocity: UInt8 {
        if let velocity {
            return min(127, max(1, velocity))
        }
        let clamped = max(0, min(1, amplitude))
        let mapped = (sqrt(clamped) * 126.0 + 1.0).rounded()
        return UInt8(min(127, max(1, mapped)))
    }

    var pitchName: String { NoteNames.name(pitch) }

    /// Brightness for the piano roll. Matches `midiVelocity` when velocity is exact.
    static func amplitude(forMIDIVelocity velocity: UInt8) -> Double {
        let unit = Double(min(127, max(1, velocity)) - 1) / 126.0
        return unit * unit
    }
}

enum NoteNames {
    static let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    static func name(_ pitch: UInt8) -> String {
        let n = Int(pitch)
        return "\(names[n % 12])\(n / 12 - 1)"
    }

    static func isBlackKey(_ pitch: Int) -> Bool {
        switch pitch % 12 {
        case 1, 3, 6, 8, 10: return true
        default: return false
        }
    }
}

struct Transcription: Equatable {
    var title: String
    var sourceURL: URL?
    var originalAudioURL: URL?
    var duration: TimeInterval
    var notes: [NoteEvent]
    var samples: [Float]
    var sampleRate: Double
    var backend: String
    var midiData: Data
    var program: UInt8
    var containsVideo: Bool = false

    var noteCount: Int { notes.count }

    var pitchMin: UInt8 {
        notes.map(\.pitch).min() ?? 60
    }

    var pitchMax: UInt8 {
        notes.map(\.pitch).max() ?? 72
    }

    func notesActive(at time: TimeInterval) -> [NoteEvent] {
        notes.filter { $0.start <= time && time < $0.end }
    }
}

enum MelographError: Error, LocalizedError {
    case emptyAudio
    case noAudioTrack
    case decodeFailed
    case resampleFailed
    case engineUnavailable
    case transcriptionFailed(String)
    case cancelled
    case microphoneDenied
    case exportFailed

    var errorDescription: String? {
        switch self {
        case .emptyAudio: return "That file doesn’t contain any audio."
        case .noAudioTrack: return "This video has no audio track to transcribe."
        case .decodeFailed: return "Couldn’t decode this file. For video, try MP4, MOV, or M4V."
        case .resampleFailed: return "Couldn’t convert the audio to 22.05 kHz mono."
        case .engineUnavailable: return "The transcription engine isn’t ready yet."
        case .transcriptionFailed(let message): return message
        case .cancelled: return "Transcription was cancelled."
        case .microphoneDenied: return "Microphone access was denied."
        case .exportFailed: return "Couldn’t save the MIDI file."
        }
    }
}
