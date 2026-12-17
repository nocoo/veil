import Foundation
import Testing
@testable import VeilCore

private final class MockTranslationClient: TranslationClientProtocol, @unchecked Sendable {
    var delayNs: UInt64 = 10_000_000
    var chunks: [String] = ["你好", "世界"]
    var shouldFail = false

    func translateStream(
        text: String,
        targetLanguage: TargetLanguage,
        recentContext: [String],
        config: TranslationConfig,
        onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        if shouldFail {
            throw MagpieTranslationError.inlineError("upstream down")
        }
        var acc = ""
        for chunk in chunks {
            try await Task.sleep(nanoseconds: delayNs)
            try Task.checkCancellation()
            acc += chunk
            onPartial(acc)
        }
        return acc
    }

    func probe(config: TranslationConfig) async -> ConnectionProbeResult {
        ConnectionProbeResult(ok: true, latencyMs: 12, message: "ok")
    }
}

@Suite("Language Filter, Magpie SSE, Translation Queue & Snooze")
struct TranslationAndSnoozeTests {
    @Test("LanguageFilter skips same-language utterances when enabled")
    func languageFilterRules() {
        #expect(!LanguageFilter.shouldTranslate(text: "今天天气真不错", targetLanguage: .zh, skipSameLanguage: true))
        #expect(!LanguageFilter.shouldTranslate(text: "我们把 SQLite 配好", targetLanguage: .zh, skipSameLanguage: true))
        #expect(LanguageFilter.shouldTranslate(text: "We should align on the new streaming subtitle pipeline", targetLanguage: .zh, skipSameLanguage: true))
        #expect(LanguageFilter.shouldTranslate(text: "今天天气真不错", targetLanguage: .zh, skipSameLanguage: false))
        #expect(!LanguageFilter.shouldTranslate(text: "Pure English sentence", targetLanguage: .en, skipSameLanguage: true))
        #expect(!LanguageFilter.shouldTranslate(text: "こんにちは世界", targetLanguage: .ja, skipSameLanguage: true))
    }

    @Test("MagpieSSEParser parses deltas, done, inline error, and builds request body")
    func sseParser() throws {
        #expect(
            MagpieSSEParser.parseLine("data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}")
                == .delta("你好")
        )
        #expect(MagpieSSEParser.parseLine("data: [DONE]") == .done)
        #expect(
            MagpieSSEParser.parseLine("data: {\"error\":{\"message\":\"rate limited\"}}")
                == .error("rate limited")
        )
        #expect(MagpieSSEParser.parseLine(": keepalive") == .ignore)

        let cfg = TranslationConfig(
            baseUrl: "http://127.0.0.1:3425/v1",
            model: "group/coding",
            apiKey: "magpie",
            reasoningEffort: .low
        )
        let data = try MagpieSSEParser.buildRequestBody(
            text: "Hello world",
            targetLanguage: .zh,
            recentContext: ["Previous sentence."],
            config: cfg
        )
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(obj?["model"] as? String == "group/coding")
        #expect(obj?["stream"] as? Bool == true)
        #expect(obj?["reasoning_effort"] as? String == "low")
    }

    @Test("TranslationQueue streams partials and drops stale generations on cancelAll")
    func translationQueueCancellation() async throws {
        let client = MockTranslationClient()
        client.delayNs = 5_000_000
        let queue = TranslationQueue(client: client, maxConcurrency: 2)
        let cfg = TranslationConfig(settings: VeilSettings())

        let box = LockedBox()
        let entryID = UUID()
        await queue.enqueue(
            entryID: entryID,
            sourceText: "Hello world",
            targetLanguage: .zh,
            recentContext: [],
            config: cfg,
            callbacks: TranslationJobCallbacks(
                onPartial: { _, text in box.appendPartial(text) },
                onComplete: { _, text in box.setCompleted(text) },
                onError: { _, _ in }
            )
        )

        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(box.completed == "你好世界")
        #expect(!box.partials.isEmpty)

        // Enqueue slower job then cancelAll -> should never invoke completion
        client.delayNs = 150_000_000
        let cancelledBox = LockedBox()
        await queue.enqueue(
            entryID: UUID(),
            sourceText: "Should be cancelled",
            targetLanguage: .zh,
            recentContext: [],
            config: cfg,
            callbacks: TranslationJobCallbacks(
                onPartial: { _, text in cancelledBox.appendPartial(text) },
                onComplete: { _, text in cancelledBox.setCompleted(text) },
                onError: { _, _ in }
            )
        )
        try await Task.sleep(nanoseconds: 20_000_000)
        await queue.cancelAll()
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(cancelledBox.completed == nil)
    }

    @Test("SnoozeController tracks timed expiration and indefinite manual snooze")
    func snoozeLifecycle() {
        let clock = MutableClock(now: Date(timeIntervalSince1970: 1_000_000))
        let controller = SnoozeController(nowProvider: { clock.now })

        #expect(controller.state == .active)
        #expect(controller.remainingCompactLabel() == nil)

        controller.snooze(for: .fifteenMinutes)
        #expect(controller.state.isSnoozed)
        #expect(controller.remainingCompactLabel() == "15m")

        clock.advance(by: 14 * 60 + 20)
        #expect(!controller.refresh())
        #expect(controller.remainingCompactLabel() == "40s")

        clock.advance(by: 45)
        #expect(controller.refresh())
        #expect(controller.state == .active)

        controller.snooze(for: .untilResumed)
        #expect(controller.remainingCompactLabel() == "∞")
        clock.advance(by: 86_400)
        #expect(!controller.refresh())
        #expect(controller.state.isSnoozed)

        controller.resume()
        #expect(controller.state == .active)
    }
}

private final class LockedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _partials: [String] = []
    private var _completed: String?

    var partials: [String] { lock.withLock { _partials } }
    var completed: String? { lock.withLock { _completed } }

    func appendPartial(_ text: String) { lock.withLock { _partials.append(text) } }
    func setCompleted(_ text: String) { lock.withLock { _completed = text } }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date
    init(now: Date) { self._now = now }
    var now: Date { lock.withLock { _now } }
    func advance(by seconds: TimeInterval) { lock.withLock { _now = _now.addingTimeInterval(seconds) } }
}
