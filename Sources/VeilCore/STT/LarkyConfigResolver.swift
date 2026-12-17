import Foundation

public enum LarkyConfigSource: String, Equatable, Sendable {
    case custom
    case env
    case veilEnvFile
    case rosoEnvFile
    case none

    public var displayLabel: String {
        switch self {
        case .custom: return "手动配置"
        case .env: return "环境变量"
        case .veilEnvFile: return "~/.config/larky/keys/veil.env"
        case .rosoEnvFile: return "~/.config/larky/keys/roso.env"
        case .none: return "未配置"
        }
    }
}

public struct ResolvedLarkyConfig: Equatable, Sendable {
    public let baseUrl: String
    public let apiKey: String
    public let streamingModel: String
    public let baseUrlSource: LarkyConfigSource
    public let apiKeySource: LarkyConfigSource

    public init(
        baseUrl: String,
        apiKey: String,
        streamingModel: String,
        baseUrlSource: LarkyConfigSource,
        apiKeySource: LarkyConfigSource
    ) {
        self.baseUrl = baseUrl
        self.apiKey = apiKey
        self.streamingModel = streamingModel
        self.baseUrlSource = baseUrlSource
        self.apiKeySource = apiKeySource
    }

    public var isConfigured: Bool {
        LarkyConfigResolver.isValidGatewayUrl(baseUrl) && !apiKey.isEmpty
    }
}

public enum LarkyConfigResolver {
    private static let blockedHosts: Set<String> = [
        "0.0.0.0",
        "metadata.google.internal",
        "metadata.goog",
    ]

    public static func defaultEnvFileCandidates(homeDirectory: String = NSHomeDirectory()) -> [(path: String, source: LarkyConfigSource)] {
        let base = (homeDirectory as NSString).appendingPathComponent(".config/larky/keys")
        return [
            ((base as NSString).appendingPathComponent("veil.env"), .veilEnvFile),
            ((base as NSString).appendingPathComponent("roso.env"), .rosoEnvFile),
        ]
    }

    public static func isValidGatewayUrl(_ rawUrl: String) -> Bool {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let components = URLComponents(string: trimmed) else {
            return false
        }
        guard components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            return false
        }
        guard let scheme = components.scheme?.lowercased(),
              let rawHost = components.host?.lowercased(),
              !rawHost.isEmpty else {
            return false
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if blockedHosts.contains(host)
            || host.hasPrefix("169.254.")
            || host.hasPrefix("::ffff:a9fe:")
            || host.hasPrefix("fe80:")
            || host == "fd00:ec2::254" {
            return false
        }
        if scheme == "https" {
            return true
        }
        if scheme == "http" {
            return host == "127.0.0.1" || host == "localhost" || host == "::1"
        }
        return false
    }

    public static func buildRealtimeWebSocketURL(baseUrl: String) -> URL? {
        guard isValidGatewayUrl(baseUrl) else { return nil }
        let trimmed = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let wsBase: String
        if trimmed.lowercased().hasPrefix("https://") {
            wsBase = "wss://" + trimmed.dropFirst("https://".count)
        } else if trimmed.lowercased().hasPrefix("http://") {
            wsBase = "ws://" + trimmed.dropFirst("http://".count)
        } else {
            return nil
        }
        return URL(string: "\(wsBase)/mai/v1/realtime?intent=transcription")
    }

    public static func parseEnvFileContents(_ contents: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in contents.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eqIdx = line.firstIndex(of: "=") else { continue }
            var key = String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("export ") {
                key = String(key.dropFirst("export ".count)).trimmingCharacters(in: .whitespaces)
            }
            guard !key.isEmpty else { continue }
            var value = String(line[line.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            if (value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2)
                || (value.hasPrefix("'") && value.hasSuffix("'") && value.count >= 2) {
                value = String(value.dropFirst().dropLast())
            }
            result[key] = value
        }
        return result
    }

    public static func resolve(
        settings: VeilSettings,
        env: [String: String] = ProcessInfo.processInfo.environment,
        envFileCandidates: [(path: String, source: LarkyConfigSource)]? = nil
    ) -> ResolvedLarkyConfig {
        let customUrl = settings.larkyBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let customKey = settings.larkyApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let customModel = settings.maiStreamingModel.trimmingCharacters(in: .whitespacesAndNewlines)

        let envUrl = (env["LARKY_MAI_BASE_URL"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let envKey = (env["LARKY_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let envModel = (env["LARKY_MAI_STREAMING_DEPLOYMENT"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var resolvedUrl = customUrl.isEmpty ? envUrl : customUrl
        var urlSource: LarkyConfigSource = !customUrl.isEmpty ? .custom : (!envUrl.isEmpty ? .env : .none)

        var resolvedKey = customKey.isEmpty ? envKey : customKey
        var keySource: LarkyConfigSource = !customKey.isEmpty ? .custom : (!envKey.isEmpty ? .env : .none)

        if resolvedUrl.isEmpty || resolvedKey.isEmpty {
            let candidates = envFileCandidates ?? defaultEnvFileCandidates()
            for candidate in candidates {
                guard FileManager.default.fileExists(atPath: candidate.path),
                      let content = try? String(contentsOfFile: candidate.path, encoding: .utf8) else {
                    continue
                }
                let parsed = parseEnvFileContents(content)
                if resolvedUrl.isEmpty,
                   let fileUrl = parsed["LARKY_MAI_BASE_URL"]?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                   !fileUrl.isEmpty {
                    resolvedUrl = fileUrl
                    urlSource = candidate.source
                }
                if resolvedKey.isEmpty,
                   let fileKey = parsed["LARKY_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !fileKey.isEmpty {
                    resolvedKey = fileKey
                    keySource = candidate.source
                }
                if !resolvedUrl.isEmpty && !resolvedKey.isEmpty {
                    break
                }
            }
        }

        let resolvedModel = customModel.isEmpty ? envModel : customModel

        return ResolvedLarkyConfig(
            baseUrl: resolvedUrl,
            apiKey: resolvedKey,
            streamingModel: resolvedModel,
            baseUrlSource: urlSource,
            apiKeySource: keySource
        )
    }
}
