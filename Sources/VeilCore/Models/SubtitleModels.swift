import AppKit
import Foundation
import SwiftUI

public struct RGBAColor: Codable, Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = min(1, max(0, red))
        self.green = min(1, max(0, green))
        self.blue = min(1, max(0, blue))
        self.alpha = min(1, max(0, alpha))
    }

    public var swiftUIColor: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    public init(nsColor: NSColor) {
        let converted = nsColor.usingColorSpace(.sRGB) ?? nsColor
        var r: CGFloat = 1
        var g: CGFloat = 1
        var b: CGFloat = 1
        var a: CGFloat = 1
        converted.getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(red: Double(r), green: Double(g), blue: Double(b), alpha: Double(a))
    }

    public init(swiftUIColor: Color) {
        self.init(nsColor: NSColor(swiftUIColor))
    }

    public static let white = RGBAColor(red: 1, green: 1, blue: 1, alpha: 1)
    public static let softWhite = RGBAColor(red: 0.92, green: 0.94, blue: 0.98, alpha: 0.86)
    public static let black = RGBAColor(red: 0, green: 0, blue: 0, alpha: 1)
    public static let cinemaBackdrop = RGBAColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 0.74)
    public static let minimalBackdrop = RGBAColor(red: 0.12, green: 0.13, blue: 0.16, alpha: 0.62)
    public static let clear = RGBAColor(red: 0, green: 0, blue: 0, alpha: 0)
    public static let warmYellow = RGBAColor(red: 1.0, green: 0.91, blue: 0.36, alpha: 1)
    public static let defaultShadow = RGBAColor(red: 0, green: 0, blue: 0, alpha: 0.85)
}

public enum TargetLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case zh
    case zhHant = "zh-Hant"
    case en
    case ja
    case ko
    case es
    case fr
    case de

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zh: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .es: return "Español"
        case .fr: return "Français"
        case .de: return "Deutsch"
        }
    }

    public var promptName: String {
        switch self {
        case .zh: return "Simplified Chinese"
        case .zhHant: return "Traditional Chinese"
        case .en: return "English"
        case .ja: return "Japanese"
        case .ko: return "Korean"
        case .es: return "Spanish"
        case .fr: return "French"
        case .de: return "German"
        }
    }
}

public enum SubtitleDisplayMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case bilingual
    case translationOnly
    case sourceOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .bilingual: return "双语（译文 + 原文）"
        case .translationOnly: return "仅译文"
        case .sourceOnly: return "仅原文"
        }
    }
}

public enum SubtitleFontFamily: String, CaseIterable, Codable, Identifiable, Sendable {
    case system
    case rounded
    case serif
    case monospaced

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "系统默认"
        case .rounded: return "圆体"
        case .serif: return "衬线"
        case .monospaced: return "等宽"
        }
    }

    public var swiftUIDesign: Font.Design {
        switch self {
        case .system: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        case .monospaced: return .monospaced
        }
    }
}

public enum SubtitleFontWeight: String, CaseIterable, Codable, Identifiable, Sendable {
    case regular
    case medium
    case semibold
    case bold

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .regular: return "常规"
        case .medium: return "中等"
        case .semibold: return "半粗"
        case .bold: return "粗体"
        }
    }

    public var swiftUIWeight: Font.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        }
    }
}

public enum SnoozeDuration: CaseIterable, Identifiable, Sendable {
    case fiveMinutes
    case fifteenMinutes
    case thirtyMinutes
    case oneHour
    case untilResumed

    public var id: String { label }

    public var seconds: TimeInterval? {
        switch self {
        case .fiveMinutes: return 5 * 60
        case .fifteenMinutes: return 15 * 60
        case .thirtyMinutes: return 30 * 60
        case .oneHour: return 60 * 60
        case .untilResumed: return nil
        }
    }

    public var label: String {
        switch self {
        case .fiveMinutes: return "5 分钟"
        case .fifteenMinutes: return "15 分钟"
        case .thirtyMinutes: return "30 分钟"
        case .oneHour: return "1 小时"
        case .untilResumed: return "直到手动恢复"
        }
    }
}

public enum SnoozeState: Equatable, Sendable {
    case active
    case snoozed(until: Date?)

    public var isSnoozed: Bool {
        if case .snoozed = self { return true }
        return false
    }
}

public enum PipelinePhase: Equatable, Sendable {
    case disabled
    case snoozed(until: Date?)
    case idle
    case listening
    case connecting
    case streaming
    case permissionRequired
    case error(String)

    public var statusTitle: String {
        switch self {
        case .disabled: return "已停用"
        case .snoozed: return "已暂停 (Snooze)"
        case .idle: return "待机 · 等待系统音频"
        case .listening: return "监听中 · 等待人声"
        case .connecting: return "连接 MAI 转写中…"
        case .streaming: return "实时转译中"
        case .permissionRequired: return "需要录屏与系统录音权限"
        case .error(let msg): return "异常：\(msg)"
        }
    }
}

public struct SubtitleEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var sourceText: String
    public var translatedText: String?
    public var isFinal: Bool
    public var isTranslating: Bool
    public var skippedTranslation: Bool
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        sourceText: String,
        translatedText: String? = nil,
        isFinal: Bool = false,
        isTranslating: Bool = false,
        skippedTranslation: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.isFinal = isFinal
        self.isTranslating = isTranslating
        self.skippedTranslation = skippedTranslation
        self.updatedAt = updatedAt
    }

    public var primaryDisplayText: String {
        if skippedTranslation {
            return sourceText
        }
        if let translatedText, !translatedText.isEmpty {
            return translatedText
        }
        return sourceText
    }

    public var readyTranslationText: String? {
        if skippedTranslation {
            return sourceText
        }
        if let translatedText, !translatedText.isEmpty {
            return translatedText
        }
        return nil
    }
}

public struct RenderedCaptionSlot: Equatable, Sendable {
    public let primaryLines: [String]
    public let liveSourceLine: String?
    public let liveSourceIsDraft: Bool

    public init(primaryLines: [String], liveSourceLine: String?, liveSourceIsDraft: Bool) {
        self.primaryLines = primaryLines
        self.liveSourceLine = liveSourceLine
        self.liveSourceIsDraft = liveSourceIsDraft
    }

    public var isEmpty: Bool {
        primaryLines.isEmpty && (liveSourceLine?.isEmpty ?? true)
    }
}

public struct ConnectionProbeResult: Equatable, Sendable {
    public let ok: Bool
    public let latencyMs: Int
    public let message: String

    public init(ok: Bool, latencyMs: Int, message: String) {
        self.ok = ok
        self.latencyMs = latencyMs
        self.message = message
    }
}
