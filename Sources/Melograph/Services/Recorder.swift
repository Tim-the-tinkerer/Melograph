import AVFoundation
import Foundation

@MainActor
final class Recorder: ObservableObject {
    @Published var isRecording = false
    @Published var elapsed: TimeInterval = 0

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var startedAt: Date?

    func start() async throws -> URL {
        stopTimer()
        recorder?.stop()

        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        if !granted {
            throw MelographError.microphoneDenied
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("melograph-recording-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let rec = try AVAudioRecorder(url: url, settings: settings)
        rec.isMeteringEnabled = true
        if !rec.record() {
            throw MelographError.transcriptionFailed("Couldn’t start recording.")
        }
        recorder = rec
        startedAt = Date()
        elapsed = 0
        isRecording = true
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let started = self.startedAt else { return }
                self.elapsed = Date().timeIntervalSince(started)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        return url
    }

    func stop() -> URL? {
        stopTimer()
        guard let recorder else {
            isRecording = false
            return nil
        }
        recorder.stop()
        let url = recorder.url
        self.recorder = nil
        isRecording = false
        return url
    }

    func cancel() {
        let url = stop()
        if let url {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        startedAt = nil
    }
}
