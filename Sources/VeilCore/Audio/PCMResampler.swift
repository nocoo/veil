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

    public func process(audioBufferList: UnsafePointer<AudioBufferList>, format: AudioStreamBasicDescription) -> [Int16] {
        let srcRate = format.mSampleRate > 0 ? format.mSampleRate : 48_000.0
        let channels = max(1, Int(format.mChannelsPerFrame))
        let isFloat = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let bitsPerChannel = Int(format.mBitsPerChannel)

        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBufferList))
        guard !buffers.isEmpty else { return [] }

        var mono = [Float]()
        if isFloat && bitsPerChannel == 32 {
            if isNonInterleaved {
                guard let firstData = buffers[0].mData else { return [] }
                let frameCount = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
                guard frameCount > 0 else { return [] }
                mono = [Float](repeating: 0, count: frameCount)
                let bufCount = buffers.count
                let invCount = 1.0 / Float(max(1, bufCount))
                if bufCount == 1 {
                    let src = firstData.assumingMemoryBound(to: Float.self)
                    for i in 0..<frameCount {
                        mono[i] = src[i]
                    }
                } else {
                    for ch in 0..<bufCount {
                        guard let chData = buffers[ch].mData else { continue }
                        let src = chData.assumingMemoryBound(to: Float.self)
                        let chFrames = min(frameCount, Int(buffers[ch].mDataByteSize) / MemoryLayout<Float>.size)
                        for i in 0..<chFrames {
                            mono[i] += src[i] * invCount
                        }
                    }
                }
            } else {
                guard let data = buffers[0].mData else { return [] }
                let totalFloats = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
                let frameCount = totalFloats / channels
                guard frameCount > 0 else { return [] }
                let src = data.assumingMemoryBound(to: Float.self)
                mono = [Float](repeating: 0, count: frameCount)
                if channels == 1 {
                    for i in 0..<frameCount {
                        mono[i] = src[i]
                    }
                } else {
                    let invCh = 1.0 / Float(channels)
                    for i in 0..<frameCount {
                        var sum: Float = 0
                        let base = i * channels
                        for c in 0..<channels {
                            sum += src[base + c]
                        }
                        mono[i] = sum * invCh
                    }
                }
            }
        } else if !isFloat && bitsPerChannel == 16 {
            guard let data = buffers[0].mData else { return [] }
            let totalSamples = Int(buffers[0].mDataByteSize) / MemoryLayout<Int16>.size
            let frameCount = totalSamples / channels
            guard frameCount > 0 else { return [] }
            let src = data.assumingMemoryBound(to: Int16.self)
            mono = [Float](repeating: 0, count: frameCount)
            let invScale = 1.0 / (32768.0 * Float(channels))
            for i in 0..<frameCount {
                var sum: Float = 0
                let base = i * channels
                for c in 0..<channels {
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
