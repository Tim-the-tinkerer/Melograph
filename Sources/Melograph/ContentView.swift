import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct ContentView: View {
    @ObservedObject var controller: MelographController
    @ObservedObject var player: MIDIPlayer
    @ObservedObject var engine: TranscriptionEngine
    @ObservedObject var recorder: Recorder

    @Environment(\.undoManager) private var undoManager
    @State private var isDropTargeted = false
    @State private var heldPreview: UInt8?

    var body: some View {
        ZStack {
            WorkerWebView(engine: engine)
                .frame(width: 280, height: 200)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                header
                Divider()
                content
                Divider()
                footer
            }
        }
        .frame(minWidth: 960, minHeight: 620)
        .onAppear { controller.bootstrapEngine() }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .onReceive(NotificationCenter.default.publisher(for: .melographOpenPanel)) { _ in
            controller.openPanel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .melographOpenXOR)) { _ in
            controller.beginXORImport()
        }
        .onReceive(NotificationCenter.default.publisher(for: .melographOpenURL)) { note in
            if let url = note.object as? URL {
                Task { await controller.load(url: url) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .melographSave)) { _ in
            controller.saveMIDI()
        }
        .onReceive(NotificationCenter.default.publisher(for: .melographTogglePlay)) { _ in
            controller.toggleMIDI()
        }
        .onReceive(NotificationCenter.default.publisher(for: .melographStop)) { _ in
            controller.stopAll()
        }
        .onReceive(NotificationCenter.default.publisher(for: .melographRecord)) { _ in
            controller.toggleRecord()
        }
        .onChange(of: controller.editEpoch) { _ in
            undoManager?.removeAllActions(withTarget: controller)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 4]))
                    .padding(8)
                    .background(Color.accentColor.opacity(0.06))
                    .allowsHitTesting(false)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Melograph")
                    .font(.title3.weight(.semibold))
                Text(controller.workspace == .xor ? "MIDI XOR interference" : "Audio → MIDI")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Picker("", selection: workspaceSelection) {
                ForEach(MelographWorkspace.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 210)
            .labelsHidden()
            .help("Transcribe audio, or XOR two MIDI files into an interference voice")
            Spacer()
            if controller.workspace == .xor {
                Text(controller.xorStatusLine)
                    .font(.callout)
                    .foregroundStyle(controller.xorError == nil ? Color.secondary : Color.red)
                    .lineLimit(1)
            } else if recorder.isRecording {
                Label(controller.formatTime(recorder.elapsed), systemImage: "record.circle")
                    .foregroundStyle(.red)
                    .font(.headline)
            } else if controller.result == nil || controller.isBusy {
                Text(controller.statusLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                controller.openPanel()
            } label: {
                Label("Open", systemImage: "folder")
            }
            .disabled(controller.workspace == .transcribe && (controller.isBusy || recorder.isRecording))

            if controller.workspace == .transcribe {
                Button {
                    controller.toggleRecord()
                } label: {
                    Label(recorder.isRecording ? "Stop" : "Record", systemImage: recorder.isRecording ? "stop.circle.fill" : "mic")
                }
                .tint(recorder.isRecording ? .red : nil)
            }

            Button {
                controller.saveMIDI()
            } label: {
                Label("Export MIDI", systemImage: "square.and.arrow.down")
            }
            .disabled(controller.workspace == .xor ? controller.xorMix == nil : (controller.result == nil || controller.isBusy))
            .keyboardShortcut("s", modifiers: .command)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var content: some View {
        if controller.workspace == .xor {
            XORView(controller: controller, player: player, isTargeted: isDropTargeted)
        } else if let result = controller.result, !isDropTargeted {
            resultView(result)
        } else {
            VStack(spacing: 16) {
                DropZoneView(isTargeted: isDropTargeted)
                Button {
                    Task { await controller.loadSample() }
                } label: {
                    Label("Try a C major sample", systemImage: "music.note")
                }
                .disabled(controller.isBusy)
            }
            .padding(22)
        }
    }

    private func resultView(_ result: Transcription) -> some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.title)
                        .font(.headline)
                    Text(transcriptionSummary(result))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Edit notes", isOn: $controller.editingNotes)
                    .toggleStyle(.checkbox)
                    .disabled(controller.isBusy)
                    .help("Click a note in the roll to leave it out of playback and the exported MIDI. ⌘Z puts it back. Changing sensitivity detects the notes again.")
                if controller.phase == .transcribing && !controller.isUpdatingNotes {
                    ProgressView(value: engine.progress)
                        .frame(width: 140)
                }
            }
            .padding(.horizontal, 4)

            if result.containsVideo, let player = controller.originalPlayer {
                VideoPreviewView(player: player)
                    .frame(maxWidth: .infinity)
                    .frame(height: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
            }

            WaveformView(
                samples: result.samples,
                duration: result.duration,
                currentTime: player.currentTime,
                onSeek: { controller.seek(to: $0) }
            )
            .frame(height: 64)

            PianoRollView(
                notes: result.notes,
                duration: result.duration,
                currentTime: player.currentTime,
                pitchMin: result.pitchMin,
                pitchMax: result.pitchMax,
                active: player.activePitches().union(heldPreview.map { [$0] } ?? []),
                scaleClasses: scaleClasses,
                editing: controller.editingNotes && !controller.isBusy,
                onSeek: { controller.seek(to: $0) },
                onRemove: { id in
                    controller.removeTranscribedNote(id: id, undoManager: undoManager)
                }
            )
            .frame(minHeight: 220)

            KeyboardView(
                pitchMin: Int(result.pitchMin),
                pitchMax: Int(result.pitchMax),
                active: player.activePitches().union(heldPreview.map { [$0] } ?? []),
                scaleClasses: scaleClasses,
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
        .padding(18)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            transportBar
            optionsBar
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var transportBar: some View {
        HStack(spacing: 10) {
            if controller.workspace == .transcribe {
                Button {
                    controller.toggleOriginal()
                } label: {
                    Label(
                        controller.result?.containsVideo == true ? "Video" : "Original",
                        systemImage: controller.originalPlaying
                            ? "pause.fill"
                            : (controller.result?.containsVideo == true ? "film" : "waveform")
                    )
                }
                .fixedSize()
                .disabled(controller.result == nil)
            }

            Button {
                controller.toggleMIDI()
            } label: {
                Label(player.isPlaying ? "Pause MIDI" : "Play MIDI", systemImage: player.isPlaying ? "pause.fill" : "play.fill")
            }
            .fixedSize()
            .disabled(!canPlay)
            .keyboardShortcut(.space, modifiers: [])

            Button {
                controller.stopAll()
            } label: {
                Image(systemName: "stop.fill")
            }
            .disabled(!hasTimeline)

            HStack(spacing: 4) {
                Text(controller.formatTime(player.currentTime))
                    .font(.system(.body, design: .monospaced))
                Text("/")
                    .foregroundStyle(.tertiary)
                Text(controller.formatTime(playheadDuration))
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .fixedSize()

            Slider(value: Binding(
                get: { player.currentTime },
                set: { controller.seek(to: $0) }
            ), in: 0...max(0.01, playheadDuration))

            Toggle("Loop", isOn: $player.looping)
                .toggleStyle(.checkbox)
                .fixedSize()
                .disabled(!hasTimeline)

            Image(systemName: "speaker.wave.2.fill")
                .foregroundStyle(.secondary)
                .help("Volume")
            Slider(value: $player.volume, in: 0...1)
                .frame(width: 80)
                .help("Volume")
        }
    }

    @ViewBuilder
    private var optionsBar: some View {
        if controller.workspace == .xor {
            xorOptions
        } else {
            transcriptionOptions
        }
    }

    private var xorOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 18) {
                labeled("Grid") {
                    Picker("", selection: $controller.xorGrid) {
                        ForEach(XORGrid.allCases) { grid in
                            Text(grid.rawValue).tag(grid)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                    .help(controller.xorGrid.detail)
                }

                labeled("Hear") {
                    HStack(spacing: 10) {
                        Toggle("A", isOn: $controller.hearA)
                        Toggle("B", isOn: $controller.hearB)
                        Toggle("Interference", isOn: $controller.hearInterference)
                    }
                    .toggleStyle(.checkbox)
                    .help("Play the sources under the interference so it reads as a third voice")
                }

                Spacer(minLength: 0)
            }
            HStack(spacing: 18) {
                labeled("Export") {
                    Picker("", selection: $controller.xorExport) {
                        ForEach(XORExportMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(minWidth: 130)
                    .disabled(controller.xorMix == nil)
                    .help(controller.xorExport.detail)
                }

                labeled("Instrument") {
                    gmInstrumentPicker($controller.xorProgram)
                        .frame(minWidth: 180)
                        .disabled(controller.xorMix == nil)
                        .help("Timbre of the interference voice. Theremin plays in the app. Exported MIDI uses Ocarina and adds (Theremin) to the track name.")
                }

                Spacer(minLength: 0)
            }
        }
    }

    private var transcriptionOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 18) {
                labeled("Sensitivity") {
                    Picker("", selection: $controller.settings.preset) {
                        ForEach(SensitivityPreset.allCases) { preset in
                            Text(preset.rawValue).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 268)
                    .disabled(controller.result == nil || controller.isBusy)
                }

                labeled("Scale") {
                    Picker("", selection: $controller.settings.scale) {
                        ForEach(PitchScale.allCases) { scale in
                            Text(scale.title).tag(scale)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(minWidth: 124)
                    .disabled(controller.result == nil || controller.isBusy)
                    .help("Snap each detected pitch to the nearest note of this scale. Chromatic keeps the detection. A tie snaps down.")
                }

                labeled("Root") {
                    Picker("", selection: $controller.settings.root) {
                        ForEach(0..<12, id: \.self) { pitch in
                            Text(NoteNames.names[pitch]).tag(pitch)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(minWidth: 64)
                    .disabled(
                        controller.settings.scale == .chromatic
                            || controller.result == nil
                            || controller.isBusy
                    )
                    .help("Tonic of the scale. Chromatic does not use it.")
                }

                Spacer(minLength: 0)
            }

            HStack(spacing: 18) {
                labeled("Export") {
                    Picker("", selection: $controller.settings.exportMode) {
                        ForEach(MIDIExportMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(minWidth: 108)
                    .disabled(controller.result == nil)
                    .help(controller.settings.exportMode.detail)
                }

                if controller.settings.exportMode == .separated {
                    labeled("Style") {
                        Picker("", selection: $controller.settings.threePartStyle) {
                            ForEach(ThreePartStyle.allCases) { style in
                                Text(style.rawValue).tag(style)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 176)
                        .disabled(controller.result == nil)
                        .help(controller.settings.threePartStyle.detail)
                    }
                }

                labeled("Instrument") {
                    gmInstrumentPicker($controller.settings.program)
                        .frame(minWidth: 196)
                        .disabled(controller.result == nil)
                        .help("MIDI instrument for preview and export. In 3 Parts + Unified it is used by every part; in Separated it is used by Melody. Theremin plays in the app. Exported MIDI uses Ocarina and adds (Theremin) to the track name.")
                }

                Spacer(minLength: 0)
            }

            if let recommendation = controller.threePartRecommendation {
                Text(recommendation)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var workspaceSelection: Binding<MelographWorkspace> {
        Binding(
            get: { controller.workspace },
            set: { controller.setWorkspace($0) }
        )
    }

    private func transcriptionSummary(_ result: Transcription) -> String {
        var line = "\(result.noteCount) notes  ·  \(NoteNames.name(result.pitchMin))–\(NoteNames.name(result.pitchMax))  ·  \(controller.formatTime(result.duration))"
        if result.containsVideo { line += "  ·  video" }
        if controller.settings.scale != .chromatic {
            line += "  ·  snapped to \(controller.settings.scale.selectionLabel(root: controller.settings.root))"
        }
        if controller.editingNotes { line += "  ·  click a note to remove it" }
        return line
    }

    /// Nil while Chromatic is selected, so the roll and keyboard stay unchanged.
    private var scaleClasses: Set<Int>? {
        guard controller.settings.scale != .chromatic else { return nil }
        return controller.settings.scale.pitchClasses(root: controller.settings.root)
    }

    private var hasTimeline: Bool {
        if controller.workspace == .xor { return controller.xorMix != nil }
        return controller.result != nil
    }

    private var canPlay: Bool {
        if controller.workspace == .xor { return controller.xorCanPlay }
        return controller.result != nil
    }

    private var playheadDuration: TimeInterval {
        if controller.workspace == .xor { return controller.xorMix?.duration ?? 0 }
        return controller.result?.duration ?? 0
    }

    private func gmInstrumentPicker(_ selection: Binding<UInt8>) -> some View {
        Picker("", selection: selection) {
            Section("Favorites") {
                ForEach(GMInstruments.favorites, id: \.self) { program in
                    Text(GMInstruments.shortName(for: program)).tag(program)
                }
            }
            ForEach(GMInstruments.families) { family in
                Section(family.name) {
                    ForEach(family.menuPrograms, id: \.self) { program in
                        Text(GMInstruments.name(for: program)).tag(program)
                    }
                }
            }
            Section("Additional") {
                Text(GMInstruments.name(for: GMInstruments.theremin)).tag(GMInstruments.theremin)
            }
        }
        .pickerStyle(.menu)
    }

    private func labeled<V: View>(_ title: String, @ViewBuilder content: () -> V) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .foregroundStyle(.secondary)
                .fixedSize()
            content()
                .labelsHidden()
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                var url: URL?
                if let data = item as? Data, let path = String(data: data, encoding: .utf8) {
                    url = URL(string: path) ?? URL(fileURLWithPath: path)
                } else if let u = item as? URL {
                    url = u
                } else if let path = item as? String {
                    url = URL(string: path) ?? URL(fileURLWithPath: path)
                }
                guard let url else { return }
                lock.lock()
                urls.append(url)
                lock.unlock()
            }
        }
        group.notify(queue: .main) {
            let found = urls
            Task { @MainActor in
                controller.openFiles(found)
            }
        }
        return true
    }
}
