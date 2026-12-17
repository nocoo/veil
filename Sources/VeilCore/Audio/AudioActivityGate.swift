import Foundation

public enum AudioGateAction: Equatable, Sendable {
    case audioDetected
    case activate(preRoll: [Int16])
    case forward([Int16])
    case commitPause
    case idleDisconnect
    case possiblePermissionDenied
}

public final class AudioActivityGate: @unchecked Sendable {
    public let sampleRate: Int
    public let voiceAmplitudeThreshold: Int16
    public let preRollMaxSamples: Int
    public let pauseCommitSamples: Int
    public var idleDisconnectSamples: Int
    public let zeroCheckThresholdSamples: Int

    private var preRollBuffer: [Int16] = []
    private var isStreaming = false
    private var silentSamples = 0
    private var hasSentPauseCommit = false
    private var consecutiveZeroSamples = 0
    private var hasEverSeenNonZero = false
    private var permissionWarningEmitted = false

    public init(
        sampleRate: Int = 16_000,
        voiceAmplitudeThreshold: Int16 = 320,
        preRollMs: Int = 400,
        pauseCommitMs: Int = 650,
        idleDisconnectSeconds: Double = 20.0,
        zeroCheckSeconds: Double = 5.0
    ) {
        self.sampleRate = sampleRate
        self.voiceAmplitudeThreshold = voiceAmplitudeThreshold
        self.preRollMaxSamples = (sampleRate * preRollMs) / 1000
        self.pauseCommitSamples = (sampleRate * pauseCommitMs) / 1000
        self.idleDisconnectSamples = Int(Double(sampleRate) * max(5.0, idleDisconnectSeconds))
        self.zeroCheckThresholdSamples = Int(Double(sampleRate) * max(1.0, zeroCheckSeconds))
    }

    public func updateIdleDisconnect(seconds: Double) {
        idleDisconnectSamples = Int(Double(sampleRate) * max(5.0, seconds))
    }

    public func reset(preservePermissionKnowledge: Bool = true) {
        preRollBuffer.removeAll(keepingCapacity: true)
        isStreaming = false
        silentSamples = 0
        hasSentPauseCommit = false
        consecutiveZeroSamples = 0
        if !preservePermissionKnowledge {
            hasEverSeenNonZero = false
            permissionWarningEmitted = false
        }
    }

    public func push(_ samples: [Int16]) -> [AudioGateAction] {
        guard !samples.isEmpty else { return [] }

        var peak: Int32 = 0
        for sample in samples {
            let amp = abs(Int32(sample))
            if amp > peak { peak = amp }
        }

        var actions: [AudioGateAction] = []

        if peak > 0 {
            let clearedWarning = permissionWarningEmitted
            hasEverSeenNonZero = true
            consecutiveZeroSamples = 0
            permissionWarningEmitted = false
            if clearedWarning {
                actions.append(.audioDetected)
            }
        } else if !hasEverSeenNonZero {
            consecutiveZeroSamples += samples.count
            if consecutiveZeroSamples >= zeroCheckThresholdSamples && !permissionWarningEmitted {
                permissionWarningEmitted = true
                return [.possiblePermissionDenied]
            }
        }

        let isVoiced = peak >= Int32(voiceAmplitudeThreshold)

        if !isStreaming {
            appendPreRoll(samples)
            if isVoiced {
                isStreaming = true
                silentSamples = 0
                hasSentPauseCommit = false
                let preRoll = preRollBuffer
                preRollBuffer.removeAll(keepingCapacity: true)
                actions.append(.activate(preRoll: preRoll))
            }
            return actions
        }

        actions.append(.forward(samples))

        if isVoiced {
            silentSamples = 0
            hasSentPauseCommit = false
        } else {
            silentSamples += samples.count
            if !hasSentPauseCommit && silentSamples >= pauseCommitSamples {
                hasSentPauseCommit = true
                actions.append(.commitPause)
            }
            if silentSamples >= idleDisconnectSamples {
                isStreaming = false
                silentSamples = 0
                hasSentPauseCommit = false
                preRollBuffer.removeAll(keepingCapacity: true)
                actions.append(.idleDisconnect)
            }
        }

        return actions
    }

    private func appendPreRoll(_ samples: [Int16]) {
        preRollBuffer.append(contentsOf: samples)
        if preRollBuffer.count > preRollMaxSamples {
            preRollBuffer.removeFirst(preRollBuffer.count - preRollMaxSamples)
        }
    }
}
