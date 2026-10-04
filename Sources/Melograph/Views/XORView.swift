import SwiftUI

struct XORView: View {
    @ObservedObject var controller: MelographController
    @ObservedObject var player: MIDIPlayer
    var isTargeted: Bool

    @State private var heldPreview: UInt8?

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                well(.a, sequence: controller.xorA)
                well(.b, sequence: controller.xorB)
            }
            .frame(maxWidth: .infinity)

            if controller.xorA == nil || controller.xorB == nil {
                explanation
            }

            if let mix = controller.xorMix {
                result(mix)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var explanation: some View {
        VStack(spacing: 8) {
            Text("Drop two MIDI files")
                .font(.title3.weight(.semibold))
            Text("Melograph lines them up from the start and XORs their note-velocity grids. Each cell is a velocity from 0 to 127. Matching velocities cancel. Different velocities leave a bitwise difference, and that difference is the third voice.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 560)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private func result(_ mix: XORMix) -> some View {
        let pitches = pitchSpan(mix)
        return VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Interference")
                        .font(.headline)
                    Text("\(mix.notes.count) notes  ·  \(mix.grid.rawValue)  ·  \(Int(mix.bpm.rounded())) BPM  ·  \(controller.formatTime(mix.duration))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(mix.cancelled) cancelled  ·  \(mix.residual) residual  ·  \(mix.passed) passed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Cancelled: both files held the same velocity. Residual: both held different velocities, and the bitwise difference remains. Passed: only one file had a note.")
                }
                Spacer()
                Text("Dim bars are the sources. Bright bars are the interference.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            if mix.notes.isEmpty {
                Text("These two grids match, so the interference is silent. Turn on Voice A and Voice B to hear the sources.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            PianoRollView(
                notes: mix.notes,
                duration: mix.duration,
                currentTime: player.currentTime,
                pitchMin: pitches.0,
                pitchMax: pitches.1,
                active: player.activePitches().union(heldPreview.map { [$0] } ?? []),
                ghosts: (controller.xorA?.notes ?? []) + (controller.xorB?.notes ?? []),
                onSeek: { controller.seek(to: $0) }
            )
            .frame(minHeight: 220)

            KeyboardView(
                pitchMin: Int(pitches.0),
                pitchMax: Int(pitches.1),
                active: player.activePitches().union(heldPreview.map { [$0] } ?? []),
                onNoteOn: { pitch in
                    heldPreview = pitch
                    player.previewOn(pitch)
                },
                onNoteOff: { pitch in
                    if heldPreview == pitch { heldPreview = nil }
                    player.previewOff(pitch)
                }
            )
            .frame(height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
        }
    }

    private func well(_ slot: XORSlot, sequence: MIDISequence?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(slot == .a ? "Voice A" : "Voice B")
                    .font(.headline)
                Spacer()
                if sequence != nil {
                    Button {
                        controller.clearXOR(slot)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(slot == .a ? "Clear Voice A" : "Clear Voice B")
                }
            }
            if let sequence {
                Text(sequence.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(sequence.notes.count) notes  ·  \(controller.formatTime(sequence.duration))  ·  \(Int(sequence.bpm.rounded())) BPM")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(isTargeted ? "Release to load" : "Drop a .mid file")
                    .foregroundStyle(.secondary)
            }
            Button(sequence == nil ? "Choose MIDI…" : "Replace…") {
                controller.presentMIDIPanel(replacing: slot, allowPair: false)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: sequence == nil ? 118 : 96, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isTargeted ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.primary.opacity(0.12),
                    style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: sequence == nil ? [7, 5] : [])
                )
        )
    }

    /// Keeps the interference readable when the two sources span the whole keyboard.
    private func pitchSpan(_ mix: XORMix) -> (UInt8, UInt8) {
        let sources = (controller.xorA?.notes ?? []) + (controller.xorB?.notes ?? [])
        let focus = mix.notes.isEmpty ? sources : mix.notes
        var lo = focus.map(\.pitch).min() ?? sources.map(\.pitch).min() ?? 60
        var hi = focus.map(\.pitch).max() ?? sources.map(\.pitch).max() ?? 72
        if mix.notes.isEmpty {
            lo = sources.map(\.pitch).min() ?? lo
            hi = sources.map(\.pitch).max() ?? hi
        } else if let sourceLo = sources.map(\.pitch).min(), let sourceHi = sources.map(\.pitch).max(),
                  Int(sourceHi) - Int(sourceLo) <= 36 {
            lo = min(lo, sourceLo)
            hi = max(hi, sourceHi)
        }
        if hi < lo { hi = lo }
        return (lo, hi)
    }
}
