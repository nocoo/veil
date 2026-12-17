import CoreAudio
import Foundation
import Testing
@testable import VeilCore

private final class FakeOutputMonitor: OutputDeviceMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private var current: OutputDeviceSnapshot
    private var onChange: (@Sendable (OutputDeviceSnapshot) -> Void)?

    init(initial: OutputDeviceSnapshot) {
        self.current = initial
    }

    func start(onChange: @escaping @Sendable (OutputDeviceSnapshot) -> Void) -> OutputDeviceSnapshot {
        lock.withLock {
            self.onChange = onChange
            return current
        }
    }

    func currentSnapshot() -> OutputDeviceSnapshot {
        lock.withLock { current }
    }

    func stop() {
        lock.withLock { onChange = nil }
    }

    func emit(_ next: OutputDeviceSnapshot) {
        let cb: (@Sendable (OutputDeviceSnapshot) -> Void)? = lock.withLock {
            current = next
            return onChange
        }
        cb?(next)
    }
}

private final class FakeAudioCapture: SystemAudioCapturing, @unchecked Sendable {
    private let lock = NSLock()
    private var _startCount = 0
    private var _stopCount = 0
    private var _failWith: SystemAudioCaptureError?
    private var handler: (@Sendable ([Int16]) -> Void)?

    var startCount: Int { lock.withLock { _startCount } }
    var stopCount: Int { lock.withLock { _stopCount } }

    func setFailWith(_ error: SystemAudioCaptureError?) {
        lock.withLock { _failWith = error }
    }

    func start(
        onPCM16: @escaping @Sendable ([Int16]) -> Void,
        onError: @escaping @Sendable (SystemAudioCaptureError) -> Void
    ) async throws {
        let err: SystemAudioCaptureError? = lock.withLock {
            _startCount += 1
            if let fail = _failWith {
                return fail
            }
            handler = onPCM16
            return nil
        }
        if let err {
            throw err
        }
    }

    func stop() async {
        lock.withLock {
            _stopCount += 1
            handler = nil
        }
    }

    func emitPCM(_ samples: [Int16]) {
        let cb = lock.withLock { handler }
        cb?(samples)
    }
}

private final class FakeSttSession: RealtimeSttSessionProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var _sentSamples = 0
    private var _commits = 0
    private var _closed = false

    var sentSamples: Int { lock.withLock { _sentSamples } }
    var commits: Int { lock.withLock { _commits } }
    var closed: Bool { lock.withLock { _closed } }

    func sendPCM16(_ samples: [Int16]) {
        lock.withLock { _sentSamples += samples.count }
    }

    func commit() {
        lock.withLock { _commits += 1 }
    }

    func close() {
        lock.withLock { _closed = true }
    }
}

private final class FakeSttClient: RealtimeSttClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var _connectCount = 0
    private var _lastSession: FakeSttSession?
    private var _eventHandler: (@Sendable (RealtimeSttEvent) -> Void)?

    var connectCount: Int { lock.withLock { _connectCount } }
    var lastSession: FakeSttSession? { lock.withLock { _lastSession } }

    func connect(
        config: ResolvedLarkyConfig,
        onEvent: @escaping @Sendable (RealtimeSttEvent) -> Void
    ) async throws -> RealtimeSttSessionProtocol {
        let session = FakeSttSession()
        lock.withLock {
            _connectCount += 1
            _lastSession = session
            _eventHandler = onEvent
        }
        return session
    }

    func probe(config: ResolvedLarkyConfig) async -> ConnectionProbeResult {
        ConnectionProbeResult(ok: true, latencyMs: 18, message: "ok")
    }

    func emitEvent(_ event: RealtimeSttEvent) {
        let cb = lock.withLock { _eventHandler }
        cb?(event)
    }
}

private final class InstantTranslator: TranslationClientProtocol, @unchecked Sendable {
    func translateStream(
        text: String,
        targetLanguage: TargetLanguage,
        recentContext: [String],
        config: TranslationConfig,
        onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let out = "译：\(text)"
        onPartial(out)
        return out
    }

    func probe(config: TranslationConfig) async -> ConnectionProbeResult {
        ConnectionProbeResult(ok: true, latencyMs: 5, message: "ok")
    }
}

@Suite("Settings Persistence & End-to-End Subtitle Engine")
struct SettingsAndEngineTests {
    @Test("VeilSettingsStore round-trips settings and clamps invalid style values")
    func settingsPersistence() {
        let suiteName = "ai.hexly.veil.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            let plistPath = (NSHomeDirectory() as NSString)
                .appendingPathComponent("Library/Preferences/\(suiteName).plist")
            try? FileManager.default.removeItem(atPath: plistPath)
        }

