import Foundation

public enum SegmenterEvent: Equatable, Sendable {
    case interim(fullText: String, confirmedText: String, hypothesisText: String)
    case final(text: String)
}

public enum TranscriptTextUtil {
    private static let cjkClosePunct = Set<Character>("，。！？、；：）》」』】")
    private static let cjkOpenPunct = Set<Character>("，。！？、；：（《「『【")
    private static let trailingPunct = Set<Character>("，。！？、；：,.!?;:)]}”’》」』")
    private static let trailingNoSpace = Set<Character>(" \t\n（([{\"“‘《「『")
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "etc",
        "e.g", "i.e", "fig", "no", "inc", "ltd", "corp", "u.s", "u.k",
    ]

    public static func isCJK(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v)
                || (0x3400...0x9FFF).contains(v)
                || (0xF900...0xFAFF).contains(v) {
                return true
            }
        }
        return false
    }

    public static func isASCIIWordChar(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (0x30...0x39).contains(v) || (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
    }

    public static func normalizeCjkSpacing(_ text: String) -> String {
        let chars = Array(text)
        guard !chars.isEmpty else { return "" }
        var out: [Character] = []
        out.reserveCapacity(chars.count)

        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == " " || ch == "\t" {
                var j = i
                while j < chars.count && (chars[j] == " " || chars[j] == "\t") {
                    j += 1
                }
                let prev = out.last
                let next = j < chars.count ? chars[j] : nil

                let dropBetweenCJK = prev.map(isCJK) == true && next.map(isCJK) == true
                let dropBeforePunct = next.map { cjkClosePunct.contains($0) } == true
                let dropAfterOpen = prev.map { cjkOpenPunct.contains($0) } == true

                if !(dropBetweenCJK || dropBeforePunct || dropAfterOpen) {
                    out.append(" ")
                }
                i = j
            } else {
                out.append(ch)
                i += 1
            }
        }
        return String(out)
    }

    public static func weightedLength(_ text: String) -> Double {
        var score = 0.0
        for ch in text {
            score += isCJK(ch) ? 2.5 : 1.0
        }
        return score
    }

    public static func dedupeHypothesis(confirmed: String, hypothesis: String) -> String {
        guard !confirmed.isEmpty, !hypothesis.isEmpty else { return hypothesis }
        let confChars = Array(confirmed)
        let hypChars = Array(hypothesis)
        let limit = min(confChars.count, hypChars.count, 80)

        for length in stride(from: limit, through: 1, by: -1) {
            let leftIdx = confChars.count - length
            var matches = true
            for k in 0..<length {
                if confChars[leftIdx + k] != hypChars[k] {
                    matches = false
                    break
                }
            }
            if !matches { continue }

            // Protect against eating letters inside an ASCII word boundary.
            if leftIdx > 0, isASCIIWordChar(confChars[leftIdx - 1]), isASCIIWordChar(hypChars[0]) {
                continue
            }
            if length < hypChars.count, isASCIIWordChar(hypChars[length - 1]), isASCIIWordChar(hypChars[length]) {
                continue
            }
            if length == 1, isCJK(hypChars[0]), hypChars.count > 1 {
                continue
            }
            return String(hypChars[length...])
        }
        return hypothesis
    }

    public static func joinSegment(prefix: String, addition: String) -> String {
        let cleaned = normalizeCjkSpacing(addition.trimmingCharacters(in: .whitespacesAndNewlines))
        let base = normalizeCjkSpacing(prefix)
        if cleaned.isEmpty { return base }
        if base.isEmpty { return cleaned }
        if cleaned.hasPrefix(base) { return cleaned }

        let tail = dedupeHypothesis(confirmed: base, hypothesis: cleaned)
        if tail.isEmpty { return base }

        guard let lastBase = base.last, let firstTail = tail.first else {
            return normalizeCjkSpacing(base + tail)
        }
        let needsSpace = !trailingNoSpace.contains(lastBase)
            && !isCJK(lastBase)
            && !isCJK(firstTail)
            && !trailingPunct.contains(firstTail)
            && !firstTail.isWhitespace
        return normalizeCjkSpacing(needsSpace ? "\(base) \(tail)" : "\(base)\(tail)")
    }

    public static func splitAtSentenceBoundary(_ text: String) -> (head: String, tail: String)? {
        let cleaned = normalizeCjkSpacing(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let chars = Array(cleaned)
        let closingTrail = Set<Character>(")\"']}”’》」』】")
        var lastBoundary = -1

        var i = 0
        while i < chars.count {
            let ch = chars[i]
            let isCjkTerm = ch == "。" || ch == "！" || ch == "？"
            let isLatinTerm = ch == "." || ch == "!" || ch == "?"
            if !isCjkTerm && !isLatinTerm {
                i += 1
                continue
            }

            var end = i + 1
            while end < chars.count && "。！？.!?…".contains(chars[end]) {
                end += 1
            }
            while end < chars.count && closingTrail.contains(chars[end]) {
                end += 1
            }

            if isCjkTerm {
                lastBoundary = end
                i = end
                continue
            }

            let atEndOrSpace = end >= chars.count || chars[end].isWhitespace || isCJK(chars[end])
            let isEllipsis = (end - i) >= 2 && chars[i] == "." && chars[i + 1] == "."
            if atEndOrSpace && (ch != "." || isEllipsis || !endsWithAbbreviation(chars: chars, dotIndex: i)) {
                lastBoundary = end
            }
            i = end
        }

        guard lastBoundary > 0 else { return nil }
        let head = String(chars[..<lastBoundary]).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(chars[lastBoundary...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return head.isEmpty ? nil : (head, tail)
    }

    public static func splitAtClauseBoundary(_ text: String) -> (head: String, tail: String)? {
        let cleaned = normalizeCjkSpacing(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let chars = Array(cleaned)
        let minIdx = Int(Double(chars.count) * 0.45)

        for i in stride(from: chars.count - 1, through: max(0, minIdx), by: -1) {
            let ch = chars[i]
            if ch == "，" || ch == "；" || ch == "、" {
                let head = String(chars[...i]).trimmingCharacters(in: .whitespacesAndNewlines)
                let tail = String(chars[(i + 1)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return head.isEmpty ? nil : (head, tail)
            }
            if (ch == "," || ch == ";"), (i + 1 >= chars.count || chars[i + 1].isWhitespace) {
                let head = String(chars[...i]).trimmingCharacters(in: .whitespacesAndNewlines)
                let tail = String(chars[(i + 1)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return head.isEmpty ? nil : (head, tail)
            }
        }
        return nil
    }

    private static func endsWithAbbreviation(chars: [Character], dotIndex: Int) -> Bool {
        var start = dotIndex - 1
        while start >= 0 && !chars[start].isWhitespace && !"([{\"'“‘".contains(chars[start]) {
            start -= 1
        }
        let token = String(chars[(start + 1)..<dotIndex]).lowercased()
        if token.count == 1 && token.first?.isLetter == true {
            return true
        }
        return abbreviations.contains(token)
    }
}

public final class SubtitleSegmenter: @unchecked Sendable {
    public let minSentenceScore: Double
    public let clauseSplitScore: Double
    public let hardCapScore: Double

    private var committedText = ""
    private var hypothesisText = ""
    private var recentFinalized: [String] = []
    private var lastInterimSignature = ""

    public init(
        minSentenceScore: Double = 14,
        clauseSplitScore: Double = 72,
        hardCapScore: Double = 135
    ) {
        self.minSentenceScore = minSentenceScore
        self.clauseSplitScore = clauseSplitScore
        self.hardCapScore = hardCapScore
    }

    public func reset() {
        committedText = ""
        hypothesisText = ""
        recentFinalized.removeAll()
        lastInterimSignature = ""
    }

    public func onDelta(_ chunk: String) -> [SegmenterEvent] {
        let cleaned = TranscriptTextUtil.normalizeCjkSpacing(chunk)
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        committedText = TranscriptTextUtil.joinSegment(prefix: committedText, addition: cleaned)
        trimConsumedHypothesis(delta: cleaned)
        return evaluateAndEmit()
    }

    public func onIntermediate(_ text: String) -> [SegmenterEvent] {
        let cleaned = TranscriptTextUtil.normalizeCjkSpacing(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }

        let stripped = stripRecentFinalized(cleaned)
        if stripped.isEmpty {
            return []
        }
        hypothesisText = TranscriptTextUtil.dedupeHypothesis(confirmed: committedText, hypothesis: stripped)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return evaluateAndEmit()
    }

    public func onServerCompleted(_ transcript: String) -> [SegmenterEvent] {
        let cleaned = TranscriptTextUtil.normalizeCjkSpacing(transcript).trimmingCharacters(in: .whitespacesAndNewlines)
        let currentCombined = TranscriptTextUtil.joinSegment(prefix: committedText, addition: hypothesisText)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let candidate: String
        if !cleaned.isEmpty {
            let stripped = stripRecentFinalized(cleaned)
            candidate = stripped.isEmpty ? currentCombined : stripped
        } else {
            candidate = currentCombined
        }

        committedText = ""
        hypothesisText = ""
        lastInterimSignature = ""

        guard !candidate.isEmpty else { return [] }
        return emitFinal(candidate)
    }

    public func onPauseCommit() -> [SegmenterEvent] {
        let combined = TranscriptTextUtil.joinSegment(prefix: committedText, addition: hypothesisText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combined.isEmpty else { return [] }

        committedText = ""
        hypothesisText = ""
        lastInterimSignature = ""
        return emitFinal(combined)
    }

    private func evaluateAndEmit() -> [SegmenterEvent] {
        var events: [SegmenterEvent] = []
        let combined = TranscriptTextUtil.joinSegment(prefix: committedText, addition: hypothesisText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combined.isEmpty else { return [] }

        if let split = TranscriptTextUtil.splitAtSentenceBoundary(committedText),
           TranscriptTextUtil.weightedLength(split.head) >= minSentenceScore {
            committedText = split.tail
            events.append(contentsOf: emitFinal(split.head))
            hypothesisText = stripRecentFinalized(hypothesisText)
        } else if TranscriptTextUtil.weightedLength(committedText) >= clauseSplitScore,
                  let clause = TranscriptTextUtil.splitAtClauseBoundary(committedText) {
            committedText = clause.tail
            events.append(contentsOf: emitFinal(clause.head))
            hypothesisText = stripRecentFinalized(hypothesisText)
        } else if TranscriptTextUtil.weightedLength(combined) >= hardCapScore {
            if let split = TranscriptTextUtil.splitAtSentenceBoundary(combined)
                ?? TranscriptTextUtil.splitAtClauseBoundary(combined) {
                committedText = split.tail
                hypothesisText = ""
                events.append(contentsOf: emitFinal(split.head))
            } else {
                committedText = ""
                hypothesisText = ""
                events.append(contentsOf: emitFinal(combined))
            }
        }

        if let interim = makeInterimEventIfChanged() {
            events.append(interim)
        }
        return events
    }

    private func makeInterimEventIfChanged() -> SegmenterEvent? {
        let full = TranscriptTextUtil.joinSegment(prefix: committedText, addition: hypothesisText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !full.isEmpty else { return nil }
        let sig = "\(committedText)\u{0}\(hypothesisText)"
        guard sig != lastInterimSignature else { return nil }
        lastInterimSignature = sig
        return .interim(fullText: full, confirmedText: committedText, hypothesisText: hypothesisText)
    }

    private func emitFinal(_ text: String) -> [SegmenterEvent] {
        let stripped = stripRecentFinalized(text)
        guard !stripped.isEmpty else { return [] }
        recentFinalized.append(stripped)
        if recentFinalized.count > 4 {
            recentFinalized.removeFirst()
        }
        lastInterimSignature = ""
        return [.final(text: stripped)]
    }

    private func trimConsumedHypothesis(delta: String) {
        let hyp = hypothesisText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hyp.isEmpty else {
            hypothesisText = ""
            return
        }

        let tailWindow = String(committedText.suffix(120))
        if tailWindow.contains(hyp) {
            hypothesisText = ""
            return
        }

        let exactTrimmed = TranscriptTextUtil.dedupeHypothesis(confirmed: committedText, hypothesis: hyp)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if exactTrimmed.count < hyp.count {
            hypothesisText = exactTrimmed
            return
        }

        let cleanDelta = delta.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanDelta.count >= hyp.count {
            hypothesisText = ""
        }
    }

    private func stripRecentFinalized(_ text: String) -> String {
        var current = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prev in recentFinalized {
            if current.isEmpty { break }
            if current == prev || prev.hasSuffix(current) {
                return ""
            }
            if current.hasPrefix(prev) {
                current = String(current.dropFirst(prev.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                let deduped = TranscriptTextUtil.dedupeHypothesis(confirmed: prev, hypothesis: current)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if deduped.count < current.count {
                    current = deduped
                }
            }
        }
        return current
    }
}
