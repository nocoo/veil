import CoreAudio
import Foundation

public struct SubtitleEngineSnapshot: Equatable, Sendable {
    public let phase: PipelinePhase
    public let deviceName: String
    public let snoozeState: SnoozeState
    public let snoozeRemainingLabel: String?
    public let finalEntries: [SubtitleEntry]
    public let activeInterim: SubtitleEntry?
    public let isFadedOut: Bool
    public let lastError: String?

    public init(
        phase: PipelinePhase = .idle,
        deviceName: String = "",
        snoozeState: SnoozeState = .active,
        snoozeRemainingLabel: String? = nil,
        finalEntries: [SubtitleEntry] = [],
        activeInterim: SubtitleEntry? = nil,
        isFadedOut: Bool = true,
        lastError: String? = nil
    ) {
        self.phase = phase
        self.deviceName = deviceName
        self.snoozeState = snoozeState
        self.snoozeRemainingLabel = snoozeRemainingLabel
        self.finalEntries = finalEntries
        self.activeInterim = activeInterim
        self.isFadedOut = isFadedOut
        self.lastError = lastError
    }
}

@MainActor
public final class SubtitleEngine {
    public typealias SnapshotHandler = @MainActor (SubtitleEngineSnapshot) -> Void

    private let outputMonitor: OutputDeviceMonitoring
    private let audioCapture: SystemAudioCapturing
    private let sttClient: RealtimeSttClientProtocol
    private let translationClient: TranslationClientProtocol
    private let translationQueue: TranslationQueue
    private let larkyResolver: (VeilSettings) -> ResolvedLarkyConfig
    private let snoozeController: SnoozeController
    private let activityGate: AudioActivityGate
    private let segmenter: SubtitleSegmenter
    private let nowProvider: @Sendable () -> Date

    private var settings: VeilSettings
    private var onSnapshot: SnapshotHandler?

    private var isStarted = false
    private var currentDevice: OutputDeviceSnapshot?
    private var capturedDeviceUID: String?
    private var capturedSampleRate: Double = 0
    private var isCapturing = false

    private var sttSession: RealtimeSttSessionProtocol?
    private var isConnectingStt = false
    private var connectTask: Task<Void, Never>?
    private var pendingPreConnectPCM: [[Int16]] = []
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    private var idleCloseTask: Task<Void, Never>?
    private var idleProbeTask: Task<Void, Never>?
    private var rebindTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?

    private var phase: PipelinePhase = .idle
    private var finalEntries: [SubtitleEntry] = []
    private var activeInterim: SubtitleEntry?
    private var lastSubtitleActivityAt: Date?
    private var isFadedOut = true
    private var lastError: String?

    public init(
        settings: VeilSettings,
        outputMonitor: OutputDeviceMonitoring = DefaultOutputMonitor(),
        audioCapture: SystemAudioCapturing = ProcessTapAudioCapture(),
        sttClient: RealtimeSttClientProtocol = LarkyMaiRealtimeClient(),
        translationClient: TranslationClientProtocol = MagpieTranslationClient(),
        larkyResolver: @escaping (VeilSettings) -> ResolvedLarkyConfig = { LarkyConfigResolver.resolve(settings: $0) },
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.settings = settings
        self.outputMonitor = outputMonitor
        self.audioCapture = audioCapture
        self.sttClient = sttClient
        self.translationClient = translationClient
        self.translationQueue = TranslationQueue(client: translationClient, maxConcurrency: 3)
        self.larkyResolver = larkyResolver
        self.snoozeController = SnoozeController(nowProvider: nowProvider)
        self.activityGate = AudioActivityGate(idleDisconnectSeconds: settings.idleDisconnectSeconds)
        self.segmenter = SubtitleSegmenter()
        self.nowProvider = nowProvider
    }

