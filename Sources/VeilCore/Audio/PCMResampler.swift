import AudioToolbox
import Foundation

public final class PCMResampler: @unchecked Sendable {
    public let targetRate: Double
    private var fractionalPhase: Double = 0
    private var prevSample: Float = 0
    private var lastSourceRate: Double = 0

    public init(targetRate: Double = 16_000.0) {
        self.targetRate = targetRate
    }

    public func reset() {
        fractionalPhase = 0
        prevSample = 0
        lastSourceRate = 0
    }

    public func downsampleMono(_ mono: [Float], sourceRate: Double) -> [Int16] {
        guard !mono.isEmpty, sourceRate > 0 else { return [] }

        if abs(sourceRate - lastSourceRate) > 1.0 {
            fractionalPhase = 0
            prevSample = mono[0]
            lastSourceRate = sourceRate
        }

        if abs(sourceRate - targetRate) < 1.0 {
            prevSample = mono[mono.count - 1]
            return mono.map(Self.floatToPCM16)
        }

        let step = sourceRate / targetRate
        let intStep = Int(step.rounded())
        if step > 1.0,
           abs(step - Double(intStep)) < 1e-6,
           fractionalPhase == 0.0,
           mono.count % intStep == 0 {
            let outCount = mono.count / intStep
            var out = [Int16]()
            out.reserveCapacity(outCount)
            let inv = 1.0 / Float(intStep)
            for i in 0..<outCount {
                var acc: Float = 0
                let base = i * intStep
                for k in 0..<intStep {
                    acc += mono[base + k]
                }
                out.append(Self.floatToPCM16(acc * inv))
            }
            prevSample = mono[mono.count - 1]
            return out
        }

        var out = [Int16]()
        out.reserveCapacity(Int(Double(mono.count) / step) + 2)
        var pos = fractionalPhase
        let count = mono.count
        while pos < Double(count) {
            let idx = Int(floor(pos))
            let frac = Float(pos - Double(idx))
            let s0: Float = idx < 0 ? prevSample : mono[idx]
            let s1: Float = (idx + 1) < count ? mono[idx + 1] : mono[count - 1]
            out.append(Self.floatToPCM16(s0 + (s1 - s0) * frac))
            pos += step
        }
        fractionalPhase = pos - Double(count)
        prevSample = mono[count - 1]
        return out
    }

    public func process(
        audioBufferList: UnsafePointer<AudioBufferList>,
        format: AudioStreamBasicDescription,
        bufferStartIndex: Int = 0
    ) -> [Int16] {
        let srcRate = format.mSampleRate > 0 ? format.mSampleRate : 48_000.0
        let channels = max(1, Int(format.mChannelsPerFrame))
        let isFloat = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let bitsPerChannel = Int(format.mBitsPerChannel)

        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBufferList))
        guard bufferStartIndex >= 0, bufferStartIndex < buffers.count else { return [] }

        var mono = [Float]()
        if isFloat && bitsPerChannel == 32 {
            if isNonInterleaved {
                let endIdx = min(buffers.count, bufferStartIndex + channels)
                guard let firstData = buffers[bufferStartIndex].mData else { return [] }
                let frameCount = Int(buffers[bufferStartIndex].mDataByteSize) / MemoryLayout<Float>.size
                guard frameCount > 0 else { return [] }
                mono = [Float](repeating: 0, count: frameCount)
                let bufCount = max(1, endIdx - bufferStartIndex)
                let invCount = 1.0 / Float(bufCount)
                if bufCount == 1 {
                    let src = firstData.assumingMemoryBound(to: Float.self)
                    for i in 0..<frameCount {
                        mono[i] = src[i]
                    }
                } else {
                    for offset in 0..<bufCount {
                        let buf = buffers[bufferStartIndex + offset]
                        guard let chData = buf.mData else { continue }
                        let src = chData.assumingMemoryBound(to: Float.self)
                        let chFrames = min(frameCount, Int(buf.mDataByteSize) / MemoryLayout<Float>.size)
                        for i in 0..<chFrames {
                            mono[i] += src[i] * invCount
                        }
                    }
                }
            } else {
                let buf = buffers[bufferStartIndex]
                guard let data = buf.mData else { return [] }
                let bufChannels = max(1, Int(buf.mNumberChannels))
                let totalFloats = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
                let frameCount = totalFloats / bufChannels
                guard frameCount > 0 else { return [] }
                let src = data.assumingMemoryBound(to: Float.self)
                mono = [Float](repeating: 0, count: frameCount)
                if bufChannels == 1 {
                    for i in 0..<frameCount {
                        mono[i] = src[i]
                    }
                } else {
                    let invCh = 1.0 / Float(bufChannels)
                    for i in 0..<frameCount {
                        var sum: Float = 0
                        let base = i * bufChannels
                        for c in 0..<bufChannels {
                            sum += src[base + c]
                        }
                        mono[i] = sum * invCh
                    }
                }
            }
        } else if !isFloat && bitsPerChannel == 16 {
            let buf = buffers[bufferStartIndex]
            guard let data = buf.mData else { return [] }
            let bufChannels = max(1, Int(buf.mNumberChannels))
            let totalSamples = Int(buf.mDataByteSize) / MemoryLayout<Int16>.size
            let frameCount = totalSamples / bufChannels
            guard frameCount > 0 else { return [] }
            let src = data.assumingMemoryBound(to: Int16.self)
            mono = [Float](repeating: 0, count: frameCount)
            let invScale = 1.0 / (32768.0 * Float(bufChannels))
            for i in 0..<frameCount {
                var sum: Float = 0
                let base = i * bufChannels
                for c in 0..<bufChannels {
                    sum += Float(src[base + c])
                }
                mono[i] = sum * invScale
            }
        } else {
            return []
        }

        return downsampleMono(mono, sourceRate: srcRate)
    }

    public static func floatToPCM16(_ value: Float) -> Int16 {
        let clamped = max(-1.0, min(1.0, value))
        return Int16((clamped * 32767.0).rounded())
    }
}
