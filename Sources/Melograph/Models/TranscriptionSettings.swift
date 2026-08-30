import Foundation

enum MIDIExportMode: String, CaseIterable, Identifiable {
    case singleTrack = "Single Track"
    case separated = "3 Parts"

    var id: String { rawValue }

    var detail: String {
        switch self {
        case .singleTrack: return "Original format-0 export"
        case .separated: return "Bass, harmony, and melody"
        }
    }
}

enum ThreePartStyle: String, CaseIterable, Identifiable {
    case unified = "Unified"
    case separated = "Separated"

    var id: String { rawValue }

    var detail: String {
        switch self {
        case .unified:
            return "All three tracks use the selected instrument"
        case .separated:
            return "Bass and Harmony use role-specific instruments"
        }
    }
}

enum SensitivityPreset: String, CaseIterable, Identifiable {
    case strict = "Strict"
    case balanced = "Balanced"
    case sensitive = "Sensitive"

    var id: String { rawValue }

    var detail: String {
        switch self {
        case .strict: return "Fewer notes, cleaner"
        case .balanced: return "Good default"
        case .sensitive: return "Catch quiet notes"
        }
    }

    var onsetThresh: Double {
        switch self {
        case .strict: return 0.6
        case .balanced: return 0.5
        case .sensitive: return 0.32
        }
    }

    var frameThresh: Double {
        switch self {
        case .strict: return 0.4
        case .balanced: return 0.3
        case .sensitive: return 0.2
        }
    }

    var minNoteLen: Int {
        switch self {
        case .strict: return 7
        case .balanced: return 5
        case .sensitive: return 3
        }
    }
}

struct TranscriptionSettings: Equatable {
    var preset: SensitivityPreset = .balanced
    var program: UInt8 = 0
    var exportMode: MIDIExportMode = .separated
    var threePartStyle: ThreePartStyle = .unified
    var minFreq: Double? = 27.5
    var maxFreq: Double? = 4186.0
    var inferOnsets = true
    var melodiaTrick = true

    var onsetThresh: Double { preset.onsetThresh }
    var frameThresh: Double { preset.frameThresh }
    var minNoteLen: Int { preset.minNoteLen }

    func jsonObject() -> [String: Any] {
        var obj: [String: Any] = [
            "onsetThresh": onsetThresh,
            "frameThresh": frameThresh,
            "minNoteLen": minNoteLen,
            "inferOnsets": inferOnsets,
            "melodiaTrick": melodiaTrick,
            "includePitchBends": false,
        ]
        if let minFreq { obj["minFreq"] = minFreq }
        if let maxFreq { obj["maxFreq"] = maxFreq }
        return obj
    }
}

enum GMInstruments {
    static let names: [String] = [
        "Acoustic Grand Piano", "Bright Acoustic Piano", "Electric Grand Piano", "Honky-tonk Piano",
        "Electric Piano 1", "Electric Piano 2", "Harpsichord", "Clavinet",
        "Celesta", "Glockenspiel", "Music Box", "Vibraphone",
        "Marimba", "Xylophone", "Tubular Bells", "Dulcimer",
        "Drawbar Organ", "Percussive Organ", "Rock Organ", "Church Organ",
        "Reed Organ", "Accordion", "Harmonica", "Tango Accordion",
        "Acoustic Guitar (nylon)", "Acoustic Guitar (steel)", "Electric Guitar (jazz)", "Electric Guitar (clean)",
        "Electric Guitar (muted)", "Overdriven Guitar", "Distortion Guitar", "Guitar Harmonics",
        "Acoustic Bass", "Electric Bass (finger)", "Electric Bass (pick)", "Fretless Bass",
        "Slap Bass 1", "Slap Bass 2", "Synth Bass 1", "Synth Bass 2",
        "Violin", "Viola", "Cello", "Contrabass",
        "Tremolo Strings", "Pizzicato Strings", "Orchestral Harp", "Timpani",
        "String Ensemble 1", "String Ensemble 2", "Synth Strings 1", "Synth Strings 2",
        "Choir Aahs", "Voice Oohs", "Synth Choir", "Orchestra Hit",
        "Trumpet", "Trombone", "Tuba", "Muted Trumpet",
        "French Horn", "Brass Section", "Synth Brass 1", "Synth Brass 2",
        "Soprano Sax", "Alto Sax", "Tenor Sax", "Baritone Sax",
        "Oboe", "English Horn", "Bassoon", "Clarinet",
        "Piccolo", "Flute", "Recorder", "Pan Flute",
        "Blown Bottle", "Shakuhachi", "Whistle", "Ocarina",
        "Lead 1 (square)", "Lead 2 (sawtooth)", "Lead 3 (calliope)", "Lead 4 (chiff)",
        "Lead 5 (charang)", "Lead 6 (voice)", "Lead 7 (fifths)", "Lead 8 (bass + lead)",
        "Pad 1 (new age)", "Pad 2 (warm)", "Pad 3 (polysynth)", "Pad 4 (choir)",
        "Pad 5 (bowed)", "Pad 6 (metallic)", "Pad 7 (halo)", "Pad 8 (sweep)",
        "FX 1 (rain)", "FX 2 (soundtrack)", "FX 3 (crystal)", "FX 4 (atmosphere)",
        "FX 5 (brightness)", "FX 6 (goblins)", "FX 7 (echoes)", "FX 8 (sci-fi)",
        "Sitar", "Banjo", "Shamisen", "Koto",
        "Kalimba", "Bag pipe", "Fiddle", "Shanai",
        "Tinkle Bell", "Agogo", "Steel Drums", "Woodblock",
        "Taiko Drum", "Melodic Tom", "Synth Drum", "Reverse Cymbal",
        "Guitar Fret Noise", "Breath Noise", "Seashore", "Bird Tweet",
        "Telephone Ring", "Helicopter", "Applause", "Gunshot",
    ]

    static let favorites: [UInt8] = [0, 4, 6, 10, 11, 12, 19, 24, 40, 46, 48, 52, 68, 73, 79, 88, 108]

    static func name(for program: UInt8) -> String {
        let i = Int(program)
        guard i >= 0, i < names.count else { return "Program \(program)" }
        return names[i]
    }

    static func shortName(for program: UInt8) -> String {
        let full = name(for: program)
        if let paren = full.firstIndex(of: "(") {
            return String(full[..<paren]).trimmingCharacters(in: .whitespaces)
        }
        return full
    }
}
