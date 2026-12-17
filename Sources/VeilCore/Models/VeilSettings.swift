import Foundation

public enum SubtitleStylePreset: String, CaseIterable, Identifiable, Sendable {
    case cinemaDark
    case transparentStroke
    case highContrastYellow
    case minimalSoft

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cinemaDark: return "影院黑透"
        case .transparentStroke: return "无底描边"
        case .highContrastYellow: return "高对比黄字"
        case .minimalSoft: return "柔和毛玻璃"
        }
    }

    public var style: SubtitleStyle {
        switch self {
        case .cinemaDark:
            return SubtitleStyle()
        case .transparentStroke:
            var s = SubtitleStyle()
            s.backgroundColor = .clear
            s.shadowEnabled = true
            s.shadowRadius = 8
            s.shadowOffsetY = 2
            s.outlineEnabled = true
            s.outlineWidth = 1.8
            s.outlineColor = .black
            return s
        case .highContrastYellow:
            var s = SubtitleStyle()
            s.translationColor = .warmYellow
            s.sourceColor = .white
            s.backgroundColor = RGBAColor(red: 0, green: 0, blue: 0, alpha: 0.84)
            s.shadowEnabled = true
            s.shadowRadius = 4
            return s
        case .minimalSoft:
            var s = SubtitleStyle()
            s.fontFamily = .rounded
            s.fontWeight = .medium
            s.backgroundColor = .minimalBackdrop
            s.backgroundCornerRadius = 18
            s.shadowRadius = 4
            return s
        }
    }
}

public struct SubtitleStyle: Codable, Equatable, Sendable {
    public var displayMode: SubtitleDisplayMode
    public var maxVisibleLines: Int
    public var fontFamily: SubtitleFontFamily
    public var fontWeight: SubtitleFontWeight
    public var translationFontSize: Double
    public var sourceFontSize: Double
    public var translationColor: RGBAColor
    public var sourceColor: RGBAColor
    public var backgroundColor: RGBAColor
    public var backgroundCornerRadius: Double
    public var horizontalPadding: Double
    public var verticalPadding: Double
    public var shadowEnabled: Bool
    public var shadowColor: RGBAColor
    public var shadowRadius: Double
    public var shadowOffsetX: Double
    public var shadowOffsetY: Double
    public var outlineEnabled: Bool
    public var outlineColor: RGBAColor
    public var outlineWidth: Double
    public var maxWidthRatio: Double
    public var bottomOffsetRatio: Double
    public var horizontalOffsetRatio: Double
    public var preferredScreenName: String
    public var fadeOutDelaySeconds: Double

