import AudioToolbox
import Foundation
import Testing
@testable import VeilCore

@Suite("Audio DSP & Activity Gate")
struct AudioTests {
    @Test("PCMResampler downsamples 48kHz exact integer ratio to 16kHz")
    func downsample48kTo16k() {
        let resampler = PCMResampler(targetRate: 16_000)
        let input = [Float](repeating: 0.5, count: 480)
        let out = resampler.downsampleMono(input, sourceRate: 48_000)
        #expect(out.count == 160)
        #expect(abs(Int(out[0]) - 16384) <= 2)
    }

    @Test("PCMResampler preserves fractional phase continuity at 44.1kHz")
    func downsample44_1kContinuity() {
        let resampler = PCMResampler(targetRate: 16_000)
        let chunkA = [Float](repeating: 0.25, count: 441)
        let chunkB = [Float](repeating: 0.25, count: 441)
        let outA = resampler.downsampleMono(chunkA, sourceRate: 44_100)
        let outB = resampler.downsampleMono(chunkB, sourceRate: 44_100)
        let total = outA.count + outB.count
        #expect(total == 320 || total == 321)
    }

    @Test("PCMResampler mixes interleaved stereo Float32 AudioBufferList to mono")
    func processInterleavedStereoFloat32() {
        let resampler = PCMResampler(targetRate: 16_000)
        var interleaved: [Float] = []
        for _ in 0..<48 {
            interleaved.append(0.8)
            interleaved.append(0.2)
        }
        let asbd = AudioStreamBasicDescription(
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

        let out: [Int16] = interleaved.withUnsafeMutableBufferPointer { buf in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(buf.count * MemoryLayout<Float>.size),
                    mData: buf.baseAddress
                )
            )
            return withUnsafePointer(to: &abl) { ptr in
                resampler.process(audioBufferList: ptr, format: asbd)
            }
        }
        #expect(out.count == 16)
        #expect(abs(Int(out[0]) - 16384) <= 2)
    }

    @Test("PCMResampler reads appended tap buffer when duplex sub-device precedes it")
    func processDuplexSubDeviceOffset() {
        let resampler = PCMResampler(targetRate: 16_000)
        var silentMic = [Float](repeating: 0.0, count: 96)
        var tapAudio = [Float](repeating: 0.5, count: 96)
        let asbd = AudioStreamBasicDescription(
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

        let listSize = MemoryLayout<AudioBufferList>.size + MemoryLayout<AudioBuffer>.size
        let rawList = UnsafeMutableRawPointer.allocate(
            byteCount: listSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawList.deallocate() }
        let ablPtr = rawList.bindMemory(to: AudioBufferList.self, capacity: 1)
        ablPtr.pointee.mNumberBuffers = 2

        let out: [Int16] = silentMic.withUnsafeMutableBufferPointer { micBuf in
            tapAudio.withUnsafeMutableBufferPointer { tapBuf in
                let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
                buffers[0] = AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(micBuf.count * MemoryLayout<Float>.size),
                    mData: micBuf.baseAddress
                )
                buffers[1] = AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(tapBuf.count * MemoryLayout<Float>.size),
                    mData: tapBuf.baseAddress
                )
                return resampler.process(audioBufferList: ablPtr, format: asbd, bufferStartIndex: 1)
            }
        }
        #expect(out.count == 16)
        #expect(abs(Int(out[0]) - 16384) <= 2)
    }

    @Test("AudioActivityGate buffers pre-roll, activates on voice, commits pause, and idles out")
    func activityGateLifecycle() {
        let gate = AudioActivityGate(
            sampleRate: 16_000,
            voiceAmplitudeThreshold: 300,
            preRollMs: 200,
            pauseCommitMs: 500,
            idleDisconnectSeconds: 5.0,
            zeroCheckSeconds: 2.0
        )

        let lowNoise = [Int16](repeating: 40, count: 1600) // 100ms non-zero below speech threshold
        #expect(gate.push(lowNoise).isEmpty)
        #expect(gate.push(lowNoise).isEmpty)

        let voiced = [Int16](repeating: 2000, count: 1600)
        let activateActions = gate.push(voiced)
        #expect(activateActions.count == 1)
        if case .activate(let preRoll) = activateActions[0] {
            #expect(preRoll.count == 3200) // capped to 200ms pre-roll
            #expect(preRoll.last == 2000)
        } else {
            Issue.record("Expected activate action")
        }

        // Push 500ms of low silence -> should forward and trigger commitPause once
        var sawCommit = 0
        for _ in 0..<6 {
            let actions = gate.push(lowNoise)
            if actions.contains(.commitPause) { sawCommit += 1 }
        }
        #expect(sawCommit == 1)

        // Push until 5 seconds total silence -> triggers idleDisconnect
        var sawIdle = false
        for _ in 0..<50 {
            let actions = gate.push(lowNoise)
            if actions.contains(.idleDisconnect) {
                sawIdle = true
                break
            }
        }
        #expect(sawIdle)
    }

    @Test("AudioActivityGate flags persistent all-zero buffers and clears warning on any non-zero audio")
    func activityGateZeroPermissionWarning() {
        let gate = AudioActivityGate(sampleRate: 16_000, zeroCheckSeconds: 1.0)
        let zeros = [Int16](repeating: 0, count: 8_000)
        #expect(gate.push(zeros).isEmpty)
        #expect(gate.push(zeros) == [.possiblePermissionDenied])
        // Should not spam repeat warnings
        #expect(gate.push(zeros).isEmpty)
        // Low-level non-zero sample clears warning immediately
        let quiet = [Int16](repeating: 25, count: 1_600)
        #expect(gate.push(quiet) == [.audioDetected])
    }
}
