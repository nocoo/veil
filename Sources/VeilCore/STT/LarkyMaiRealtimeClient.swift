import Foundation

public enum RealtimeSttEvent: Equatable, Sendable {
    case connected
    case delta(String)
    case intermediate(String)
    case completed(String)
    case error(String)
    case disconnected(code: Int, reason: String, intentional: Bool)
}

public protocol RealtimeSttSessionProtocol: AnyObject, Sendable {
    func sendPCM16(_ samples: [Int16])
    func commit()
    func close()
}

public protocol RealtimeSttClientProtocol: Sendable {
    func connect(
        config: ResolvedLarkyConfig,
        onEvent: @escaping @Sendable (RealtimeSttEvent) -> Void
    ) async throws -> RealtimeSttSessionProtocol

    func probe(config: ResolvedLarkyConfig) async -> ConnectionProbeResult
}

public enum LarkyMaiError: Error, LocalizedError, Sendable {
    case invalidGatewayUrl(String)
    case missingApiKey
    case handshakeTimeout
    case closedBeforeReady(Int, String)

    public var errorDescription: String? {
        switch self {
        case .invalidGatewayUrl(let url):
            return "无效的 Larky Gateway URL：\(url.isEmpty ? "未填写" : url)"
        case .missingApiKey:
            return "缺少 Larky API Key（请配置或检查 ~/.config/larky/keys/roso.env）"
        case .handshakeTimeout:
            return "等待 MAI session.updated 握手超时"
        case .closedBeforeReady(let code, let reason):
            return "MAI WebSocket 握手前关闭 (\(code)\(reason.isEmpty ? "" : ": \(reason)"))"
        }
    }
}

public enum LarkyMaiProtocol {
    public static func makeSessionUpdateJSON(model: String) -> String {
        var input: [String: Any] = [
            "format": [
                "type": "audio/pcm",
                "rate": 16_000,
            ],
            "turn_detection": NSNull(),
            "noise_reduction": NSNull(),
        ]
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedModel.isEmpty {
            input["transcription"] = ["model": trimmedModel]
        }
        let payload: [String: Any] = [
            "type": "session.update",
            "event_id": "veil-cfg-1",
            "session": [
                "type": "transcription",
                "audio": ["input": input],
            ],
        ]
        return encodeJSON(payload)
    }

    public static func makeAudioAppendJSON(pcm16: [Int16]) -> String {
        var leSamples = pcm16.map { $0.littleEndian }
        let data = Data(bytes: &leSamples, count: leSamples.count * MemoryLayout<Int16>.size)
        let b64 = data.base64EncodedString()
        return "{\"type\":\"input_audio_buffer.append\",\"audio\":\"\(b64)\"}"
    }

    public static let commitJSON = "{\"type\":\"input_audio_buffer.commit\"}"

    public enum IncomingFrame: Equatable, Sendable {
        case sessionUpdated
        case delta(String)
        case intermediate(String)
        case completed(String)
        case ignoredEmptyCommit
        case error(String)
        case unknown
    }

    public static func parseIncomingMessage(_ rawText: String) -> IncomingFrame {
        guard let data = rawText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else {
            return .unknown
        }

        if type == "session.updated" {
            return .sessionUpdated
        }

        if type == "error" || type.hasSuffix(".failed") {
            let errObj = (obj["error"] as? [String: Any]) ?? obj
            let code = (errObj["code"] as? String) ?? ""
            let msg = (errObj["message"] as? String) ?? ""
            if code == "input_audio_buffer_commit_empty" || msg.lowercased().contains("buffer is empty") {
                return .ignoredEmptyCommit
            }
            return .error(msg.isEmpty ? (code.isEmpty ? "MAI transcription error" : code) : msg)
        }

        if type.hasSuffix("input_audio_transcription.delta") {
            let text = (obj["delta"] as? String) ?? (obj["transcript"] as? String) ?? ""
            return text.isEmpty ? .unknown : .delta(text)
        }

        if type.hasSuffix(".intermediate") {
            let text = (obj["intermediate"] as? String) ?? (obj["transcript"] as? String) ?? ""
            return text.isEmpty ? .unknown : .intermediate(text)
        }

        if type.hasSuffix("input_audio_transcription.completed") {
            let text = (obj["transcript"] as? String) ?? ""
            return .completed(text)
        }

        return .unknown
    }

    private static func encodeJSON(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}

public final class LarkyMaiRealtimeClient: RealtimeSttClientProtocol, Sendable {
    private let handshakeTimeoutSeconds: Double

    public init(handshakeTimeoutSeconds: Double = 15.0) {
        self.handshakeTimeoutSeconds = handshakeTimeoutSeconds
    }

