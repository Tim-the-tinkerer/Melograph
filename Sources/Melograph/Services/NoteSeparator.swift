import Foundation

enum SeparatedPart: String, CaseIterable {
    case bass = "Bass"
    case harmony = "Harmony"
    case melody = "Melody"
}

struct SeparatedNotes {
    var bass: [NoteEvent]
    var harmony: [NoteEvent]
    var melody: [NoteEvent]

    var totalCount: Int { bass.count + harmony.count + melody.count }
}

enum NoteSeparator {
    /// Splits a polyphonic transcription into three editable musical layers.
    ///
    /// Basic Pitch does not identify instruments or voices, so this is deliberately
    /// a conservative pitch/overlap heuristic rather than source separation. Notes
    /// that are clearly the bottom or top voice at their midpoint are preferentially
    /// assigned to bass or melody. Ambiguous notes remain in the harmony track.
    ///
    /// A second guardrail pass prevents locally-low midrange notes from jumping into
    /// Bass and prevents isolated extreme overtones from becoming Melody notes.
    static func separate(_ notes: [NoteEvent]) -> SeparatedNotes {
        guard !notes.isEmpty else {
            return SeparatedNotes(bass: [], harmony: [], melody: [])
        }

        let sortedPitches = notes.map { Int($0.pitch) }.sorted()
        let lowQuartile = percentile(sortedPitches, 0.28)
        let highQuartile = percentile(sortedPitches, 0.72)
        let median = percentile(sortedPitches, 0.50)

        var provisionalBass: [NoteEvent] = []
        var harmony: [NoteEvent] = []
        var provisionalMelody: [NoteEvent] = []

        for note in notes {
            let midpoint = note.start + max(0.01, note.duration) * 0.5
            let active = notes.filter { other in
                other.start <= midpoint && midpoint < other.end
            }
            let activePitches = active.map { Int($0.pitch) }
            let pitch = Int(note.pitch)
            let localLow = activePitches.min() ?? pitch
            let localHigh = activePitches.max() ?? pitch
            let localSpan = localHigh - localLow
            let isLocalBottom = pitch == localLow
            let isLocalTop = pitch == localHigh

            // Strong polyphonic evidence wins first. Requiring a modest local span
            // keeps close chord tones from all being treated as separate lead/bass voices.
            if activePitches.count >= 2 && localSpan >= 7 {
                if isLocalBottom && pitch <= median - 2 {
                    provisionalBass.append(note)
                    continue
                }
                if isLocalTop && pitch >= median + 2 {
                    provisionalMelody.append(note)
                    continue
                }
            }

            // Fall back to the transcription's overall register. The dead-band around
            // the centre intentionally sends uncertain material to harmony.
            if pitch <= lowQuartile && pitch <= median - 3 {
                provisionalBass.append(note)
            } else if pitch >= highQuartile && pitch >= median + 3 {
                provisionalMelody.append(note)
            } else {
                harmony.append(note)
            }
        }

        // Bass has a soft G3 ceiling. A note above it may remain Bass only when it
        // continues an already-established bass phrase nearby and does not leap wildly.
        // This fixes cases where a lone C4 is merely the lowest active note in a chord.
        let bassSoftCeiling = 55 // G3
        let bassSeed = provisionalBass.filter { Int($0.pitch) <= bassSoftCeiling }
        var bass: [NoteEvent] = []
        for note in provisionalBass {
            let pitch = Int(note.pitch)
            if pitch <= bassSoftCeiling || hasBassContinuity(note, among: bassSeed) {
                bass.append(note)
            } else {
                harmony.append(note)
            }
        }

        // Very high notes are frequently vocal/instrumental overtones. Use an adaptive
        // threshold, then require either nearby melodic support or a strong sustained
        // detection. Unsupported extremes are retained, but moved to Harmony.
        let extremeMelodyFloor = max(84, min(88, highQuartile + 8)) // C6...E6
        var melody: [NoteEvent] = []
        for note in provisionalMelody {
            let pitch = Int(note.pitch)
            if pitch < extremeMelodyFloor || hasHighMelodySupport(note, among: provisionalMelody) {
                melody.append(note)
            } else {
                harmony.append(note)
            }
        }

        return SeparatedNotes(
            bass: bass.sorted(by: noteOrder),
            harmony: harmony.sorted(by: noteOrder),
            melody: melody.sorted(by: noteOrder)
        )
    }

    private static func hasBassContinuity(_ note: NoteEvent, among bassNotes: [NoteEvent]) -> Bool {
        let pitch = Int(note.pitch)
        return bassNotes.contains { other in
            guard other.id != note.id else { return false }
            let gap = intervalGap(note, other)
            let pitchDistance = abs(pitch - Int(other.pitch))
            return gap <= 0.90 && pitchDistance <= 5
        }
    }

    private static func hasHighMelodySupport(_ note: NoteEvent, among melodyNotes: [NoteEvent]) -> Bool {
        let pitch = Int(note.pitch)
        let nearbySupport = melodyNotes.contains { other in
            guard other.id != note.id else { return false }
            let gap = intervalGap(note, other)
            let pitchDistance = abs(pitch - Int(other.pitch))
            return gap <= 0.75 && pitchDistance <= 7
        }

        let sustainedAndStrong = note.duration >= 0.35 && note.amplitude >= 0.45
        return nearbySupport || sustainedAndStrong
    }

    private static func intervalGap(_ a: NoteEvent, _ b: NoteEvent) -> TimeInterval {
        if a.end < b.start { return b.start - a.end }
        if b.end < a.start { return a.start - b.end }
        return 0
    }

    private static func percentile(_ values: [Int], _ p: Double) -> Int {
        guard !values.isEmpty else { return 60 }
        let index = Int((Double(values.count - 1) * max(0, min(1, p))).rounded())
        return values[max(0, min(values.count - 1, index))]
    }

    private static func noteOrder(_ a: NoteEvent, _ b: NoteEvent) -> Bool {
        if a.start != b.start { return a.start < b.start }
        if a.pitch != b.pitch { return a.pitch < b.pitch }
        return a.duration < b.duration
    }
}
