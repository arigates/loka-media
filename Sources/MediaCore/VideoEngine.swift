import AVFoundation
import CoreGraphics
import Foundation

public enum VideoCodec: String, CaseIterable, Identifiable, Sendable {
    case h264, hevc
    public var id: String { rawValue }
    public var title: String { self == .h264 ? "H.264 (most compatible)" : "HEVC (smaller files)" }
}

public enum VideoContainer: String, CaseIterable, Identifiable, Sendable {
    case mp4, mov
    public var id: String { rawValue }
    public var title: String { self == .mp4 ? "MP4" : "MOV (QuickTime)" }
    public var fileExtension: String { rawValue }
    var fileType: AVFileType { self == .mp4 ? .mp4 : .mov }
}

/// Target for the shorter side of the frame (so 1080 means 1080p in either orientation).
public enum VideoResolution: Int, CaseIterable, Identifiable, Sendable {
    case original = 0, p2160 = 2160, p1440 = 1440, p1080 = 1080, p720 = 720, p480 = 480, p360 = 360
    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .original: return "Original"
        case .p2160: return "4K (2160p)"
        default: return "\(rawValue)p"
        }
    }
}

public enum VideoQuality: String, CaseIterable, Identifiable, Sendable {
    case high, balanced, small, custom
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .high: return "High Quality"
        case .balanced: return "Balanced"
        case .small: return "Smallest File"
        case .custom: return "Custom Bitrate"
        }
    }

    /// Bits per pixel per frame for H.264.
    var bitsPerPixel: Double {
        switch self {
        case .high: return 0.11
        case .balanced, .custom: return 0.07
        case .small: return 0.04
        }
    }
}

public struct VideoSettings: Equatable, Sendable {
    public var codec: VideoCodec = .h264
    public var resolution: VideoResolution = .p1080
    public var quality: VideoQuality = .balanced
    /// Video bitrate in kbit/s, used when quality is `.custom`.
    public var customBitrate: Double = 4000
    /// 0 keeps the source frame rate.
    public var maxFrameRate: Double = 0
    public var removeAudio = false

    public init() {}
}

public struct VideoInfo: Equatable, Sendable {
    public var duration: Double
    /// Encoded dimensions, before the rotation transform.
    public var naturalWidth: Int
    public var naturalHeight: Int
    /// Dimensions as displayed.
    public var width: Int
    public var height: Int
    public var frameRate: Double
    public var videoBitrate: Double
    public var hasAudio: Bool
}

public struct VideoPlan: Equatable, Sendable {
    public var encodedWidth: Int
    public var encodedHeight: Int
    public var displayWidth: Int
    public var displayHeight: Int
    public var frameRate: Double
    public var videoBitrate: Int
    public var audioBitrate: Int
    public var estimatedBytes: Int
}

