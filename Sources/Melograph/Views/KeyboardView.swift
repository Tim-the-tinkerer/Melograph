import SwiftUI

struct KeyboardView: View {
    let pitchMin: Int
    let pitchMax: Int
    let active: Set<UInt8>
    /// Pitch classes that belong to the selected scale. Nil leaves every key at full strength.
    var scaleClasses: Set<Int>? = nil
    var onNoteOn: (UInt8) -> Void
    var onNoteOff: (UInt8) -> Void

    @State private var held: UInt8?

    private var range: ClosedRange<Int> {
        let lo = max(21, min(pitchMin, pitchMax) - 2)
        let hi = min(108, max(pitchMin, pitchMax) + 2)
        var a = lo
        var b = max(hi, a + 16)
        while NoteNames.isBlackKey(a) { a -= 1 }
        while NoteNames.isBlackKey(b) { b += 1 }
        return max(21, a)...min(108, b)
    }

    private var whites: [Int] {
        range.filter { !NoteNames.isBlackKey($0) }
    }

    var body: some View {
        GeometryReader { geo in
            let whiteWidth = geo.size.width / CGFloat(max(whites.count, 1))
            let whiteHeight = geo.size.height
            let blackWidth = whiteWidth * 0.62
            let blackHeight = whiteHeight * 0.62

            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(whites, id: \.self) { pitch in
                        keyFill(pitch: pitch, white: true)
                            .frame(width: whiteWidth, height: whiteHeight)
                            .overlay(
                                Rectangle().stroke(Color.black.opacity(0.25), lineWidth: 0.6)
                            )
                            .contentShape(Rectangle())
                            .gesture(keyGesture(UInt8(pitch)))
                    }
                }

                ForEach(range.filter { NoteNames.isBlackKey($0) }, id: \.self) { pitch in
                    let x = blackX(for: pitch, whiteWidth: whiteWidth)
                    keyFill(pitch: pitch, white: false)
                        .frame(width: blackWidth, height: blackHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .offset(x: x, y: 0)
                        .contentShape(Rectangle())
                        .gesture(keyGesture(UInt8(pitch)))
                }
            }
        }
    }

    private func keyFill(pitch: Int, white: Bool) -> some View {
        let lit = active.contains(UInt8(pitch))
        let inScale = scaleClasses?.contains(pitch % 12) ?? true
        if white {
            let resting = inScale
                ? Color(red: 0.97, green: 0.97, blue: 0.94)
                : Color(red: 0.78, green: 0.79, blue: 0.81)
            return AnyView(
                Rectangle().fill(lit ? Color.accentColor.opacity(0.85) : resting)
            )
        }
        let resting = inScale
            ? Color(red: 0.08, green: 0.08, blue: 0.09)
            : Color(red: 0.42, green: 0.43, blue: 0.46)
        return AnyView(
            Rectangle().fill(lit ? Color.accentColor : resting)
        )
    }

    private func blackX(for pitch: Int, whiteWidth: CGFloat) -> CGFloat {
        let preceding = whites.filter { $0 < pitch }.count
        return CGFloat(preceding) * whiteWidth - whiteWidth * 0.31
    }

    private func keyGesture(_ pitch: UInt8) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                if held != pitch {
                    if let held { onNoteOff(held) }
                    held = pitch
                    onNoteOn(pitch)
                }
            }
            .onEnded { _ in
                if let held { onNoteOff(held) }
                held = nil
            }
    }
}