    public func connect(
        config: ResolvedLarkyConfig,
        onEvent: @escaping @Sendable (RealtimeSttEvent) -> Void
    ) async throws -> RealtimeSttSessionProtocol {
        guard let wsUrl = LarkyConfigResolver.buildRealtimeWebSocketURL(baseUrl: config.baseUrl) else {
            throw LarkyMaiError.invalidGatewayUrl(config.baseUrl)
        }
        guard !config.apiKey.isEmpty else {
            throw LarkyMaiError.missingApiKey
        }

        let session = LarkyMaiRealtimeSession(
            wsURL: wsUrl,
            apiKey: config.apiKey,
            streamingModel: config.streamingModel,
            handshakeTimeoutSeconds: handshakeTimeoutSeconds,
            onEvent: onEvent
        )
        try await session.openAndWaitForReady()
        return session
    }

    public func probe(config: ResolvedLarkyConfig) async -> ConnectionProbeResult {
        let start = Date()
        guard LarkyConfigResolver.isValidGatewayUrl(config.baseUrl) else {
            return ConnectionProbeResult(
                ok: false,
                latencyMs: 0,
                message: "请填写合法的 Larky Gateway URL（https:// 或本机 http://127.0.0.1）"
            )
        }
        guard !config.apiKey.isEmpty else {
            return ConnectionProbeResult(
                ok: false,
                latencyMs: 0,
                message: "缺少 Larky API Key（可填写或配置 ~/.config/larky/keys/roso.env）"
            )
        }
        do {
            let session = try await connect(config: config, onEvent: { _ in })
            session.close()
            let latency = Int(Date().timeIntervalSince(start) * 1000)
            let modelHint = config.streamingModel.isEmpty ? "Larky 自动映射" : config.streamingModel
            return ConnectionProbeResult(
                ok: true,
                latencyMs: latency,
                message: "Larky MAI 连接正常（\(modelHint)）"
            )
        } catch {
            let latency = Int(Date().timeIntervalSince(start) * 1000)
            return ConnectionProbeResult(
                ok: false,
                latencyMs: latency,
                message: error.localizedDescription
            )
        }
    }
}

private final class LarkyMaiRealtimeSession: NSObject, RealtimeSttSessionProtocol, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let wsURL: URL
    private let apiKey: String
    private let streamingModel: String
    private let handshakeTimeoutSeconds: Double
    private let onEvent: @Sendable (RealtimeSttEvent) -> Void

    private var urlSession: URLSession?
    private var task: URLSessionWebSocketTask?
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var handshakeTimer: DispatchWorkItem?

    private var isReady = false
    private var isClosed = false
    private var intentionalClose = false
    private var hasUncommittedAudio = false
    private var accumulator: [Int16] = []
    private let chunkSamples = 1600 // 100 ms @ 16kHz

    init(
        wsURL: URL,
        apiKey: String,
        streamingModel: String,
        handshakeTimeoutSeconds: Double,
        onEvent: @escaping @Sendable (RealtimeSttEvent) -> Void
    ) {
        self.wsURL = wsURL
        self.apiKey = apiKey
        self.streamingModel = streamingModel
        self.handshakeTimeoutSeconds = handshakeTimeoutSeconds
        self.onEvent = onEvent
        super.init()
    }

    func openAndWaitForReady() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            readyContinuation = continuation

            let config = URLSessionConfiguration.default
            config.waitsForConnectivity = false
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            self.urlSession = session

            var request = URLRequest(url: wsURL)
            request.setValue(apiKey, forHTTPHeaderField: "api-key")
            request.timeoutInterval = handshakeTimeoutSeconds

            let wsTask = session.webSocketTask(with: request)
            wsTask.maximumMessageSize = 8 * 1024 * 1024
            self.task = wsTask

            let timer = DispatchWorkItem { [weak self] in
                self?.failHandshake(LarkyMaiError.handshakeTimeout)
            }
            handshakeTimer = timer
            DispatchQueue.global(qos: .userInitiated).asyncAfter(
                deadline: .now() + handshakeTimeoutSeconds,
                execute: timer
            )
            lock.unlock()