public enum VideoCompressor {
    public static func info(url: URL) async throws -> VideoInfo {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideoTrack }
        let duration = try await asset.load(.duration)
        let (natural, transform, fps, rate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate, .estimatedDataRate)
        let hasAudio = !(try await asset.loadTracks(withMediaType: .audio)).isEmpty
        let display = natural.applying(transform)
        return VideoInfo(duration: duration.seconds.isFinite ? duration.seconds : 0,
                         naturalWidth: Int(natural.width.rounded()), naturalHeight: Int(natural.height.rounded()),
                         width: Int(abs(display.width).rounded()), height: Int(abs(display.height).rounded()),
                         frameRate: Double(fps), videoBitrate: Double(rate), hasAudio: hasAudio)
    }

    /// Works out the output dimensions and bitrates. Shared by the size estimate and the encoder.
    public static func plan(for info: VideoInfo, settings: VideoSettings) -> VideoPlan {
        let shortSide = Double(max(1, min(info.width, info.height)))
        let scale = settings.resolution == .original ? 1 : min(1, Double(settings.resolution.rawValue) / shortSide)
        func even(_ v: Double) -> Int { max(2, Int((v / 2).rounded()) * 2) }
        let encodedWidth = even(Double(info.naturalWidth) * scale)
        let encodedHeight = even(Double(info.naturalHeight) * scale)

        let sourceFPS = info.frameRate > 0 ? info.frameRate : 30
        let fps = settings.maxFrameRate > 0 ? min(sourceFPS, settings.maxFrameRate) : sourceFPS

        var bitrate: Double
        if settings.quality == .custom {
            bitrate = max(100, settings.customBitrate) * 1000
        } else {
            bitrate = settings.quality.bitsPerPixel * Double(encodedWidth * encodedHeight) * fps
            if settings.codec == .hevc { bitrate *= 0.62 }
            // Never spend more bits than the source has.
            if info.videoBitrate > 0 { bitrate = min(bitrate, info.videoBitrate * 0.95) }
            bitrate = max(bitrate, 150_000)
        }

        let audio = (info.hasAudio && !settings.removeAudio) ? (settings.quality == .small ? 96_000 : 128_000) : 0
        let swapped = (info.width > info.height) != (info.naturalWidth > info.naturalHeight)
        return VideoPlan(encodedWidth: encodedWidth, encodedHeight: encodedHeight,
                         displayWidth: swapped ? encodedHeight : encodedWidth,
                         displayHeight: swapped ? encodedWidth : encodedHeight,
                         frameRate: fps, videoBitrate: Int(bitrate), audioBitrate: audio,
                         estimatedBytes: Int((bitrate + Double(audio)) * info.duration / 8))
    }

    /// Changes the container (MOV ↔ MP4). The video and audio streams are copied
    /// untouched when the target container can hold them, which is fast and lossless;
    /// otherwise the file is re-encoded at high quality and original resolution.
    /// Returns true when the streams were copied without re-encoding.
    @discardableResult
    public static func convert(input: URL, output: URL, container: VideoContainer,
                               progress: @escaping @Sendable (Double) -> Void) async throws -> Bool {
        let asset = AVURLAsset(url: input)
        guard !(try await asset.loadTracks(withMediaType: .video)).isEmpty else { throw MediaError.noVideoTrack }

        if let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough),
           session.supportedFileTypes.contains(container.fileType) {
            try? FileManager.default.removeItem(at: output)
            session.shouldOptimizeForNetworkUse = true
            let ticker = Task {
                while !Task.isCancelled {
                    progress(Double(session.progress))
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
            defer { ticker.cancel() }
            do {
                if #available(macOS 15.0, *) {
                    try await session.export(to: output, as: container.fileType)
                } else {
                    session.outputURL = output
                    session.outputFileType = container.fileType
                    await session.export()
                    if session.status != .completed { throw session.error ?? MediaError.failed("Conversion failed") }
                }
                progress(1)
                return true
            } catch {
                try? FileManager.default.removeItem(at: output)
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                // The streams cannot be stored in this container as they are: re-encode below.
            }
        }

        var settings = VideoSettings()
        settings.resolution = .original
        settings.quality = .high
        try await compress(input: input, output: output, settings: settings, container: container, progress: progress)
        return false
    }

    /// Re-encodes with the hardware encoder. Honours task cancellation.
    public static func compress(input: URL, output: URL, settings: VideoSettings, container: VideoContainer = .mp4,
                                progress: @escaping @Sendable (Double) -> Void) async throws {
        let info = try await info(url: input)
        let plan = plan(for: info, settings: settings)

        let asset = AVURLAsset(url: input)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideoTrack }
        let audioTrack = settings.removeAudio ? nil : try await asset.loadTracks(withMediaType: .audio).first
        let transform = try await videoTrack.load(.preferredTransform)

        try? FileManager.default.removeItem(at: output)
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: output, fileType: container.fileType)
        writer.shouldOptimizeForNetworkUse = true

        // Video
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw MediaError.failed("Unsupported video format") }
        reader.add(videoOutput)

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: plan.videoBitrate,
            AVVideoExpectedSourceFrameRateKey: plan.frameRate,
            AVVideoMaxKeyFrameIntervalDurationKey: 2.0,
        ]
        if settings.codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: settings.codec == .h264 ? AVVideoCodecType.h264 : AVVideoCodecType.hevc,
            AVVideoWidthKey: plan.encodedWidth,
            AVVideoHeightKey: plan.encodedHeight,
            AVVideoCompressionPropertiesKey: compression,
        ])
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = transform
        guard writer.canAdd(videoInput) else { throw MediaError.failed("Cannot encode with these settings") }
        writer.add(videoInput)

        // Audio
        var audioPair: (AVAssetReaderOutput, AVAssetWriterInput)?
        if let audioTrack {
            let audioOutput = AVAssetReaderAudioMixOutput(audioTracks: [audioTrack], audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: max(64_000, plan.audioBitrate),
            ])
            audioInput.expectsMediaDataInRealTime = false
            if reader.canAdd(audioOutput), writer.canAdd(audioInput) {
                reader.add(audioOutput)
                writer.add(audioInput)
                audioPair = (audioOutput, audioInput)
            }
        }

        guard reader.startReading() else { throw reader.error ?? MediaError.failed("Could not read video") }
        guard writer.startWriting() else { throw writer.error ?? MediaError.failed("Could not start encoder") }
        writer.startSession(atSourceTime: .zero)

        let state = PumpState()
        let duration = max(info.duration, 0.001)
        let frameInterval = (settings.maxFrameRate > 0 && settings.maxFrameRate < info.frameRate - 0.5)
            ? 1 / settings.maxFrameRate : 0

        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let group = DispatchGroup()

                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    var nextKeep = 0.0
                    var lastReport = -1.0
                    pump(from: videoOutput, to: videoInput, writer: writer, state: state) { sample in
                        let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                        if time - lastReport > 0.1 {
                            lastReport = time
                            progress(min(1, max(0, time / duration)))
                        }
                        guard frameInterval > 0 else { return true }
                        if time < nextKeep - 0.001 { return false } // drop to hit the target frame rate
                        nextKeep = max(nextKeep + frameInterval, time)
                        return true
                    }
                    group.leave()
                }

                if let (audioOutput, audioInput) = audioPair {
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        pump(from: audioOutput, to: audioInput, writer: writer, state: state) { _ in true }
                        group.leave()
                    }
                }

                group.notify(queue: .global()) { continuation.resume() }
            }
        } onCancel: {
            state.cancel()
        }

        if state.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            throw CancellationError()
        }
        if reader.status == .failed || writer.status == .failed {
            let error = reader.error ?? writer.error ?? MediaError.failed("Compression failed")
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            throw writer.error ?? MediaError.failed("Compression failed")
        }
        progress(1)
    }

    /// Moves samples from a reader output to a writer input until the track ends,
    /// the job is cancelled, or the writer fails.
    private static func pump(from output: AVAssetReaderOutput, to input: AVAssetWriterInput, writer: AVAssetWriter,
                             state: PumpState, keep: (CMSampleBuffer) -> Bool) {
        defer { input.markAsFinished() }
        while true {
            while !input.isReadyForMoreMediaData {
                if state.isCancelled || writer.status != .writing { return }
                usleep(1500)
            }
            if state.isCancelled { return }
            guard let sample = output.copyNextSampleBuffer() else { return }
            if !keep(sample) { continue }
            if !input.append(sample) { return }
        }
    }
}

private final class PumpState: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
