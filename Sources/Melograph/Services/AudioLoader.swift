import AVFoundation
import CoreMedia
import Foundation
import UniformTypeIdentifiers

struct LoadedAudio {
    var samples: [Float]
    var sampleRate: Double
    var duration: TimeInterval
    var sourceURL: URL
    var originalChannels: Int
    var originalSampleRate: Double
    var containsVideo: Bool
}

enum AudioLoader {
    static let targetRate: Double = 22_050

    static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "avi", "mkv", "webm", "mpg", "mpeg",
        "3gp", "3g2", "mts", "m2ts", "wmv", "flv", "ts",
    ]

    static func looksLikeVideo(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if videoExtensions.contains(ext) { return true }
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .audiovisualContent) && !type.conforms(to: .audio) {
                return true
            }
            if type.conforms(to: .movie) { return true }
        }
        return false
    }

    static func load(url: URL) async throws -> LoadedAudio {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        if looksLikeVideo(url) {
            return try await Task.detached(priority: .userInitiated) {
                try await loadFromAsset(url: url)
            }.value
        }
        do {
            return try await Task.detached(priority: .userInitiated) {
                try loadAudioFile(url: url)
            }.value
        } catch {
            return try await Task.detached(priority: .userInitiated) {
                try await loadFromAsset(url: url)
            }.value
        }
    }

    static func loadAudioFile(url: URL) throws -> LoadedAudio {
        let file = try AVAudioFile(forReading: url)
        let srcFormat = file.processingFormat
        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0 else { throw MelographError.emptyAudio }
        guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: frameCount) else {
            throw MelographError.decodeFailed
        }
        try file.read(into: srcBuffer)

        let mono = mixDown(srcBuffer)
        guard !mono.isEmpty else { throw MelographError.emptyAudio }

        let samples: [Float]
        if abs(srcFormat.sampleRate - targetRate) < 0.5 {
            samples = mono
        } else {
            samples = try resample(mono, from: srcFormat.sampleRate, to: targetRate)
        }

        return LoadedAudio(
            samples: samples,
            sampleRate: targetRate,
            duration: Double(samples.count) / targetRate,
            sourceURL: url,
            originalChannels: Int(srcFormat.channelCount),
            originalSampleRate: srcFormat.sampleRate,
            containsVideo: false
        )
    }

    static func loadFromAsset(url: URL) async throws -> LoadedAudio {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = audioTracks.first else { throw MelographError.noAudioTrack }
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let containsVideo = !videoTracks.isEmpty

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw MelographError.decodeFailed
        }

        let outputSettings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MelographError.decodeFailed }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? MelographError.decodeFailed
        }

        var samples: [Float] = []
        var nativeRate = targetRate
        var channels = 1
        while let sampleBuffer = output.copyNextSampleBuffer() {
            appendPCM(sampleBuffer, into: &samples, rate: &nativeRate, channels: &channels)
            CMSampleBufferInvalidate(sampleBuffer)
        }
        if reader.status == .failed {
            throw reader.error ?? MelographError.decodeFailed
        }
        guard !samples.isEmpty else { throw MelographError.emptyAudio }

        let resampled: [Float]
        if abs(nativeRate - targetRate) < 0.5 {
            resampled = samples
        } else {
            resampled = try resample(samples, from: nativeRate, to: targetRate)
        }

        return LoadedAudio(
            samples: resampled,
            sampleRate: targetRate,
            duration: Double(resampled.count) / targetRate,
            sourceURL: url,
            originalChannels: channels,
            originalSampleRate: nativeRate,
            containsVideo: containsVideo
        )
    }

    private static func appendPCM(
        _ sampleBuffer: CMSampleBuffer,
        into samples: inout [Float],
        rate: inout Double,
        channels: inout Int
    ) {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
        else { return }
        rate = asbd.mSampleRate
        channels = max(1, Int(asbd.mChannelsPerFrame))
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }

        var length = 0
        var pointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(
            block,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &length,
            dataPointerOut: &pointer
        )
        guard status == kCMBlockBufferNoErr, let pointer, length > 0 else { return }

        let count = length / MemoryLayout<Float>.size
        guard count > 0 else { return }
        let floats = UnsafeBufferPointer(
            start: UnsafeRawPointer(pointer).assumingMemoryBound(to: Float.self),
            count: count
        )
        if channels <= 1 {
            samples.append(contentsOf: floats)
            return
        }
        let frames = count / channels
        samples.reserveCapacity(samples.count + frames)
        let scale = 1 / Float(channels)
        for i in 0..<frames {
            var sum: Float = 0
            let base = i * channels
            for c in 0..<channels {
                sum += floats[base + c]
            }
            samples.append(sum * scale)
        }
    }

    static func mixDown(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let n = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard n > 0, channels > 0, let data = buffer.floatChannelData else { return [] }
        if channels == 1 {
            return Array(UnsafeBufferPointer(start: data[0], count: n))
        }
        var out = [Float](repeating: 0, count: n)
        let scale = 1 / Float(channels)
        for c in 0..<channels {
            let ptr = data[c]
            for i in 0..<n {
                out[i] += ptr[i] * scale
            }
        }
        return out
    }

    static func resample(_ samples: [Float], from: Double, to: Double) throws -> [Float] {
        guard let srcFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: from,
            channels: 1,
            interleaved: false
        ),
            let dstFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: to,
                channels: 1,
                interleaved: false
            ),
            let converter = AVAudioConverter(from: srcFormat, to: dstFormat)
        else {
            throw MelographError.resampleFailed
        }

        guard let srcBuffer = AVAudioPCMBuffer(
            pcmFormat: srcFormat,
            frameCapacity: AVAudioFrameCount(samples.count)
        ) else {
            throw MelographError.resampleFailed
        }
        srcBuffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            srcBuffer.floatChannelData![0].update(from: base, count: samples.count)
        }

        let ratio = to / from
        let dstFrames = AVAudioFrameCount((Double(samples.count) * ratio).rounded(.up) + 32)
        guard let dstBuffer = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: dstFrames) else {
            throw MelographError.resampleFailed
        }

        var error: NSError?
        var consumed = false
        let status = converter.convert(to: dstBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return srcBuffer
        }
        if let error { throw error }
        if status == .error { throw MelographError.resampleFailed }

        let n = Int(dstBuffer.frameLength)
        guard n > 0, let channel = dstBuffer.floatChannelData else { throw MelographError.emptyAudio }
        return Array(UnsafeBufferPointer(start: channel[0], count: n))
    }
}

enum WAVWriter {
    static func data(samples: [Float], sampleRate: Int = 22_050) -> Data {
        let count = samples.count
        var pcm = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let clipped = max(-1, min(1, samples[i]))
            pcm[i] = Int16((clipped * Float(Int16.max)).rounded())
        }
        let dataSize = count * 2
        var data = Data()
        data.reserveCapacity(44 + dataSize)

        func ascii(_ s: String) { data.append(contentsOf: s.utf8) }
        func u32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func u16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        ascii("RIFF")
        u32(UInt32(36 + dataSize))
        ascii("WAVE")
        ascii("fmt ")
        u32(16)
        u16(1)
        u16(1)
        u32(UInt32(sampleRate))
        u32(UInt32(sampleRate * 2))
        u16(2)
        u16(16)
        ascii("data")
        u32(UInt32(dataSize))
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