        let store = VeilSettingsStore(userDefaults: defaults)
        var settings = VeilSettings()
        settings.targetLanguage = .ja
        settings.translationModel = "group/custom"
        settings.style.translationFontSize = 999
        settings.style.bottomOffsetRatio = -5
        settings.style.applyPreset(.highContrastYellow)
        store.save(settings)

        let loaded = store.load()
        #expect(loaded.targetLanguage == .ja)
        #expect(loaded.translationModel == "group/custom")
        #expect(loaded.style.translationColor == .warmYellow)
        #expect(loaded.style.bottomOffsetRatio == 0.0)
    }

    @MainActor
    @Test("SubtitleEngine gates STT on audio playback, streams translation, and honors Snooze")
    func engineEndToEndPipeline() async throws {
        let suiteName = "ai.hexly.veil.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            let plistPath = (NSHomeDirectory() as NSString)
                .appendingPathComponent("Library/Preferences/\(suiteName).plist")
            try? FileManager.default.removeItem(atPath: plistPath)
        }

        let initialDevice = OutputDeviceSnapshot(
            deviceID: 1,
            deviceUID: "BuiltInSpeaker",
            deviceName: "MacBook Pro Speakers",
            isRunning: false,
            nominalSampleRate: 48_000
        )
        let monitor = FakeOutputMonitor(initial: initialDevice)
        let capture = FakeAudioCapture()
        let sttClient = FakeSttClient()
        let translator = InstantTranslator()

        let clock = EngineTestClock(now: Date(timeIntervalSince1970: 2_000_000))
        let resolvedLarky = ResolvedLarkyConfig(
            baseUrl: "https://gw.example.com/mai",
            apiKey: "lky_test",
            streamingModel: "",
            baseUrlSource: .custom,
            apiKeySource: .custom
        )

        var settings = VeilSettings()
        settings.style.fadeOutDelaySeconds = 5.0
        let store = VeilSettingsStore(userDefaults: defaults)
        store.save(settings)

        let engine = SubtitleEngine(
            settings: settings,
            outputMonitor: monitor,
            audioCapture: capture,
            sttClient: sttClient,
            translationClient: translator,
            larkyResolver: { _ in resolvedLarky },
            nowProvider: { clock.now }
        )
        let vm = VeilViewModel(store: store, engine: engine)
        vm.start()
        defer { vm.stop() }

        // 1. Hardware idle -> zero capture, zero STT connection
        #expect(vm.phase == .idle)
        #expect(capture.startCount == 0)
        #expect(sttClient.connectCount == 0)

        // 2. Output starts playing -> capture starts, waits for voice
        monitor.emit(OutputDeviceSnapshot(
            deviceID: 1,
            deviceUID: "BuiltInSpeaker",
            deviceName: "MacBook Pro Speakers",
            isRunning: true,
            nominalSampleRate: 48_000
        ))
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(capture.startCount == 1)
        #expect(vm.phase == .listening)
        #expect(sttClient.connectCount == 0)

        // 3. Voiced audio arrives -> connects MAI and sends PCM
        capture.emitPCM([Int16](repeating: 1500, count: 1600))
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(sttClient.connectCount == 1)
        #expect(vm.phase == .streaming)
        #expect((sttClient.lastSession?.sentSamples ?? 0) >= 1600)

        // 4. Streaming transcript -> interim then final + Magpie translation
        sttClient.emitEvent(.intermediate("Hello from"))
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(vm.shouldShowOverlay)
        #expect(vm.displayEntries.last?.sourceText == "Hello from")

        sttClient.emitEvent(.delta("Hello from the speaker."))
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(vm.finalEntries.count == 1)
        #expect(vm.finalEntries[0].translatedText == "译：Hello from the speaker.")

        // 5. Fade out after inactivity
        clock.advance(by: 6.0)
        engine.handleTickForTesting()
        #expect(!vm.shouldShowOverlay)

        // 6. Snooze tears down capture & STT and hides subtitles
        vm.snooze(for: .fiveMinutes)
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(vm.snoozeState.isSnoozed)
        #expect(capture.stopCount >= 1)
        #expect(sttClient.lastSession?.closed == true)
        #expect(!vm.shouldShowOverlay)

        // 7. Layout editing shows preview entries even while snoozed
        vm.toggleLayoutEditing()
        #expect(vm.shouldShowOverlay)
        #expect(!vm.displayEntries.isEmpty)
        vm.finishLayoutEditing()
        #expect(!vm.shouldShowOverlay)

        // 8. Snooze expiration automatically resumes capture
        clock.advance(by: 5 * 60 + 2)
        engine.handleTickForTesting()
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(!vm.snoozeState.isSnoozed)
        #expect(capture.startCount == 2)
    }

    @MainActor
    @Test("SubtitleEngine reports permissionRequired only on real ScreenCaptureKit denial and recovers on retry")
    func permissionDenialAndRetry() async throws {
        let suiteName = "ai.hexly.veil.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            let plistPath = (NSHomeDirectory() as NSString)
                .appendingPathComponent("Library/Preferences/\(suiteName).plist")
            try? FileManager.default.removeItem(atPath: plistPath)
        }

        let monitor = FakeOutputMonitor(initial: OutputDeviceSnapshot(
            deviceID: 1,
            deviceUID: "Speaker",
            deviceName: "Speaker",
            isRunning: true,
            nominalSampleRate: 48_000
        ))
        let capture = FakeAudioCapture()
        capture.setFailWith(.permissionDenied)
        let store = VeilSettingsStore(userDefaults: defaults)
        let engine = SubtitleEngine(
            settings: VeilSettings(),
            outputMonitor: monitor,
            audioCapture: capture,
            sttClient: FakeSttClient(),
            translationClient: InstantTranslator()
        )
        let vm = VeilViewModel(store: store, engine: engine)
        vm.start()
        defer { vm.stop() }

        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(vm.phase == .permissionRequired)

        // Grant permission and retry -> transitions cleanly to listening
        capture.setFailWith(nil)
        vm.retryPermissionCheck()
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(vm.phase == .listening)
    }

    @MainActor
    @Test("VeilViewModel renderedCaption keeps prior translation stable while next sentence is translating")
    func stableCaptionSlotDoesNotFlashUntranslatedEnglish() async throws {
        let suiteName = "ai.hexly.veil.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            let plistPath = (NSHomeDirectory() as NSString)
                .appendingPathComponent("Library/Preferences/\(suiteName).plist")
            try? FileManager.default.removeItem(atPath: plistPath)
        }

        let monitor = FakeOutputMonitor(initial: OutputDeviceSnapshot(
            deviceID: 1,
            deviceUID: "Speaker",
            deviceName: "Speaker",
            isRunning: true,
            nominalSampleRate: 48_000
        ))
        let capture = FakeAudioCapture()
        let sttClient = FakeSttClient()
        let translator = ControlledTranslator()
        let resolvedLarky = ResolvedLarkyConfig(
            baseUrl: "https://gw.example.com/mai",
            apiKey: "lky_test",
            streamingModel: "",
            baseUrlSource: .custom,
            apiKeySource: .custom
        )

        var settings = VeilSettings()
        settings.style.maxVisibleLines = 1
        settings.style.displayMode = .bilingual
        let store = VeilSettingsStore(userDefaults: defaults)
        store.save(settings)

        let engine = SubtitleEngine(
            settings: settings,
            outputMonitor: monitor,
            audioCapture: capture,
            sttClient: sttClient,
            translationClient: translator,
            larkyResolver: { _ in resolvedLarky }
        )
        let vm = VeilViewModel(store: store, engine: engine)
        vm.start()
        defer { vm.stop() }

        try await Task.sleep(nanoseconds: 40_000_000)
        capture.emitPCM([Int16](repeating: 1500, count: 1600))
        try await Task.sleep(nanoseconds: 50_000_000)

        // Sentence 1 completes translation
        translator.setDelay(nanoseconds: 5_000_000)
        sttClient.emitEvent(.delta("First spoken sentence arrives now."))
        try await Task.sleep(nanoseconds: 60_000_000)
        #expect(vm.renderedCaption.primaryLines == ["译：First spoken sentence arrives now."])

        // Sentence 2 graduates while translation is still pending, plus live draft for sentence 3
        translator.setDelay(nanoseconds: 250_000_000)
        sttClient.emitEvent(.delta("Second spoken sentence is translating."))
        sttClient.emitEvent(.intermediate("Third phrase starting"))
        try await Task.sleep(nanoseconds: 40_000_000)

        // Primary translation slot stays rock-solid on sentence 1 (no English flash!) while source shows draft
        #expect(vm.renderedCaption.primaryLines == ["译：First spoken sentence arrives now."])
        #expect(vm.renderedCaption.liveSourceLine == "Third phrase starting")
        #expect(vm.renderedCaption.liveSourceIsDraft == true)
    }
}

private final class ControlledTranslator: TranslationClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var delayNs: UInt64 = 5_000_000

    func setDelay(nanoseconds: UInt64) {
        lock.withLock { delayNs = nanoseconds }
    }

    func translateStream(
        text: String,
        targetLanguage: TargetLanguage,
        recentContext: [String],
        config: TranslationConfig,
        onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let wait = lock.withLock { delayNs }
        try await Task.sleep(nanoseconds: wait)
        let out = "译：\(text)"
        onPartial(out)
        return out
    }

    func probe(config: TranslationConfig) async -> ConnectionProbeResult {
        ConnectionProbeResult(ok: true, latencyMs: 5, message: "ok")
    }
}

private final class EngineTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date
    init(now: Date) { self._now = now }
    var now: Date { lock.withLock { _now } }
    func advance(by seconds: TimeInterval) { lock.withLock { _now = _now.addingTimeInterval(seconds) } }
}
