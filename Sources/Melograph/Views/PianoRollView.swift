import SwiftUI

struct PianoRollView: View {
    let notes: [NoteEvent]
    let duration: TimeInterval
    let currentTime: TimeInterval
    let pitchMin: UInt8
    let pitchMax: UInt8
    let active: Set<UInt8>
    /// Pitch classes in the selected scale. Nil draws every row the usual way.
    var scaleClasses: Set<Int>? = nil
    var ghosts: [NoteEvent] = []
    var editing = false
    var onSeek: (TimeInterval) -> Void
    var onRemove: ((Int) -> Void)? = nil

    @State private var hoveredNoteID: Int?

    var body: some View {
        GeometryReader { geo in
            let layout = makeLayout(size: geo.size)
            Canvas { ctx, size in
                drawGrid(ctx: ctx, size: size, layout: layout)
                drawGhosts(ctx: ctx, size: size, layout: layout)
                drawNotes(ctx: ctx, size: size, layout: layout)
                drawPlayhead(ctx: ctx, size: size, layout: layout)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(editing ? Color.accentColor.opacity(0.85) : Color.primary.opacity(0.08), lineWidth: editing ? 1.5 : 1)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !editing else { return }
                        onSeek(time(atX: value.location.x, width: geo.size.width, layout: layout))
                    }
                    .onEnded { value in
                        guard editing else { return }
                        if let id = noteID(at: value.location, size: geo.size, layout: layout) {
                            onRemove?(id)
                        } else {
                            onSeek(time(atX: value.location.x, width: geo.size.width, layout: layout))
                        }
                    }
            )
            .onContinuousHover { phase in
                guard editing else {
                    hoveredNoteID = nil
                    return
                }
                switch phase {
                case .active(let location):
                    hoveredNoteID = noteID(at: location, size: geo.size, layout: layout)
                case .ended:
                    hoveredNoteID = nil
                }
            }
        }
    }

    private struct Layout {
        let pitchLo: Int
        let pitchHi: Int
        let pitchCount: Int
        let windowStart: TimeInterval
        let window: TimeInterval
        let rowH: CGFloat
        let leftGutter: CGFloat
    }

    private func makeLayout(size: CGSize) -> Layout {
        var lo = Int(pitchMin) - 2
        var hi = Int(pitchMax) + 2
        lo = max(21, lo)
        hi = min(108, max(hi, lo + 12))
        let count = max(1, hi - lo + 1)
        let dur = max(duration, 0.01)
        let window: TimeInterval
        let start: TimeInterval
        if dur <= 24 {
            window = dur
            start = 0
        } else {
            window = min(dur, 16)
            let target = currentTime - window * 0.25
            start = min(max(0, target), max(0, dur - window))
        }
        return Layout(
            pitchLo: lo,
            pitchHi: hi,
            pitchCount: count,
            windowStart: start,
            window: window,
            rowH: max(3, (size.height - 8) / CGFloat(count)),
            leftGutter: 40
        )
    }

    private func drawGrid(ctx: GraphicsContext, size: CGSize, layout: Layout) {
        let usable = size.width - layout.leftGutter
        for i in 0..<layout.pitchCount {
            let pitch = layout.pitchHi - i
            let y = 4 + CGFloat(i) * layout.rowH
            let inScale = scaleClasses?.contains(pitch % 12) ?? true
            if !inScale {
                var row = Path()
                row.addRect(CGRect(x: layout.leftGutter, y: y, width: usable, height: layout.rowH))
                ctx.fill(row, with: .color(Color.primary.opacity(0.09)))
            } else if NoteNames.isBlackKey(pitch) {
                var row = Path()
                row.addRect(CGRect(x: layout.leftGutter, y: y, width: usable, height: layout.rowH))
                ctx.fill(row, with: .color(Color.primary.opacity(0.045)))
            }
            if pitch % 12 == 0 {
                var line = Path()
                line.move(to: CGPoint(x: layout.leftGutter, y: y + layout.rowH))
                line.addLine(to: CGPoint(x: size.width, y: y + layout.rowH))
                ctx.stroke(line, with: .color(Color.primary.opacity(0.08)), lineWidth: 1)

                let name = Text(NoteNames.name(UInt8(pitch)))
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
                ctx.draw(name, at: CGPoint(x: 20, y: y + layout.rowH * 0.5), anchor: .center)
            }
        }

        let beats = max(1, Int(layout.window / 0.5))
        for b in 0...beats {
            let t = layout.windowStart + Double(b) * 0.5
            let x = xPos(time: t, width: size.width, layout: layout)
            var line = Path()
            line.move(to: CGPoint(x: x, y: 4))
            line.addLine(to: CGPoint(x: x, y: size.height - 4))
            ctx.stroke(line, with: .color(Color.primary.opacity(b % 2 == 0 ? 0.08 : 0.04)), lineWidth: 1)
        }
    }

    private func drawGhosts(ctx: GraphicsContext, size: CGSize, layout: Layout) {
        let windowEnd = layout.windowStart + layout.window
        for note in ghosts {
            if note.end < layout.windowStart || note.start > windowEnd { continue }
            let pitch = Int(note.pitch)
            if pitch < layout.pitchLo || pitch > layout.pitchHi { continue }
            let i = layout.pitchHi - pitch
            let x = xPos(time: note.start, width: size.width, layout: layout)
            let x2 = xPos(time: note.end, width: size.width, layout: layout)
            let w = max(2, x2 - x)
            let y = 4 + CGFloat(i) * layout.rowH + 1
            let h = max(2, layout.rowH - 2)
            let rect = CGRect(x: x, y: y, width: w, height: h)
            let path = Path(roundedRect: rect, cornerRadius: min(3, h / 2))
            ctx.fill(path, with: .color(Color.primary.opacity(0.22)))
        }
    }

    private func drawNotes(ctx: GraphicsContext, size: CGSize, layout: Layout) {
        for note in notes {
            guard let rect = barRect(note: note, size: size, layout: layout) else { continue }
            let path = Path(roundedRect: rect, cornerRadius: min(3, rect.height / 2))
            let lit = active.contains(note.pitch) && currentTime >= note.start && currentTime < note.end
            let alpha = 0.45 + note.amplitude * 0.55
            let color: Color
            if editing && hoveredNoteID == note.id {
                color = Color.red.opacity(0.85)
            } else if lit {
                color = Color.yellow.opacity(0.95)
            } else {
                color = Color.accentColor.opacity(alpha)
            }
            ctx.fill(path, with: .color(color))
        }
    }

    private func barRect(note: NoteEvent, size: CGSize, layout: Layout) -> CGRect? {
        let windowEnd = layout.windowStart + layout.window
        if note.end < layout.windowStart || note.start > windowEnd { return nil }
        let pitch = Int(note.pitch)
        if pitch < layout.pitchLo || pitch > layout.pitchHi { return nil }
        let i = layout.pitchHi - pitch
        let x = xPos(time: note.start, width: size.width, layout: layout)
        let x2 = xPos(time: note.end, width: size.width, layout: layout)
        let y = 4 + CGFloat(i) * layout.rowH + 1
        let h = max(2, layout.rowH - 2)
        return CGRect(x: x, y: y, width: max(3, x2 - x), height: h)
    }

    private func noteID(at point: CGPoint, size: CGSize, layout: Layout) -> Int? {
        for note in notes.reversed() {
            guard let rect = barRect(note: note, size: size, layout: layout), rect.contains(point) else { continue }
            return note.id
        }
        return nil
    }

    private func drawPlayhead(ctx: GraphicsContext, size: CGSize, layout: Layout) {
        let x = xPos(time: currentTime, width: size.width, layout: layout)
        var line = Path()
        line.move(to: CGPoint(x: x, y: 2))
        line.addLine(to: CGPoint(x: x, y: size.height - 2))
        ctx.stroke(line, with: .color(Color.orange), lineWidth: 1.5)
    }

    private func xPos(time: TimeInterval, width: CGFloat, layout: Layout) -> CGFloat {
        let usable = width - layout.leftGutter
        let frac = (time - layout.windowStart) / max(0.001, layout.window)
        return layout.leftGutter + CGFloat(frac) * usable
    }

    private func time(atX x: CGFloat, width: CGFloat, layout: Layout) -> TimeInterval {
        let usable = width - layout.leftGutter
        let frac = Double((x - layout.leftGutter) / max(1, usable))
        return min(max(0, layout.windowStart + frac * layout.window), duration)
    }
}