    public func start(onSnapshot: @escaping SnapshotHandler) {
        guard !isStarted else { return }
        isStarted = true
        self.onSnapshot = onSnapshot

        let initial = outputMonitor.start { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.handleOutputDeviceChanged(snapshot)
            }
        }
        currentDevice = initial
        startTickLoop()
        reconcileAudioPipeline(forceRebind: false)
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        tickTask?.cancel()
        tickTask = nil
        rebindTask?.cancel()
        rebindTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        idleCloseTask?.cancel()
        idleCloseTask = nil
        idleProbeTask?.cancel()
        idleProbeTask = nil
        outputMonitor.stop()
        teardownCaptureAndStt(clearSubtitles: false)
        onSnapshot = nil
    }

    public func updateSettings(_ next: VeilSettings) {
        let prev = settings
        settings = next
        activityGate.updateIdleDisconnect(seconds: next.idleDisconnectSeconds)

        let larkyChanged = prev.larkyBaseUrl != next.larkyBaseUrl
            || prev.larkyApiKey != next.larkyApiKey
            || prev.maiStreamingModel != next.maiStreamingModel
        let translationTargetChanged = prev.targetLanguage != next.targetLanguage
            || prev.skipSameLanguage != next.skipSameLanguage

        if translationTargetChanged {
            Task { await translationQueue.cancelAll() }
        }

        if larkyChanged {
            closeSttSession()
        }

        if prev.isEnabled != next.isEnabled {
            if !next.isEnabled {
                teardownCaptureAndStt(clearSubtitles: true)
                phase = .disabled
                emitSnapshot()
                return
            }
        }

        reconcileAudioPipeline(forceRebind: false)
        emitSnapshot()
    }

    public func snooze(for duration: SnoozeDuration) {
        _ = snoozeController.snooze(for: duration)
        teardownCaptureAndStt(clearSubtitles: true)
        phase = .snoozed(until: snoozeUntilDate())
        emitSnapshot()
    }

    public func resumeFromSnooze() {
        _ = snoozeController.resume()
        lastError = nil
        reconcileAudioPipeline(forceRebind: false)
        emitSnapshot()
    }

    public func clearSubtitles() {
        finalEntries.removeAll()
        activeInterim = nil
        isFadedOut = true
        segmenter.reset()
        emitSnapshot()
    }

    public func probeLarky() async -> ConnectionProbeResult {
        let resolved = larkyResolver(settings)
        return await sttClient.probe(config: resolved)
    }

    public func probeMagpie() async -> ConnectionProbeResult {
        let cfg = TranslationConfig(settings: settings)
        return await translationClient.probe(config: cfg)
    }

    public func resolvedLarkyConfig() -> ResolvedLarkyConfig {
        larkyResolver(settings)
    }

    public func handleTickForTesting() {
        handleTick()
    }

    public func injectAudioForTesting(_ samples: [Int16]) {
        handlePCMFrame(samples)
    }

    private func startTickLoop() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                self?.handleTick()
            }
        }
    }

    private func handleTick() {
        var needsEmit = false

        if snoozeController.refresh() {
            lastError = nil
            reconcileAudioPipeline(forceRebind: false)
            needsEmit = true
        } else if snoozeController.state.isSnoozed {
            phase = .snoozed(until: snoozeUntilDate())
            needsEmit = true
        }

        let fadeDelay = settings.style.fadeOutDelaySeconds
        if fadeDelay > 0, !isFadedOut, let lastAt = lastSubtitleActivityAt {
            if nowProvider().timeIntervalSince(lastAt) >= fadeDelay {
                isFadedOut = true
                needsEmit = true
            }
        }

        if needsEmit {
            emitSnapshot()
        }
    }

    private func handleOutputDeviceChanged(_ snapshot: OutputDeviceSnapshot) {
        let prev = currentDevice
        currentDevice = snapshot
        let routeChanged = prev?.deviceUID != snapshot.deviceUID
            || abs((prev?.nominalSampleRate ?? 0) - snapshot.nominalSampleRate) > 1.0

        if routeChanged && isCapturing && snapshot.isRunning {
            rebindTask?.cancel()
            rebindTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.reconcileAudioPipeline(forceRebind: true)
            }
            emitSnapshot()
            return
        }

        reconcileAudioPipeline(forceRebind: false)
    }

    private func reconcileAudioPipeline(forceRebind: Bool) {
        guard settings.isEnabled else {
            teardownCaptureAndStt(clearSubtitles: true)
            phase = .disabled
            emitSnapshot()
            return
        }

        if snoozeController.state.isSnoozed {
            teardownCaptureAndStt(clearSubtitles: true)
            phase = .snoozed(until: snoozeUntilDate())
            emitSnapshot()
            return
        }

        guard let device = currentDevice, device.isRunning, !device.deviceUID.isEmpty else {
            stopAudioCapture()
            scheduleGracefulSttClose()
            if phase != .permissionRequired {
                phase = .idle
            }
            emitSnapshot()
            return
        }

        idleCloseTask?.cancel()
        idleCloseTask = nil

        let needsStart = !isCapturing
            || forceRebind
            || capturedDeviceUID != device.deviceUID
            || abs(capturedSampleRate - device.nominalSampleRate) > 1.0

        if needsStart {
            stopAudioCapture()
            activityGate.reset(preservePermissionKnowledge: true)
            do {
                try audioCapture.start(outputDeviceUID: device.deviceUID) { [weak self] pcm16 in
                    Task { @MainActor [weak self] in
                        self?.handlePCMFrame(pcm16)
                    }
                }
                isCapturing = true
                capturedDeviceUID = device.deviceUID
                capturedSampleRate = device.nominalSampleRate
                lastError = nil
                if sttSession == nil && !isConnectingStt {
                    phase = .listening
                }
            } catch {
                isCapturing = false
                lastError = error.localizedDescription
                phase = .error(error.localizedDescription)
            }
        }
        emitSnapshot()
    }

    private func handlePCMFrame(_ samples: [Int16]) {
        guard settings.isEnabled, !snoozeController.state.isSnoozed else { return }
        let actions = activityGate.push(samples)

        for action in actions {
            switch action {
            case .audioDetected:
                if phase == .permissionRequired {
                    phase = sttSession != nil ? .streaming : .listening
                    emitSnapshot()
                }

            case .possiblePermissionDenied:
                if outputMonitor.currentSnapshot().hasOtherActiveOutputProcesses {
                    phase = .permissionRequired
                    emitSnapshot()
                }

            case .activate(let preRoll):
                if phase == .permissionRequired {
                    phase = .listening
                }
                if sttSession != nil {
                    sttSession?.sendPCM16(preRoll)
                } else {
                    appendPendingPCM(preRoll)
                    ensureSttConnected()
                }

            case .forward(let chunk):
                if let session = sttSession {
                    session.sendPCM16(chunk)
                } else if isConnectingStt {
                    appendPendingPCM(chunk)
                } else {
                    appendPendingPCM(chunk)
                    ensureSttConnected()
                }

            case .commitPause:
                sttSession?.commit()
                let events = segmenter.onPauseCommit()
                applySegmenterEvents(events)

            case .idleDisconnect:
                sttSession?.commit()
                let events = segmenter.onPauseCommit()
                applySegmenterEvents(events)
                closeSttSession()
                probePlaybackAfterIdleDisconnect()
            }
        }
    }

    private func ensureSttConnected() {
        guard sttSession == nil, !isConnectingStt else { return }
        let resolved = larkyResolver(settings)
        guard resolved.isConfigured else {
            let msg = "未配置 Larky Gateway 或 API Key"
            lastError = msg
            phase = .error(msg)
            emitSnapshot()
            return
        }

        isConnectingStt = true
        phase = .connecting
        lastError = nil
        emitSnapshot()

        connectTask?.cancel()
        connectTask = Task { [weak self, sttClient] in
            do {
                let session = try await sttClient.connect(config: resolved) { [weak self] event in
                    Task { @MainActor [weak self] in
                        self?.handleSttEvent(event)
                    }
                }
                guard !Task.isCancelled, let self else {
                    session.close()
                    return
                }
                self.isConnectingStt = false
                self.reconnectAttempt = 0
                self.sttSession = session
                self.phase = .streaming
                let buffered = self.pendingPreConnectPCM
                self.pendingPreConnectPCM.removeAll(keepingCapacity: true)
                for chunk in buffered {
                    session.sendPCM16(chunk)
                }
                self.emitSnapshot()
            } catch is CancellationError {
                self?.isConnectingStt = false
            } catch {
                guard let self else { return }
                self.isConnectingStt = false
                self.pendingPreConnectPCM.removeAll(keepingCapacity: true)
                self.lastError = error.localizedDescription
                self.phase = .error(error.localizedDescription)
                self.emitSnapshot()
                self.scheduleReconnectIfNeeded()
            }
        }
    }

    private func handleSttEvent(_ event: RealtimeSttEvent) {
        switch event {
        case .connected:
            phase = .streaming
            lastError = nil
            emitSnapshot()

        case .delta(let chunk):
            let events = segmenter.onDelta(chunk)
            applySegmenterEvents(events)

        case .intermediate(let text):
            let events = segmenter.onIntermediate(text)
            applySegmenterEvents(events)

        case .completed(let transcript):
            let events = segmenter.onServerCompleted(transcript)
            applySegmenterEvents(events)

        case .error(let message):
            lastError = message
            phase = .error(message)
            emitSnapshot()

        case .disconnected(_, let reason, let intentional):
            sttSession = nil
            isConnectingStt = false
            if !intentional {
                let flushed = segmenter.onPauseCommit()
                applySegmenterEvents(flushed)
                if !reason.isEmpty {
                    lastError = reason
                }
                scheduleReconnectIfNeeded()
            } else if isCapturing && settings.isEnabled && !snoozeController.state.isSnoozed {
                phase = .listening
                emitSnapshot()
            }
        }
    }

    private func applySegmenterEvents(_ events: [SegmenterEvent]) {
        guard !events.isEmpty else { return }
        let now = nowProvider()

        for event in events {
            switch event {
            case .interim(let fullText, _, _):
                let id = activeInterim?.id ?? UUID()
                activeInterim = SubtitleEntry(
                    id: id,
                    sourceText: fullText,
                    translatedText: nil,
                    isFinal: false,
                    isTranslating: false,
                    skippedTranslation: false,
                    updatedAt: now
                )
                lastSubtitleActivityAt = now
                isFadedOut = false

            case .final(let text):
                let wantsTranslation = settings.style.displayMode != .sourceOnly
                    && LanguageFilter.shouldTranslate(
                        text: text,
                        targetLanguage: settings.targetLanguage,
                        skipSameLanguage: settings.skipSameLanguage
                    )
                let entry = SubtitleEntry(
                    id: UUID(),
                    sourceText: text,
                    translatedText: nil,
                    isFinal: true,
                    isTranslating: wantsTranslation,
                    skippedTranslation: !wantsTranslation,
                    updatedAt: now
                )
                let recentContext = finalEntries.suffix(2).map(\.sourceText)
                finalEntries.append(entry)
                if finalEntries.count > 8 {
                    finalEntries.removeFirst(finalEntries.count - 8)
                }
                activeInterim = nil
                lastSubtitleActivityAt = now
                isFadedOut = false

                if wantsTranslation {
                    let entryID = entry.id
                    let targetLang = settings.targetLanguage
                    let config = TranslationConfig(settings: settings)
                    let callbacks = TranslationJobCallbacks(
                        onPartial: { [weak self] id, partial in
                            Task { @MainActor [weak self] in
                                self?.updateTranslation(entryID: id, text: partial, isFinished: false)
                            }
                        },
                        onComplete: { [weak self] id, translated in
                            Task { @MainActor [weak self] in
                                self?.updateTranslation(entryID: id, text: translated, isFinished: true)
                            }
                        },
                        onError: { [weak self] id, errorMsg in
                            Task { @MainActor [weak self] in
                                self?.handleTranslationError(entryID: id, message: errorMsg)
                            }
                        }
                    )
                    Task {
                        await translationQueue.enqueue(
                            entryID: entryID,
                            sourceText: text,
                            targetLanguage: targetLang,
                            recentContext: recentContext,
                            config: config,
                            callbacks: callbacks
                        )
                    }
                }
            }
        }
        emitSnapshot()
    }

    private func updateTranslation(entryID: UUID, text: String, isFinished: Bool) {
        guard let idx = finalEntries.firstIndex(where: { $0.id == entryID }) else { return }
        finalEntries[idx].translatedText = text
        finalEntries[idx].isTranslating = !isFinished
        finalEntries[idx].updatedAt = nowProvider()
        lastSubtitleActivityAt = finalEntries[idx].updatedAt
        isFadedOut = false
        emitSnapshot()
    }

    private func handleTranslationError(entryID: UUID, message: String) {
        if let idx = finalEntries.firstIndex(where: { $0.id == entryID }) {
            finalEntries[idx].isTranslating = false
        }
        lastError = message
        emitSnapshot()
    }

    private func probePlaybackAfterIdleDisconnect() {
        // Stopping our private aggregate device lets Core Audio drop IsRunningSomewhere back to 0
        // if no other app is actively outputting audio.
        stopAudioCapture()
        phase = .idle
        emitSnapshot()

        idleProbeTask?.cancel()
        idleProbeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            guard self.settings.isEnabled, !self.snoozeController.state.isSnoozed else { return }
            let fresh = self.outputMonitor.currentSnapshot()
            self.currentDevice = fresh
            if fresh.isRunning {
                self.reconcileAudioPipeline(forceRebind: false)
            } else {
                self.phase = .idle
                self.emitSnapshot()
            }
        }
    }

    private func scheduleGracefulSttClose() {
        guard sttSession != nil || isConnectingStt else { return }
        sttSession?.commit()
        idleCloseTask?.cancel()
        idleCloseTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self else { return }
            let flushed = self.segmenter.onPauseCommit()
            self.applySegmenterEvents(flushed)
            self.closeSttSession()
            if self.currentDevice?.isRunning != true {
                self.phase = .idle
                self.emitSnapshot()
            }
        }
    }

    private func scheduleReconnectIfNeeded() {
        guard settings.isEnabled,
              !snoozeController.state.isSnoozed,
              currentDevice?.isRunning == true,
              isCapturing else {
            return
        }
        reconnectTask?.cancel()
        reconnectAttempt += 1
        let delay = min(15.0, pow(2.0, Double(min(4, reconnectAttempt - 1))))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.ensureSttConnected()
        }
    }

    private func appendPendingPCM(_ samples: [Int16]) {
        pendingPreConnectPCM.append(samples)
        if pendingPreConnectPCM.count > 48 {
            pendingPreConnectPCM.removeFirst(pendingPreConnectPCM.count - 48)
        }
    }

    private func stopAudioCapture() {
        rebindTask?.cancel()
        rebindTask = nil
        if isCapturing {
            audioCapture.stop()
            isCapturing = false
            capturedDeviceUID = nil
            capturedSampleRate = 0
        }
    }

    private func closeSttSession() {
        connectTask?.cancel()
        connectTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        isConnectingStt = false
        pendingPreConnectPCM.removeAll(keepingCapacity: true)
        sttSession?.close()
        sttSession = nil
    }

    private func teardownCaptureAndStt(clearSubtitles: Bool) {
        idleCloseTask?.cancel()
        idleCloseTask = nil
        idleProbeTask?.cancel()
        idleProbeTask = nil
        stopAudioCapture()
        closeSttSession()
        activityGate.reset(preservePermissionKnowledge: true)
        Task { await translationQueue.cancelAll() }
        if clearSubtitles {
            finalEntries.removeAll()
            activeInterim = nil
            isFadedOut = true
            segmenter.reset()
        }
    }

    private func snoozeUntilDate() -> Date? {
        if case .snoozed(let until) = snoozeController.state {
            return until
        }
        return nil
    }

    private func emitSnapshot() {
        let snapshot = SubtitleEngineSnapshot(
            phase: phase,
            deviceName: currentDevice?.deviceName ?? "",
            snoozeState: snoozeController.state,
            snoozeRemainingLabel: snoozeController.remainingCompactLabel(),
            finalEntries: finalEntries,
            activeInterim: activeInterim,
            isFadedOut: isFadedOut,
            lastError: lastError
        )
        onSnapshot?(snapshot)
    }
}
