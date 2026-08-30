import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DropZoneView: View {
    var isTargeted: Bool
    var compact: Bool = false

    var body: some View {
        VStack(spacing: compact ? 8 : 14) {
            Image(systemName: "waveform.badge.mic")
                .font(.system(size: compact ? 28 : 44, weight: .light))
                .foregroundStyle(isTargeted ? Color.accentColor : Color.primary.opacity(0.55))
            Text(isTargeted ? "Release to transcribe" : "Drop audio or video")
                .font(compact ? .headline : .title2.weight(.semibold))
            Text("WAV, MP3, M4A, FLAC, MP4, MOV, M4V — or record from the mic")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if !compact {
                Text("Works best with a single instrument or vocal")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isTargeted ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.primary.opacity(0.12),
                    style: StrokeStyle(lineWidth: isTargeted ? 2.5 : 1.5, dash: [8, 6])
                )
        )
    }
}
