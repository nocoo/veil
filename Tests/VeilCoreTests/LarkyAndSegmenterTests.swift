import Foundation
import Testing
@testable import VeilCore

@Suite("Larky Config, MAI Protocol & Subtitle Segmenter")
struct LarkyAndSegmenterTests {
    @Test("LarkyConfigResolver validates gateway URLs and rejects unsafe hosts")
    func gatewayUrlValidation() {
        #expect(LarkyConfigResolver.isValidGatewayUrl("https://larky.example.com/mai"))
        #expect(LarkyConfigResolver.isValidGatewayUrl("http://127.0.0.1:8080/mai"))
        #expect(LarkyConfigResolver.isValidGatewayUrl("http://localhost:8080/mai"))
        #expect(!LarkyConfigResolver.isValidGatewayUrl("http://example.com/mai"))
        #expect(!LarkyConfigResolver.isValidGatewayUrl("https://user:pass@larky.example.com/mai"))
        #expect(!LarkyConfigResolver.isValidGatewayUrl("https://169.254.169.254/latest"))
        #expect(!LarkyConfigResolver.isValidGatewayUrl("https://metadata.google.internal"))
        #expect(!LarkyConfigResolver.isValidGatewayUrl("https://larky.example.com/mai?foo=bar"))
    }

    @Test("LarkyConfigResolver builds realtime WS URL with intent=transcription")
    func realtimeWsUrlBuild() {
        let wss = LarkyConfigResolver.buildRealtimeWebSocketURL(baseUrl: "https://gw.hexly.ai/mai/")
        #expect(wss?.absoluteString == "wss://gw.hexly.ai/mai/mai/v1/realtime?intent=transcription")

        let ws = LarkyConfigResolver.buildRealtimeWebSocketURL(baseUrl: "http://127.0.0.1:8080/mai")
        #expect(ws?.absoluteString == "ws://127.0.0.1:8080/mai/mai/v1/realtime?intent=transcription")
    }

    @Test("LarkyConfigResolver resolves priority: custom > env > veil.env > roso.env")
    func credentialChainPriority() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("veil-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let veilEnv = tmpDir.appendingPathComponent("veil.env").path
        let rosoEnv = tmpDir.appendingPathComponent("roso.env").path
        try "export LARKY_MAI_BASE_URL=\"https://roso.example.com/mai\"\nLARKY_API_KEY='lky_roso'\n"
            .write(toFile: rosoEnv, atomically: true, encoding: .utf8)

        let candidates: [(String, LarkyConfigSource)] = [
            (veilEnv, .veilEnvFile),
            (rosoEnv, .rosoEnvFile),
        ]

        // Falls back to roso.env when veil.env doesn't exist
        let fromRoso = LarkyConfigResolver.resolve(settings: VeilSettings(), env: [:], envFileCandidates: candidates)
        #expect(fromRoso.baseUrl == "https://roso.example.com/mai")
        #expect(fromRoso.apiKey == "lky_roso")
        #expect(fromRoso.baseUrlSource == .rosoEnvFile)
        #expect(fromRoso.apiKeySource == .rosoEnvFile)

        // Env overrides file
        let fromEnv = LarkyConfigResolver.resolve(
            settings: VeilSettings(),
            env: ["LARKY_API_KEY": "lky_env"],
            envFileCandidates: candidates
        )
        #expect(fromEnv.baseUrl == "https://roso.example.com/mai")
        #expect(fromEnv.apiKey == "lky_env")
        #expect(fromEnv.apiKeySource == .env)

        // Custom overrides env
        var custom = VeilSettings()
        custom.larkyBaseUrl = "https://custom.example.com/mai"
        custom.larkyApiKey = "lky_custom"
        let fromCustom = LarkyConfigResolver.resolve(
            settings: custom,
            env: ["LARKY_API_KEY": "lky_env"],
            envFileCandidates: candidates
        )
        #expect(fromCustom.baseUrl == "https://custom.example.com/mai")
        #expect(fromCustom.apiKey == "lky_custom")
        #expect(fromCustom.baseUrlSource == .custom)
        #expect(fromCustom.apiKeySource == .custom)
    }

