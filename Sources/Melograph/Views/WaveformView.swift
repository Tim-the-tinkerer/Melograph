import SwiftUI

struct WaveformView: View {
    let samples: [Float]
    let duration: TimeInterval
    let currentTime: TimeInterval
    var onSeek: (TimeInterval) -> Void

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                let peaks = downsample(width: max(1, Int(size.width)))
                let mid = size.height / 2
                var path = Path()
                for (i, amp) in peaks.enumerated() {
                    let x = CGFloat(i)
                    let h = CGFloat(amp) * (size.height * 0.46)
                    path.move(to: CGPoint(x: x, y: mid - h))
                    path.addLine(to: CGPoint(x: x, y: mid + h))
                }
                ctx.stroke(
                    path,
                    with: .color(Color.accentColor.opacity(0.85)),
                    lineWidth: 1
                )

                if duration > 0 {
                    let x = CGFloat(currentTime / duration) * size.width
                    var playhead = Path()
                    playhead.move(to: CGPoint(x: x, y: 0))
                    playhead.addLine(to: CGPoint(x: x, y: size.height))
                    ctx.stroke(playhead, with: .color(.primary.opacity(0.75)), lineWidth: 1)
                }
            }
            .background(Color(nsColor: .underPageBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0, geo.size.width > 0 else { return }
                        onSeek(Double(value.location.x / geo.size.width) * duration)
                    }
            )
        }
    }

    private func downsample(width: Int) -> [Float] {
        guard width > 0, !samples.isEmpty else { return [] }
        let count = samples.count
        var out = [Float](repeating: 0, count: width)
        let step = Double(count) / Double(width)
        for i in 0..<width {
            let start = Int(Double(i) * step)
            let end = min(count, Int(Double(i + 1) * step))
            var peak: Float = 0
            if start < end {
                for s in start..<end {
                    peak = max(peak, abs(samples[s]))
                }
            }
            out[i] = peak
        }
        return out
    }
}
