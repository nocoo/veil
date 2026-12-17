import AudioToolbox
import CoreMedia
import Foundation
import OSLog
import ScreenCaptureKit

private let sckLogger = Logger(subsystem: "ai.hexly.veil", category: "ScreenCaptureAudio")

public enum SystemAudioCaptureError: Error, LocalizedError, Equatable, Sendable {
    case permissionDenied
    case noDisplayFound
    case streamFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "需要「录屏与系统录音」权限以捕获系统播放音频"
        case .noDisplayFound:
            return "未找到可用于 ScreenCaptureKit 的显示器"
        case .streamFailed(let message):
            return "系统音频捕获中断：\(message)"
        }
    }

    public static func classify(_ error: Error) -> SystemAudioCaptureError {
        if let known = error as? SystemAudioCaptureError {
            return known
        }
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain
            && nsError.code == SCStreamError.userDeclined.rawValue {
            return .permissionDenied
        }
        return .streamFailed(error.localizedDescription)
    }
}

public protocol SystemAudioCapturing: AnyObject, Sendable {
    func start(
        onPCM16: @escaping @Sendable ([Int16]) -> Void,
        onError: @escaping @Sendable (SystemAudioCaptureError) -> Void
    ) async throws
    func stop() async
}

/// Captures global macOS system playback audio via ScreenCaptureKit (`SCStream`),
/// matching Lyre and Rosō: native 48 kHz capture downsampled in user space to 16 kHz mono Int16,
/// with deterministic `SCStreamError.userDeclined` permission detection.
public final class ScreenCaptureAudioCapture: NSObject, SystemAudioCapturing, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let stateLock = NSLock()
    private let sampleQueue = DispatchQueue(label: "ai.hexly.veil.sck.audio", qos: .userInitiated)
    private let screenDiscardQueue = DispatchQueue(label: "ai.hexly.veil.sck.screen", qos: .background)
    private let resampler = PCMResampler(targetRate: 16_000)

    private var stream: SCStream?
    private var onPCM16: (@Sendable ([Int16]) -> Void)?
    private var onError: (@Sendable (SystemAudioCaptureError) -> Void)?
    private var audioFramesLogged = 0

    public override init() {
        super.init()
    }

    public func start(
        onPCM16: @escaping @Sendable ([Int16]) -> Void,
        onError: @escaping @Sendable (SystemAudioCaptureError) -> Void
    ) async throws {
        await stop()

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: false
            )
        } catch {
            let classified = SystemAudioCaptureError.classify(error)
            sckLogger.warning("SCShareableContent failed: \(classified.localizedDescription, privacy: .public)")
            throw classified
        }

        guard let display = content.displays.first else {
            throw SystemAudioCaptureError.noDisplayFound
        }

        let filter = SCContentFilter(
            display: display,
            excludingApplications: [],
            exceptingWindows: []
        )

        let config = SCStreamConfiguration()
        // Minimal dummy video stream required by SCStream for audio-only capture.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 1
        config.showsCursor = false

        // Capture native 48 kHz mono and downsample in user space to avoid Bluetooth HAL SRC glitches.
        config.capturesAudio = true
        config.sampleRate = 48_000
        config.channelCount = 1
        config.excludesCurrentProcessAudio = true

        stateLock.withLock {
            self.onPCM16 = onPCM16
            self.onError = onError
            self.audioFramesLogged = 0
            self.resampler.reset()
        }

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: screenDiscardQueue)
            try await newStream.startCapture()
        } catch {
            stateLock.withLock {
                self.onPCM16 = nil
                self.onError = nil
            }
            let classified = SystemAudioCaptureError.classify(error)
            sckLogger.warning("SCStream startCapture failed: \(classified.localizedDescription, privacy: .public)")
            throw classified
        }

        stateLock.withLock {
            self.stream = newStream
        }
        sckLogger.info("ScreenCaptureKit audio stream started (48kHz -> 16kHz mono)")
    }

    public func stop() async {
        let existing: SCStream? = stateLock.withLock {
            let current = self.stream
            self.stream = nil
            self.onPCM16 = nil
            self.onError = nil
            self.resampler.reset()
            return current
        }
        if let existing {
            try? await existing.stopCapture()
            sckLogger.info("ScreenCaptureKit audio stream stopped")
        }
    }

    public func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of outputType: SCStreamOutputType
    ) {
        guard outputType == .audio, sampleBuffer.isValid else { return }
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return
        }
        let asbd = asbdPtr.pointee
        let channels = max(1, Int(asbd.mChannelsPerFrame))

        var blockBuffer: CMBlockBuffer?
        let listSize = MemoryLayout<AudioBufferList>.size + max(0, channels - 1) * MemoryLayout<AudioBuffer>.size
        let rawList = UnsafeMutableRawPointer.allocate(
            byteCount: listSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawList.deallocate() }
        let audioBufferListPtr = rawList.bindMemory(to: AudioBufferList.self, capacity: 1)

        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferListPtr,
            bufferListSize: listSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return }

        let pcm16 = resampler.process(audioBufferList: audioBufferListPtr, format: asbd, bufferStartIndex: 0)
        guard !pcm16.isEmpty else { return }

        let handler: (@Sendable ([Int16]) -> Void)? = stateLock.withLock {
            audioFramesLogged += 1
            if audioFramesLogged == 1 {
                sckLogger.info("First SCK audio frame received: samples=\(pcm16.count, privacy: .public) rate=\(asbd.mSampleRate, privacy: .public)")
            }
            return self.onPCM16
        }
        handler?(pcm16)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        let classified = SystemAudioCaptureError.classify(error)
        sckLogger.warning("SCStream stopped with error: \(classified.localizedDescription, privacy: .public)")
        let errorHandler: (@Sendable (SystemAudioCaptureError) -> Void)? = stateLock.withLock {
            self.stream = nil
            return self.onError
        }
        errorHandler?(classified)
    }
}