    public init(
        displayMode: SubtitleDisplayMode = .bilingual,
        maxVisibleLines: Int = 1,
        fontFamily: SubtitleFontFamily = .system,
        fontWeight: SubtitleFontWeight = .semibold,
        translationFontSize: Double = 26,
        sourceFontSize: Double = 15,
        translationColor: RGBAColor = .white,
        sourceColor: RGBAColor = .softWhite,
        backgroundColor: RGBAColor = .cinemaBackdrop,
        backgroundCornerRadius: Double = 14,
        horizontalPadding: Double = 22,
        verticalPadding: Double = 12,
        shadowEnabled: Bool = true,
        shadowColor: RGBAColor = .defaultShadow,
        shadowRadius: Double = 6,
        shadowOffsetX: Double = 0,
        shadowOffsetY: Double = 2,
        outlineEnabled: Bool = false,
        outlineColor: RGBAColor = .black,
        outlineWidth: Double = 1.5,
        maxWidthRatio: Double = 0.68,
        bottomOffsetRatio: Double = 0.08,
        horizontalOffsetRatio: Double = 0.0,
        preferredScreenName: String = "",
        fadeOutDelaySeconds: Double = 8.0
    ) {
        self.displayMode = displayMode
        self.maxVisibleLines = max(1, min(3, maxVisibleLines))
        self.fontFamily = fontFamily
        self.fontWeight = fontWeight
        self.translationFontSize = max(14, min(56, translationFontSize))
        self.sourceFontSize = max(10, min(36, sourceFontSize))
        self.translationColor = translationColor
        self.sourceColor = sourceColor
        self.backgroundColor = backgroundColor
        self.backgroundCornerRadius = max(0, min(36, backgroundCornerRadius))
        self.horizontalPadding = max(4, min(48, horizontalPadding))
        self.verticalPadding = max(4, min(32, verticalPadding))
        self.shadowEnabled = shadowEnabled
        self.shadowColor = shadowColor
        self.shadowRadius = max(0, min(24, shadowRadius))
        self.shadowOffsetX = max(-12, min(12, shadowOffsetX))
        self.shadowOffsetY = max(-12, min(12, shadowOffsetY))
        self.outlineEnabled = outlineEnabled
        self.outlineColor = outlineColor
        self.outlineWidth = max(0.5, min(4.0, outlineWidth))
        self.maxWidthRatio = max(0.28, min(0.95, maxWidthRatio))
        self.bottomOffsetRatio = max(0.0, min(0.85, bottomOffsetRatio))
        self.horizontalOffsetRatio = max(-0.42, min(0.42, horizontalOffsetRatio))
        self.preferredScreenName = preferredScreenName
        self.fadeOutDelaySeconds = max(0, min(60, fadeOutDelaySeconds))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SubtitleStyle()
        self.init(
            displayMode: try c.decodeIfPresent(SubtitleDisplayMode.self, forKey: .displayMode) ?? d.displayMode,
            maxVisibleLines: try c.decodeIfPresent(Int.self, forKey: .maxVisibleLines) ?? d.maxVisibleLines,
            fontFamily: try c.decodeIfPresent(SubtitleFontFamily.self, forKey: .fontFamily) ?? d.fontFamily,
            fontWeight: try c.decodeIfPresent(SubtitleFontWeight.self, forKey: .fontWeight) ?? d.fontWeight,
            translationFontSize: try c.decodeIfPresent(Double.self, forKey: .translationFontSize) ?? d.translationFontSize,
            sourceFontSize: try c.decodeIfPresent(Double.self, forKey: .sourceFontSize) ?? d.sourceFontSize,
            translationColor: try c.decodeIfPresent(RGBAColor.self, forKey: .translationColor) ?? d.translationColor,
            sourceColor: try c.decodeIfPresent(RGBAColor.self, forKey: .sourceColor) ?? d.sourceColor,
            backgroundColor: try c.decodeIfPresent(RGBAColor.self, forKey: .backgroundColor) ?? d.backgroundColor,
            backgroundCornerRadius: try c.decodeIfPresent(Double.self, forKey: .backgroundCornerRadius) ?? d.backgroundCornerRadius,
            horizontalPadding: try c.decodeIfPresent(Double.self, forKey: .horizontalPadding) ?? d.horizontalPadding,
            verticalPadding: try c.decodeIfPresent(Double.self, forKey: .verticalPadding) ?? d.verticalPadding,
            shadowEnabled: try c.decodeIfPresent(Bool.self, forKey: .shadowEnabled) ?? d.shadowEnabled,
            shadowColor: try c.decodeIfPresent(RGBAColor.self, forKey: .shadowColor) ?? d.shadowColor,
            shadowRadius: try c.decodeIfPresent(Double.self, forKey: .shadowRadius) ?? d.shadowRadius,
            shadowOffsetX: try c.decodeIfPresent(Double.self, forKey: .shadowOffsetX) ?? d.shadowOffsetX,
            shadowOffsetY: try c.decodeIfPresent(Double.self, forKey: .shadowOffsetY) ?? d.shadowOffsetY,
            outlineEnabled: try c.decodeIfPresent(Bool.self, forKey: .outlineEnabled) ?? d.outlineEnabled,
            outlineColor: try c.decodeIfPresent(RGBAColor.self, forKey: .outlineColor) ?? d.outlineColor,
            outlineWidth: try c.decodeIfPresent(Double.self, forKey: .outlineWidth) ?? d.outlineWidth,
            maxWidthRatio: try c.decodeIfPresent(Double.self, forKey: .maxWidthRatio) ?? d.maxWidthRatio,
            bottomOffsetRatio: try c.decodeIfPresent(Double.self, forKey: .bottomOffsetRatio) ?? d.bottomOffsetRatio,
            horizontalOffsetRatio: try c.decodeIfPresent(Double.self, forKey: .horizontalOffsetRatio) ?? d.horizontalOffsetRatio,
            preferredScreenName: try c.decodeIfPresent(String.self, forKey: .preferredScreenName) ?? d.preferredScreenName,
            fadeOutDelaySeconds: try c.decodeIfPresent(Double.self, forKey: .fadeOutDelaySeconds) ?? d.fadeOutDelaySeconds
        )
    }

    public mutating func clamp() {
        maxVisibleLines = max(1, min(3, maxVisibleLines))
        translationFontSize = max(14, min(56, translationFontSize))
        sourceFontSize = max(10, min(36, sourceFontSize))
        backgroundCornerRadius = max(0, min(36, backgroundCornerRadius))
        horizontalPadding = max(4, min(48, horizontalPadding))
        verticalPadding = max(4, min(32, verticalPadding))
        shadowRadius = max(0, min(24, shadowRadius))
        shadowOffsetX = max(-12, min(12, shadowOffsetX))
        shadowOffsetY = max(-12, min(12, shadowOffsetY))
        outlineWidth = max(0.5, min(4.0, outlineWidth))
        maxWidthRatio = max(0.28, min(0.95, maxWidthRatio))
        bottomOffsetRatio = max(0.0, min(0.85, bottomOffsetRatio))
        horizontalOffsetRatio = max(-0.42, min(0.42, horizontalOffsetRatio))
        fadeOutDelaySeconds = max(0, min(60, fadeOutDelaySeconds))
    }