    @Test("LarkyMaiProtocol omits model when blank and parses incoming frames")
    func maiProtocolCodec() {
        let blankModelJSON = LarkyMaiProtocol.makeSessionUpdateJSON(model: "")
        #expect(blankModelJSON.contains("\"type\":\"session.update\""))
        #expect(!blankModelJSON.contains("\"model\""))

        let explicitModelJSON = LarkyMaiProtocol.makeSessionUpdateJSON(model: "mai-transcribe-2-streaming")
        #expect(explicitModelJSON.contains("mai-transcribe-2-streaming"))

        #expect(LarkyMaiProtocol.parseIncomingMessage("{\"type\":\"session.updated\"}") == .sessionUpdated)
        #expect(
            LarkyMaiProtocol.parseIncomingMessage(
                "{\"type\":\"conversation.item.input_audio_transcription.delta\",\"delta\":\"Hello \"}"
            ) == .delta("Hello ")
        )
        #expect(
            LarkyMaiProtocol.parseIncomingMessage(
                "{\"type\":\"conversation.item.input_audio_transcription.intermediate\",\"intermediate\":\"world\"}"
            ) == .intermediate("world")
        )
        #expect(
            LarkyMaiProtocol.parseIncomingMessage(
                "{\"type\":\"conversation.item.input_audio_transcription.completed\",\"transcript\":\"Hello world.\"}"
            ) == .completed("Hello world.")
        )
        #expect(
            LarkyMaiProtocol.parseIncomingMessage(
                "{\"type\":\"error\",\"error\":{\"code\":\"input_audio_buffer_commit_empty\",\"message\":\"buffer is empty\"}}"
            ) == .ignoredEmptyCommit
        )
    }

    @Test("TranscriptTextUtil protects ASCII word boundaries and abbreviations")
    func textUtilEdgeCases() {
        #expect(TranscriptTextUtil.dedupeHypothesis(confirmed: "makes", hypothesis: "sense") == "sense")
        #expect(TranscriptTextUtil.dedupeHypothesis(confirmed: "Hello world", hypothesis: "world today") == " today")
        #expect(TranscriptTextUtil.normalizeCjkSpacing("你好 世界 ， 测试") == "你好世界，测试")
        #expect(TranscriptTextUtil.splitAtSentenceBoundary("Dr. Smith arrived") == nil)

        let split = TranscriptTextUtil.splitAtSentenceBoundary("Dr. Smith arrived today. Next topic")
        #expect(split?.head == "Dr. Smith arrived today.")
        #expect(split?.tail == "Next topic")
    }

    @Test("SubtitleSegmenter accumulates deltas, graduates on sentence punctuation, and dedupes completed")
    func segmenterStreamingFlow() {
        let segmenter = SubtitleSegmenter()

        let ev1 = segmenter.onDelta("First let's align")
        #expect(ev1 == [.interim(fullText: "First let's align", confirmedText: "First let's align", hypothesisText: "")])

        let ev2 = segmenter.onIntermediate("align on the architecture")
        #expect(ev2 == [.interim(
            fullText: "First let's align on the architecture",
            confirmedText: "First let's align",
            hypothesisText: "on the architecture"
        )])

        let ev3 = segmenter.onDelta("on the architecture. Next we")
        #expect(ev3.contains(.final(text: "First let's align on the architecture.")))
        #expect(ev3.contains(.interim(fullText: "Next we", confirmedText: "Next we", hypothesisText: "")))

        // Server completed repeats already-finalized prefix -> only emit new remainder
        let ev4 = segmenter.onServerCompleted("First let's align on the architecture. Next we ship it.")
        #expect(ev4 == [.final(text: "Next we ship it.")])
    }
}
