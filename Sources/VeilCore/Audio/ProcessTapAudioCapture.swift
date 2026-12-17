import AudioToolbox
import CoreAudio
import Foundation

public enum SystemAudioCaptureError: Error, LocalizedError, Sendable {
    case unsupportedMacOSVersion
    case noDefaultOutputDevice
    case createTapFailed(OSStatus)
    case createAggregateDeviceFailed(OSStatus)
    case createIOProcFailed(OSStatus)
    case startDeviceFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .unsupportedMacOSVersion:
            return "需要 macOS 14.2 及以上版本以支持系统音频捕获"
        case .noDefaultOutputDevice:
            return "未找到可用的默认音频输出设备"
        case .createTapFailed(let status):
            return "创建系统音频 Tap 失败 (OSStatus \(status))"
        case .createAggregateDeviceFailed(let status):
            return "创建聚合音频设备失败 (OSStatus \(status))"
        case .createIOProcFailed(let status):
            return "注册音频 IO 回调失败 (OSStatus \(status))"
        case .startDeviceFailed(let status):
            return "启动音频捕获失败 (OSStatus \(status))"
        }
    }
}

public protocol SystemAudioCapturing: AnyObject, Sendable {
    func start(
        outputDeviceUID: String,
        onPCM16: @escaping @Sendable ([Int16]) -> Void
    ) throws
    func stop()
}

public final class ProcessTapAudioCapture: SystemAudioCapturing, @unchecked Sendable {
    private let controlQueue = DispatchQueue(label: "ai.hexly.veil.tap.control")
    private let callbackQueue = DispatchQueue(label: "ai.hexly.veil.tap.io", qos: .userInitiated)
    private let resampler = PCMResampler(targetRate: 16_000)

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var tapFormat = AudioStreamBasicDescription()

    public init() {}

    deinit {
        stop()
    }

    public func start(
        outputDeviceUID: String,
        onPCM16: @escaping @Sendable ([Int16]) -> Void
    ) throws {
        try controlQueue.sync {
            stopLocked()
            guard #available(macOS 14.2, *) else {
                throw SystemAudioCaptureError.unsupportedMacOSVersion
            }
            guard !outputDeviceUID.isEmpty else {
                throw SystemAudioCaptureError.noDefaultOutputDevice
            }

            let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
            tapDescription.name = "Veil System Audio Tap"
            tapDescription.uuid = UUID()
            tapDescription.muteBehavior = .unmuted
            tapDescription.isPrivate = true

            var createdTapID: AudioObjectID = kAudioObjectUnknown
            let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
            guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
                throw SystemAudioCaptureError.createTapFailed(tapStatus)
            }
            tapID = createdTapID

            tapFormat = readTapFormat(tapID: createdTapID)
            resampler.reset()

            let aggregateUID = "ai.hexly.veil.aggregate.\(UUID().uuidString)"
            let aggregateDesc: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Veil System Audio Aggregate",
                kAudioAggregateDeviceUIDKey: aggregateUID,
                kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [
                    [kAudioSubDeviceUIDKey: outputDeviceUID],
                ],
                kAudioAggregateDeviceTapListKey: [
                    [
                        kAudioSubTapDriftCompensationKey: true,
                        kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
                    ],
                ],
            ]

            var createdAggregateID: AudioObjectID = kAudioObjectUnknown
            let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDesc as CFDictionary, &createdAggregateID)
            guard aggStatus == noErr, createdAggregateID != kAudioObjectUnknown else {
                stopLocked()
                throw SystemAudioCaptureError.createAggregateDeviceFailed(aggStatus)
            }
            aggregateDeviceID = createdAggregateID

            // Duplex output devices (e.g. USB speakers/headsets with built-in mics) expose their
            // own hardware input buffers before the appended process tap stream in inInputData.
            let isNonInterleaved = (tapFormat.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
            let tapBufferCount = isNonInterleaved ? max(1, Int(tapFormat.mChannelsPerFrame)) : 1

            let capturedFormat = tapFormat
            let resampler = self.resampler
            var createdIOProcID: AudioDeviceIOProcID?
            let ioStatus = AudioDeviceCreateIOProcIDWithBlock(
                &createdIOProcID,
                createdAggregateID,
                callbackQueue
            ) { _, inInputData, _, _, _ in
                let totalBuffers = Int(inInputData.pointee.mNumberBuffers)
                let tapBufferStartIndex = max(0, totalBuffers - tapBufferCount)
                let pcm16 = resampler.process(
                    audioBufferList: inInputData,
                    format: capturedFormat,
                    bufferStartIndex: tapBufferStartIndex
                )
                if !pcm16.isEmpty {
                    onPCM16(pcm16)
                }
            }
            guard ioStatus == noErr, let procID = createdIOProcID else {
                stopLocked()
                throw SystemAudioCaptureError.createIOProcFailed(ioStatus)
            }
            ioProcID = procID

            Self.configureTapOnlyInputStreamUsage(
                aggregateDeviceID: createdAggregateID,
                ioProcID: procID,
                tapStreamCount: 1
            )

            let startStatus = AudioDeviceStart(createdAggregateID, procID)
            guard startStatus == noErr else {
                stopLocked()
                throw SystemAudioCaptureError.startDeviceFailed(startStatus)
            }
        }
    }

    public func stop() {
        controlQueue.sync {
            stopLocked()
        }
    }

    private func stopLocked() {
        if aggregateDeviceID != kAudioObjectUnknown {
            if let procID = ioProcID {
                AudioDeviceStop(aggregateDeviceID, procID)
                AudioDeviceDestroyIOProcID(aggregateDeviceID, procID)
                ioProcID = nil
            }
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }

        if tapID != kAudioObjectUnknown {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tapID)
            }
            tapID = kAudioObjectUnknown
        }
        resampler.reset()
    }

    private func readTapFormat(tapID: AudioObjectID) -> AudioStreamBasicDescription {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd)
        if status != noErr {
            return asbd
        }
        return asbd
    }

    private static func configureTapOnlyInputStreamUsage(
        aggregateDeviceID: AudioObjectID,
        ioProcID: AudioDeviceIOProcID,
        tapStreamCount: Int
    ) {
        var streamListSize: UInt32 = 0
        var streamsAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(aggregateDeviceID, &streamsAddress, 0, nil, &streamListSize) == noErr else {
            return
        }
        let totalStreams = Int(streamListSize) / MemoryLayout<AudioObjectID>.size
        guard totalStreams > tapStreamCount else { return }

        guard let streamIsOnOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) else {
            return
        }
        let byteCount = streamIsOnOffset + totalStreams * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: byteCount,
            alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment
        )
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)

        let usage = raw.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
        usage.pointee.mIOProc = unsafeBitCast(ioProcID, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(totalStreams)

        let tapStartStream = max(0, totalStreams - tapStreamCount)
        let flags = raw.advanced(by: streamIsOnOffset).bindMemory(to: UInt32.self, capacity: totalStreams)
        for i in 0..<totalStreams {
            flags[i] = i >= tapStartStream ? 1 : 0
        }

        var usageAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIOProcStreamUsage,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectSetPropertyData(
            aggregateDeviceID,
            &usageAddress,
            0,
            nil,
            UInt32(byteCount),
            raw
        )
    }
}
