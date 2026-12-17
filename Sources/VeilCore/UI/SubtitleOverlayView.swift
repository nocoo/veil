import SwiftUI

public struct SubtitleOverlayView: View {
    @Bindable private var viewModel: VeilViewModel
    private let maxContentWidth: CGFloat

    public init(viewModel: VeilViewModel, maxContentWidth: CGFloat) {
        self.viewModel = viewModel
        self.maxContentWidth = maxContentWidth
    }

    public var body: some View {
        let style = viewModel.settings.style
        let entries = viewModel.displayEntries

        VStack(spacing: 8) {
            if viewModel.isEditingLayout {
                layoutToolbar
            }

            if !entries.isEmpty {
                VStack(spacing: 6) {
                    ForEach(entries) { entry in
                        subtitleBlock(entry: entry, style: style)
                    }
                }
                .padding(.horizontal, style.horizontalPadding)
                .padding(.vertical, style.verticalPadding)
                .frame(maxWidth: maxContentWidth)
                .background(
                    RoundedRectangle(cornerRadius: style.backgroundCornerRadius, style: .continuous)
                        .fill(style.backgroundColor.swiftUIColor)
                )
                .overlay {
                    if viewModel.isEditingLayout {
                        RoundedRectangle(cornerRadius: style.backgroundCornerRadius, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.9), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    }
                }
            }
        }
        .padding(viewModel.isEditingLayout ? 10 : 4)
        .frame(width: maxContentWidth + 24, alignment: .bottom)
        .fixedSize(horizontal: false, vertical: true)
        .animation(.easeOut(duration: 0.16), value: entries)
    }

    private var layoutToolbar: some View {
        HStack(spacing: 10) {
            Label("拖动移动字幕位置", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)

            Divider()
                .frame(height: 14)
                .overlay(Color.white.opacity(0.3))

            Button {
                viewModel.adjustWidthRatio(by: -0.05)
            } label: {
                Image(systemName: "arrow.right.and.line.vertical.and.arrow.left")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .help("收窄字幕最大宽度")

            Text("\(Int(viewModel.settings.style.maxWidthRatio * 100))%")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 34)

            Button {
                viewModel.adjustWidthRatio(by: 0.05)
            } label: {
                Image(systemName: "arrow.left.and.line.vertical.and.arrow.right")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .help("加宽字幕最大宽度")

            Divider()
                .frame(height: 14)
                .overlay(Color.white.opacity(0.3))

            Button("重置居中") {
                viewModel.resetLayoutPosition()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))

            Button("完成") {
                viewModel.finishLayoutEditing()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(Color.black.opacity(0.82))
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func subtitleBlock(entry: SubtitleEntry, style: SubtitleStyle) -> some View {
        VStack(spacing: 3) {
            switch style.displayMode {
            case .bilingual:
                if entry.isFinal {
                    styledText(
                        entry.primaryDisplayText,
                        size: style.translationFontSize,
                        weight: style.fontWeight.swiftUIWeight,
                        color: style.translationColor.swiftUIColor,
                        style: style,
                        dimmed: entry.isTranslating && (entry.translatedText?.isEmpty ?? true)
                    )
                    if !entry.skippedTranslation, let translated = entry.translatedText, !translated.isEmpty {
                        styledText(
                            entry.sourceText,
                            size: style.sourceFontSize,
                            weight: .regular,
                            color: style.sourceColor.swiftUIColor,
                            style: style,
                            dimmed: false
                        )
                    }
                } else {
                    styledText(
                        entry.sourceText,
                        size: style.sourceFontSize,
                        weight: .regular,
                        color: style.sourceColor.swiftUIColor,
                        style: style,
                        dimmed: true
                    )
                }

            case .translationOnly:
                if entry.isFinal {
                    styledText(
                        entry.primaryDisplayText,
                        size: style.translationFontSize,
                        weight: style.fontWeight.swiftUIWeight,
                        color: style.translationColor.swiftUIColor,
                        style: style,
                        dimmed: entry.isTranslating && (entry.translatedText?.isEmpty ?? true)
                    )
                } else {
                    styledText(
                        entry.sourceText,
                        size: max(14, style.translationFontSize * 0.8),
                        weight: .regular,
                        color: style.sourceColor.swiftUIColor,
                        style: style,
                        dimmed: true
                    )
                }

            case .sourceOnly:
                styledText(
                    entry.sourceText,
                    size: style.translationFontSize,
                    weight: style.fontWeight.swiftUIWeight,
                    color: style.translationColor.swiftUIColor,
                    style: style,
                    dimmed: !entry.isFinal
                )
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func styledText(
        _ text: String,
        size: Double,
        weight: Font.Weight,
        color: Color,
        style: SubtitleStyle,
        dimmed: Bool
    ) -> some View {
        let baseFont = Font.system(size: size, weight: weight, design: style.fontFamily.swiftUIDesign)
        let core = Text(text)
            .font(baseFont)
            .foregroundStyle(color.opacity(dimmed ? 0.72 : 1.0))
            .lineLimit(4)
            .truncationMode(.head)
            .fixedSize(horizontal: false, vertical: true)

        Group {
            if style.outlineEnabled {
                ZStack {
                    outlineLayer(text: text, font: baseFont, style: style)
                    core
                }
            } else {
                core
            }
        }
        .shadow(
            color: style.shadowEnabled ? style.shadowColor.swiftUIColor : .clear,
            radius: style.shadowEnabled ? style.shadowRadius : 0,
            x: style.shadowEnabled ? style.shadowOffsetX : 0,
            y: style.shadowEnabled ? style.shadowOffsetY : 0
        )
    }

    private func outlineLayer(text: String, font: Font, style: SubtitleStyle) -> some View {
        let w = style.outlineWidth
        let outlineColor = style.outlineColor.swiftUIColor
        let offsets: [(CGFloat, CGFloat)] = [
            (-w, 0), (w, 0), (0, -w), (0, w),
            (-w * 0.7, -w * 0.7), (w * 0.7, -w * 0.7),
            (-w * 0.7, w * 0.7), (w * 0.7, w * 0.7),
        ]
        return ZStack {
            ForEach(0..<offsets.count, id: \.self) { idx in
                Text(text)
                    .font(font)
                    .foregroundStyle(outlineColor)
                    .lineLimit(4)
                    .truncationMode(.head)
                    .fixedSize(horizontal: false, vertical: true)
                    .offset(x: offsets[idx].0, y: offsets[idx].1)
            }
        }
    }
}