    public mutating func applyPreset(_ preset: SubtitleStylePreset) {
        let layoutWidth = maxWidthRatio
        let layoutBottom = bottomOffsetRatio
        let layoutHorizontal = horizontalOffsetRatio
        let screenName = preferredScreenName
        let mode = displayMode
        let lines = maxVisibleLines
        let fade = fadeOutDelaySeconds
        self = preset.style
        self.maxWidthRatio = layoutWidth
        self.bottomOffsetRatio = layoutBottom
        self.horizontalOffsetRatio = layoutHorizontal
        self.preferredScreenName = screenName
        self.displayMode = mode
        self.maxVisibleLines = lines
        self.fadeOutDelaySeconds = fade
    }
}

public enum ReasoningEffort: String, CaseIterable, Codable, Identifiable, Sendable {
    case none
    case low
    case medium
    case high

    public var id: String { rawValue }

    public var apiValue: String? {
        self == .none ? nil : rawValue
    }

    public var displayName: String {
        switch self {
        case .none: return "不传递"
        case .low: return "Low（推荐，低延迟）"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }
}

public struct VeilSettings: Codable, Equatable, Sendable {
    public static let defaultMagpieBaseUrl = "http://127.0.0.1:3425/v1"
    public static let defaultTranslationModel = "group/coding"
    public static let defaultMagpieApiKey = "magpie"

    public var isEnabled: Bool
    public var larkyBaseUrl: String
    public var larkyApiKey: String
    public var maiStreamingModel: String
    public var translationBaseUrl: String
    public var translationModel: String
    public var translationApiKey: String
    public var translationReasoningEffort: ReasoningEffort
    public var targetLanguage: TargetLanguage
    public var skipSameLanguage: Bool
    public var idleDisconnectSeconds: Double
    public var style: SubtitleStyle

    public init(
        isEnabled: Bool = true,
        larkyBaseUrl: String = "",
        larkyApiKey: String = "",
        maiStreamingModel: String = "",
        translationBaseUrl: String = VeilSettings.defaultMagpieBaseUrl,
        translationModel: String = VeilSettings.defaultTranslationModel,
        translationApiKey: String = VeilSettings.defaultMagpieApiKey,
        translationReasoningEffort: ReasoningEffort = .low,
        targetLanguage: TargetLanguage = .zh,
        skipSameLanguage: Bool = true,
        idleDisconnectSeconds: Double = 20.0,
        style: SubtitleStyle = SubtitleStyle()
    ) {
        self.isEnabled = isEnabled
        self.larkyBaseUrl = larkyBaseUrl
        self.larkyApiKey = larkyApiKey
        self.maiStreamingModel = maiStreamingModel
        self.translationBaseUrl = translationBaseUrl
        self.translationModel = translationModel
        self.translationApiKey = translationApiKey
        self.translationReasoningEffort = translationReasoningEffort
        self.targetLanguage = targetLanguage
        self.skipSameLanguage = skipSameLanguage
        self.idleDisconnectSeconds = max(5, min(120, idleDisconnectSeconds))
        self.style = style
    }
}

public final class VeilSettingsStore: @unchecked Sendable {
    public static let defaultSuiteName = "ai.hexly.veil"
    private static let storageKey = "veil.settings.v1"

    private let defaults: UserDefaults

    public init(suiteName: String? = VeilSettingsStore.defaultSuiteName) {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            self.defaults = suite
        } else {
            self.defaults = .standard
        }
    }

    public init(userDefaults: UserDefaults) {
        self.defaults = userDefaults
    }

    public func load() -> VeilSettings {
        guard let data = defaults.data(forKey: Self.storageKey) else {
            return VeilSettings()
        }
        do {
            var decoded = try JSONDecoder().decode(VeilSettings.self, from: data)
            decoded.style.clamp()
            decoded.idleDisconnectSeconds = max(5, min(120, decoded.idleDisconnectSeconds))
            return decoded
        } catch {
            return VeilSettings()
        }
    }

    public func save(_ settings: VeilSettings) {
        var sanitized = settings
        sanitized.style.clamp()
        sanitized.idleDisconnectSeconds = max(5, min(120, sanitized.idleDisconnectSeconds))
        guard let data = try? JSONEncoder().encode(sanitized) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    public func reset() {
        defaults.removeObject(forKey: Self.storageKey)
    }
}