            wsTask.resume()
            receiveNext()
        }
    }

    func sendPCM16(_ samples: [Int16]) {
        guard !samples.isEmpty else { return }
        var chunksToSend: [[Int16]] = []
        var activeTask: URLSessionWebSocketTask?

        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        accumulator.append(contentsOf: samples)
        if accumulator.count > chunkSamples * 30 {
            accumulator.removeFirst(accumulator.count - chunkSamples * 30)
        }
        if isReady, let wsTask = task {
            while accumulator.count >= chunkSamples {
                chunksToSend.append(Array(accumulator.prefix(chunkSamples)))
                accumulator.removeFirst(chunkSamples)
            }
            if !chunksToSend.isEmpty {
                hasUncommittedAudio = true
                activeTask = wsTask
            }
        }
        lock.unlock()

        if let wsTask = activeTask {
            for chunk in chunksToSend {
                let json = LarkyMaiProtocol.makeAudioAppendJSON(pcm16: chunk)
                wsTask.send(.string(json)) { _ in }
            }
        }
    }

    func commit() {
        var tailToSend: [Int16]?
        var shouldCommit = false
        var activeTask: URLSessionWebSocketTask?

        lock.lock()
        if isReady, !isClosed, let wsTask = task {
            if !accumulator.isEmpty {
                tailToSend = accumulator
                accumulator.removeAll(keepingCapacity: true)
                hasUncommittedAudio = true
            }
            if hasUncommittedAudio {
                hasUncommittedAudio = false
                shouldCommit = true
                activeTask = wsTask
            }
        }
        lock.unlock()

        guard let wsTask = activeTask else { return }
        if let tail = tailToSend {
            wsTask.send(.string(LarkyMaiProtocol.makeAudioAppendJSON(pcm16: tail))) { _ in }
        }
        if shouldCommit {
            wsTask.send(.string(LarkyMaiProtocol.commitJSON)) { _ in }
        }
    }

    func close() {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        isClosed = true
        intentionalClose = true
        isReady = false
        handshakeTimer?.cancel()
        handshakeTimer = nil
        let cont = readyContinuation
        readyContinuation = nil
        let wsTask = task
        let session = urlSession
        task = nil
        urlSession = nil
        accumulator.removeAll()
        lock.unlock()

        cont?.resume(throwing: LarkyMaiError.closedBeforeReady(1000, "client closed"))
        wsTask?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        let payload = LarkyMaiProtocol.makeSessionUpdateJSON(model: streamingModel)
        webSocketTask.send(.string(payload)) { [weak self] error in
            if let error {
                self?.failHandshake(error)
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let reasonStr = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        handleDisconnect(code: closeCode.rawValue, reason: reasonStr)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            failHandshake(error)
            handleDisconnect(code: 1006, reason: error.localizedDescription)
        }
    }

    private func receiveNext() {
        lock.lock()
        let wsTask = task
        let closed = isClosed
        lock.unlock()
        guard !closed, let wsTask else { return }

        wsTask.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let text: String?
                switch message {
                case .string(let s):
                    text = s
                case .data(let d):
                    text = String(data: d, encoding: .utf8)
                @unknown default:
                    text = nil
                }
                if let text {
                    self.handleIncomingText(text)
                }
                self.receiveNext()
            case .failure(let error):
                self.failHandshake(error)
                self.handleDisconnect(code: 1006, reason: error.localizedDescription)
            }
        }
    }

    private func handleIncomingText(_ text: String) {
        switch LarkyMaiProtocol.parseIncomingMessage(text) {
        case .sessionUpdated:
            var cont: CheckedContinuation<Void, Error>?
            var flushedChunks: [[Int16]] = []
            var activeTask: URLSessionWebSocketTask?

            lock.lock()
            if !isReady && !isClosed {
                isReady = true
                handshakeTimer?.cancel()
                handshakeTimer = nil
                cont = readyContinuation
                readyContinuation = nil
                if let wsTask = task {
                    while accumulator.count >= chunkSamples {
                        flushedChunks.append(Array(accumulator.prefix(chunkSamples)))
                        accumulator.removeFirst(chunkSamples)
                    }
                    if !flushedChunks.isEmpty {
                        hasUncommittedAudio = true
                        activeTask = wsTask
                    }
                }
            }
            lock.unlock()

            if let wsTask = activeTask {
                for chunk in flushedChunks {
                    wsTask.send(.string(LarkyMaiProtocol.makeAudioAppendJSON(pcm16: chunk))) { _ in }
                }
            }
            cont?.resume()
            onEvent(.connected)

        case .delta(let chunk):
            onEvent(.delta(chunk))
        case .intermediate(let hyp):
            onEvent(.intermediate(hyp))
        case .completed(let finalText):
            onEvent(.completed(finalText))
        case .error(let msg):
            onEvent(.error(msg))
        case .ignoredEmptyCommit, .unknown:
            break
        }
    }

    private func failHandshake(_ error: Error) {
        lock.lock()
        let cont = readyContinuation
        readyContinuation = nil
        handshakeTimer?.cancel()
        handshakeTimer = nil
        if cont != nil {
            isClosed = true
            let wsTask = task
            let session = urlSession
            task = nil
            urlSession = nil
            lock.unlock()
            wsTask?.cancel(with: .goingAway, reason: nil)
            session?.invalidateAndCancel()
            cont?.resume(throwing: error)
            return
        }
        lock.unlock()
    }

    private func handleDisconnect(code: Int, reason: String) {
        lock.lock()
        if isClosed {
            lock.unlock()
            return
        }
        isClosed = true
        isReady = false
        handshakeTimer?.cancel()
        handshakeTimer = nil
        let intentional = intentionalClose
        let cont = readyContinuation
        readyContinuation = nil
        let session = urlSession
        task = nil
        urlSession = nil
        lock.unlock()

        session?.invalidateAndCancel()
        if let cont {
            cont.resume(throwing: LarkyMaiError.closedBeforeReady(code, reason))
            return
        }
        onEvent(.disconnected(code: code, reason: reason, intentional: intentional))
    }
}
