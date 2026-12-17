import Foundation

public enum LanguageFilter {
    public static func shouldTranslate(
        text: String,
        targetLanguage: TargetLanguage,
        skipSameLanguage: Bool
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard skipSameLanguage else { return true }

        var hasHan = false
        var hasKana = false
        var hasHangul = false

        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                hasHan = true
            } else if (0x3040...0x30FF).contains(v) {
                hasKana = true
            } else if (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) {
                hasHangul = true
            }
        }

        let latinWordCount = countLatinWords(trimmed, minLength: 3)

        switch targetLanguage {
        case .zh, .zhHant:
            if hasHan && !hasKana && !hasHangul && latinWordCount < 4 {
                return false
            }
            return true
        case .en:
            if !hasHan && !hasKana && !hasHangul {
                return false
            }
            return true
        case .ja:
            return !hasKana
        case .ko:
            return !hasHangul
        case .es, .fr, .de:
            return true
        }
    }

    private static func countLatinWords(_ text: String, minLength: Int) -> Int {
        var count = 0
        var run = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
                run += 1
            } else {
                if run >= minLength { count += 1 }
                run = 0
            }
        }
        if run >= minLength { count += 1 }
        return count
    }
}
