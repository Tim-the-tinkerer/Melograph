import Foundation

/// Musical scales used to snap a transcription. The interval patterns match Glyphone.
enum PitchScale: String, CaseIterable, Identifiable {
    case chromatic
    case major
    case minor
    case pentatonic
    case blues
    case wholeTone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chromatic: return "Chromatic"
        case .major: return "Major"
        case .minor: return "Minor"
        case .pentatonic: return "Pentatonic"
        case .blues: return "Blues"
        case .wholeTone: return "Whole tone"
        }
    }

    /// Step sizes in semitones, repeating from the root.
    /// Blues is the minor blues scale Glyphone uses: root, minor third, fourth, flat fifth, fifth, minor seventh.
    var intervals: [Int] {
        switch self {
        case .chromatic: return [1]
        case .major: return [2, 2, 1, 2, 2, 2, 1]
        case .minor: return [2, 1, 2, 2, 1, 2, 2]
        case .pentatonic: return [2, 2, 3, 2, 3]
        case .blues: return [3, 2, 1, 1, 3, 2]
        case .wholeTone: return [2]
        }
    }

    func pitchClasses(root: Int) -> Set<Int> {
        if self == .chromatic { return Set(0..<12) }
        var classes = Set<Int>()
        var pitchClass = normalized(root)
        let steps = intervals
        var index = 0
        while classes.insert(pitchClass).inserted {
            pitchClass = (pitchClass + steps[index % steps.count]) % 12
            index += 1
            if index > 24 { break }
        }
        return classes
    }

    /// Nearest MIDI pitch that belongs to this scale. An equal distance snaps down.
    func snap(_ pitch: UInt8, root: Int) -> UInt8 {
        if self == .chromatic { return pitch }
        let classes = pitchClasses(root: root)
        let source = Int(pitch)
        if classes.contains(source % 12) { return pitch }

        var best = source
        var bestDistance = Int.max
        for candidate in 0...127 where classes.contains(candidate % 12) {
            let distance = abs(candidate - source)
            if distance < bestDistance || (distance == bestDistance && candidate < best) {
                best = candidate
                bestDistance = distance
            }
        }
        return UInt8(best)
    }

    func applied(to notes: [NoteEvent], root: Int) -> [NoteEvent] {
        guard self != .chromatic else { return notes }
        return notes.map { note in
            var next = note
            next.pitch = snap(note.pitch, root: root)
            return next
        }
    }

    /// "C Major". Chromatic does not name a tonic.
    func selectionLabel(root: Int) -> String {
        if self == .chromatic { return title }
        return "\(NoteNames.names[normalized(root)]) \(title)"
    }

    private func normalized(_ root: Int) -> Int {
        ((root % 12) + 12) % 12
    }
}
