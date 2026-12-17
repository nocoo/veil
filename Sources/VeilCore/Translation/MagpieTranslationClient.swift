import Foundation

public struct TranslationConfig: Equatable, Sendable {
    public let baseUrl: String
    public let model: String
    public let apiKey: String
    public let reasoningEffort: ReasoningEffort

    public init(
        baseUrl: String,
        model: String,
        apiKey: String,
        reasoningEffort: ReasoningEffort
    ) {
        self.baseUrl = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = cleanModel.isEmpty ? VeilSettings.defaultTranslationModel : cleanModel
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.reasoningEffort = reasoningEffort
    }

    public init(settings: VeilSettings) {
        self.init(
            baseUrl: settings.translationBaseUrl.isEmpty ? VeilSettings.defaultMagpieBaseUrl : settings.translationBaseUrl,
            model: settings.translationModel,
            apiKey: settings.translationApiKey,
            reasoningEffort: settings.translationReasoningEffort
        )
    }
}

public protocol TranslationClientProtocol: Sendable {
    func translateStream(
        text: String,
        targetLanguage: TargetLanguage,
        recentContext: [String],
        config: TranslationConfig,
        onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String

    func probe(config: TranslationConfig) async -> ConnectionProbeResult
}

public enum MagpieTranslationError: Error, LocalizedError, Sendable {
    case invalidBaseUrl(String)
    case httpStatus(Int, String)
    case inlineError(String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .invalidBaseUrl(let url):
            return "无效的 Magpie Base URL：\(url)"
        case .httpStatus(let code, let detail):
            return "翻译请求失败 (HTTP \(code))：\(detail)"
        case .inlineError(let message):
            return "Magpie 返回错误：\(message)"
        case .emptyResponse:
            return "翻译结果为空"
        }
    }
}

public enum MagpieSSEParser {
    public enum LineOutcome: Equatable, Sendable {
        case delta(String)
        case done
        case error(String)
        case ignore
    }

    public static func parseLine(_ rawLine: String) -> LineOutcome {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("data:") else { return .ignore }
        let payload = String(line.dropFirst("data:".count)).trimmingCharacters(in: .whitespaces)
        if payload.isEmpty { return .ignore }
        if payload == "[DONE]" { return .done }

        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .ignore
        }

        if let errObj = json["error"] as? [String: Any] {
            let msg = (errObj["message"] as? String) ?? "unknown error"
            return .error(msg)
        }

        if let choices = json["choices"] as? [[String: Any]], let first = choices.first {
            if let delta = first["delta"] as? [String: Any],
               let content = delta["content"] as? String,
               !content.isEmpty {
                return .delta(content)
            }
            if let message = first["message"] as? [String: Any],
               let content = message["content"] as? String,
               !content.isEmpty {
                return .delta(content)
            }
        }
        return .ignore
    }

    public static func buildRequestBody(
        text: String,
        targetLanguage: TargetLanguage,
        recentContext: [String],
        config: TranslationConfig,
        stream: Bool = true
    ) throws -> Data {
        var systemPrompt = "You are a real-time subtitle translator. Translate the user's spoken utterance accurately and concisely into \(targetLanguage.promptName) for on-screen captions. Output ONLY the translated text without quotes, labels, or commentary."
        let filteredContext = recentContext.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .suffix(2)
        if !filteredContext.isEmpty {
            let joined = filteredContext.joined(separator: " | ")
            systemPrompt += " Recent context for pronoun/term continuity (do not re-translate): \(joined)"
        }

        var body: [String: Any] = [
            "model": config.model,
            "stream": stream,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": text],
            ],
        ]
        if let effort = config.reasoningEffort.apiValue {
            body["reasoning_effort"] = effort
        }
        return try JSONSerialization.data(withJSONObject: body)
    }
}

public final class MagpieTranslationClient: TranslationClientProtocol, Sendable {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 20
            cfg.timeoutIntervalForResource = 35
            self.session = URLSession(configuration: cfg)
        }
    }

    public func translateStream(
        text: String,
        targetLanguage: TargetLanguage,
        recentContext: [String],
        config: TranslationConfig,
        onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        guard let url = URL(string: "\(config.baseUrl)/chat/completions") else {
            throw MagpieTranslationError.invalidBaseUrl(config.baseUrl)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        if !config.apiKey.isEmpty {
            request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try MagpieSSEParser.buildRequestBody(
            text: text,
            targetLanguage: targetLanguage,
            recentContext: recentContext,
            config: config,
            stream: true
        )

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MagpieTranslationError.emptyResponse
        }

        if !(200...299).contains(http.statusCode) {
            var errorBody = ""
            for try await line in bytes.lines {
                errorBody += line
                if errorBody.count > 240 { break }
            }
            throw MagpieTranslationError.httpStatus(http.statusCode, String(errorBody.prefix(200)))
        }

        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if contentType.contains("application/json") {
            var rawJson = ""
            for try await line in bytes.lines {
                rawJson += line
            }
            return try parseNonStreamingJSON(rawJson)
        }

        var accumulated = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            switch MagpieSSEParser.parseLine(line) {
            case .delta(let chunk):
                accumulated += chunk
                let preview = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
                if !preview.isEmpty {
                    onPartial(preview)
                }
            case .done:
                break
            case .error(let msg):
                throw MagpieTranslationError.inlineError(msg)
            case .ignore:
                // Fallback: some gateways return an inline JSON error envelope on HTTP 200 without SSE prefix.
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("{"),
                   let data = trimmed.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let errObj = obj["error"] as? [String: Any] {
                    let msg = (errObj["message"] as? String) ?? "unknown error"
                    throw MagpieTranslationError.inlineError(msg)
                }
            }
        }

        let finalText = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalText.isEmpty else {
            throw MagpieTranslationError.emptyResponse
        }
        return finalText
    }

    public func probe(config: TranslationConfig) async -> ConnectionProbeResult {
        let start = Date()
        guard let url = URL(string: "\(config.baseUrl)/models") else {
            return ConnectionProbeResult(ok: false, latencyMs: 0, message: "无效的 Magpie URL")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        if !config.apiKey.isEmpty {
            request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (_, response) = try await session.data(for: request)
            let latency = Int(Date().timeIntervalSince(start) * 1000)
            guard let http = response as? HTTPURLResponse else {
                return ConnectionProbeResult(ok: false, latencyMs: latency, message: "无响应")
            }
            if (200...299).contains(http.statusCode) {
                return ConnectionProbeResult(
                    ok: true,
                    latencyMs: latency,
                    message: "Magpie 连接正常（\(config.model)）"
                )
            }
            return ConnectionProbeResult(
                ok: false,
                latencyMs: latency,
                message: "Magpie HTTP \(http.statusCode)"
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

    private func parseNonStreamingJSON(_ raw: String) throws -> String {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MagpieTranslationError.emptyResponse
        }
        if let errObj = obj["error"] as? [String: Any] {
            throw MagpieTranslationError.inlineError((errObj["message"] as? String) ?? "unknown error")
        }
        if let choices = obj["choices"] as? [[String: Any]],
           let msg = choices.first?["message"] as? [String: Any],
           let content = msg["content"] as? String {
            let cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return cleaned }
        }
        throw MagpieTranslationError.emptyResponse
    }
}
