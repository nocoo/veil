import SwiftUI

public struct SettingsView: View {
    @Bindable private var viewModel: VeilViewModel

    public init(viewModel: VeilViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        TabView {
            modelsTab
                .tabItem {
                    Label("模型与翻译", systemImage: "waveform.and.magnifyingglass")
                }

            appearanceTab
                .tabItem {
                    Label("字幕外观", systemImage: "textformat")
                }

            positionTab
                .tabItem {
                    Label("位置与行为", systemImage: "rectangle.bottomthird.inset.filled")
                }
        }
        .padding(16)
        .frame(width: 580, height: 540)
    }

    private var modelsTab: some View {
        Form {
            Section("Larky Gateway · MAI Realtime 转写") {
                LabeledContent("当前解析来源") {
                    let cfg = viewModel.resolvedLarkyConfig
                    Text("URL: \(cfg.baseUrlSource.displayLabel) · Key: \(cfg.apiKeySource.displayLabel)")
                        .font(.system(size: 11))
                        .foregroundStyle(cfg.isConfigured ? Color.secondary : Color.orange)
                }

                TextField(
                    "Larky Base URL（留空自动读取 veil.env / roso.env）",
                    text: $viewModel.settings.larkyBaseUrl
                )
                .textFieldStyle(.roundedBorder)

                SecureField(
                    "Larky API Key（留空自动读取）",
                    text: $viewModel.settings.larkyApiKey
                )
                .textFieldStyle(.roundedBorder)

                TextField(
                    "Streaming Deployment（留空由 Larky 映射 mai-transcribe-2-streaming）",
                    text: $viewModel.settings.maiStreamingModel
                )
                .textFieldStyle(.roundedBorder)

                HStack {
                    Button {
                        viewModel.probeLarky()
                    } label: {
                        if viewModel.isProbingLarky {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("测试 MAI 连接")
                        }
                    }
                    .disabled(viewModel.isProbingLarky)

                    if let probe = viewModel.larkyProbeResult {
                        Text("\(probe.ok ? "✓" : "✕") \(probe.message) (\(probe.latencyMs)ms)")
                            .font(.system(size: 11))
                            .foregroundStyle(probe.ok ? .green : .red)
                            .lineLimit(2)
                    }
                }
            }

            Section("Magpie · 实时字幕翻译") {
                TextField("Magpie Base URL", text: $viewModel.settings.translationBaseUrl)
                    .textFieldStyle(.roundedBorder)

                TextField("翻译模型（默认 group/coding）", text: $viewModel.settings.translationModel)
                    .textFieldStyle(.roundedBorder)

                SecureField("API Key（默认 magpie）", text: $viewModel.settings.translationApiKey)
                    .textFieldStyle(.roundedBorder)

                Picker("Reasoning Effort", selection: $viewModel.settings.translationReasoningEffort) {
                    ForEach(ReasoningEffort.allCases) { effort in
                        Text(effort.displayName).tag(effort)
                    }
                }

                Picker("目标语言", selection: $viewModel.settings.targetLanguage) {
                    ForEach(TargetLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }

                Toggle("原文已是目标语言时自动跳过翻译", isOn: $viewModel.settings.skipSameLanguage)

                HStack {
                    Button {
                        viewModel.probeMagpie()
                    } label: {
                        if viewModel.isProbingMagpie {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("测试 Magpie 连接")
                        }
                    }
                    .disabled(viewModel.isProbingMagpie)

                    if let probe = viewModel.magpieProbeResult {
                        Text("\(probe.ok ? "✓" : "✕") \(probe.message) (\(probe.latencyMs)ms)")
                            .font(.system(size: 11))
                            .foregroundStyle(probe.ok ? .green : .red)
                            .lineLimit(2)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var appearanceTab: some View {
        VStack(spacing: 12) {
            previewCanvas

            Form {
                Section("预设与布局") {
                    HStack(spacing: 8) {
                        ForEach(SubtitleStylePreset.allCases) { preset in
                            Button(preset.displayName) {
                                viewModel.applyPreset(preset)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    Picker("显示模式", selection: $viewModel.settings.style.displayMode) {
                        ForEach(SubtitleDisplayMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    Stepper(
                        "最多显示句数：\(viewModel.settings.style.maxVisibleLines) 句",
                        value: $viewModel.settings.style.maxVisibleLines,
                        in: 1...3
                    )
                }

                Section("字体与色彩") {
                    Picker("字体", selection: $viewModel.settings.style.fontFamily) {
                        ForEach(SubtitleFontFamily.allCases) { family in
                            Text(family.displayName).tag(family)
                        }
                    }

                    Picker("字重", selection: $viewModel.settings.style.fontWeight) {
                        ForEach(SubtitleFontWeight.allCases) { weight in
                            Text(weight.displayName).tag(weight)
                        }
                    }

                    LabeledContent("译文字号 (\(Int(viewModel.settings.style.translationFontSize)) pt)") {
                        Slider(value: $viewModel.settings.style.translationFontSize, in: 14...56, step: 1)
                    }

                    LabeledContent("原文字号 (\(Int(viewModel.settings.style.sourceFontSize)) pt)") {
                        Slider(value: $viewModel.settings.style.sourceFontSize, in: 10...36, step: 1)
                    }

                    ColorPicker("译文颜色", selection: rgbaBinding(\.translationColor), supportsOpacity: true)
                    ColorPicker("原文颜色", selection: rgbaBinding(\.sourceColor), supportsOpacity: true)
                }

                Section("背景与边距") {
                    ColorPicker("背景颜色与透明度", selection: rgbaBinding(\.backgroundColor), supportsOpacity: true)

                    LabeledContent("圆角 (\(Int(viewModel.settings.style.backgroundCornerRadius)) pt)") {
                        Slider(value: $viewModel.settings.style.backgroundCornerRadius, in: 0...32, step: 1)
                    }

                    LabeledContent("水平内边距 (\(Int(viewModel.settings.style.horizontalPadding)) pt)") {
                        Slider(value: $viewModel.settings.style.horizontalPadding, in: 4...44, step: 2)
                    }

                    LabeledContent("垂直内边距 (\(Int(viewModel.settings.style.verticalPadding)) pt)") {
                        Slider(value: $viewModel.settings.style.verticalPadding, in: 4...28, step: 2)
                    }
                }

                Section("阴影与描边") {
                    Toggle("文字阴影", isOn: $viewModel.settings.style.shadowEnabled)
                    if viewModel.settings.style.shadowEnabled {
                        ColorPicker("阴影颜色", selection: rgbaBinding(\.shadowColor), supportsOpacity: true)
                        LabeledContent("阴影半径 (\(Int(viewModel.settings.style.shadowRadius)))") {
                            Slider(value: $viewModel.settings.style.shadowRadius, in: 0...24, step: 1)
                        }
                        LabeledContent("垂直偏移 (\(Int(viewModel.settings.style.shadowOffsetY)))") {
                            Slider(value: $viewModel.settings.style.shadowOffsetY, in: -10...10, step: 1)
                        }
                    }

                    Toggle("文字描边", isOn: $viewModel.settings.style.outlineEnabled)
                    if viewModel.settings.style.outlineEnabled {
                        ColorPicker("描边颜色", selection: rgbaBinding(\.outlineColor), supportsOpacity: true)
                        LabeledContent("描边粗细 (\(String(format: "%.1f", viewModel.settings.style.outlineWidth)))") {
                            Slider(value: $viewModel.settings.style.outlineWidth, in: 0.5...4.0, step: 0.25)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    private var previewCanvas: some View {
        let style = viewModel.settings.style
        return ZStack {
            LinearGradient(
                colors: [Color(red: 0.12, green: 0.22, blue: 0.34), Color(red: 0.25, green: 0.16, blue: 0.24)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 3) {
                if style.displayMode != .sourceOnly {
                    previewText(
                        "实时中文翻译字幕预览效果",
                        size: min(26, style.translationFontSize),
                        weight: style.fontWeight.swiftUIWeight,
                        color: style.translationColor.swiftUIColor,
                        style: style
                    )
                }
                if style.displayMode != .translationOnly {
                    previewText(
                        "Live streaming caption preview over any window.",
                        size: min(16, style.sourceFontSize),
                        weight: .regular,
                        color: style.sourceColor.swiftUIColor,
                        style: style
                    )
                }
            }
            .padding(.horizontal, style.horizontalPadding)
            .padding(.vertical, style.verticalPadding)
            .background(
                RoundedRectangle(cornerRadius: style.backgroundCornerRadius, style: .continuous)
                    .fill(style.backgroundColor.swiftUIColor)
            )
        }
        .frame(height: 108)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var positionTab: some View {
        Form {
            Section("屏幕位置与尺寸") {
                Picker("固定显示屏幕", selection: $viewModel.settings.style.preferredScreenName) {
                    Text("主屏幕（默认固定）").tag("")
                    ForEach(viewModel.availableScreenNames, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }

                HStack {
                    Button(viewModel.isEditingLayout ? "完成屏幕上拖动调整" : "在屏幕上拖动调整位置") {
                        viewModel.toggleLayoutEditing()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("重置到底部居中") {
                        viewModel.resetLayoutPosition()
                    }
                }

                LabeledContent("最大宽度 (\(Int(viewModel.settings.style.maxWidthRatio * 100))%)") {
                    Slider(value: $viewModel.settings.style.maxWidthRatio, in: 0.28...0.95, step: 0.02)
                }

                LabeledContent("距底部高度 (\(Int(viewModel.settings.style.bottomOffsetRatio * 100))%)") {
                    Slider(value: $viewModel.settings.style.bottomOffsetRatio, in: 0.0...0.85, step: 0.01)
                }

                LabeledContent("水平偏移 (\(Int(viewModel.settings.style.horizontalOffsetRatio * 100))%)") {
                    Slider(value: $viewModel.settings.style.horizontalOffsetRatio, in: -0.42...0.42, step: 0.01)
                }
            }

            Section("静音与淡出行为") {
                let fadeSec = viewModel.settings.style.fadeOutDelaySeconds
                LabeledContent("无新字幕自动淡出 (\(fadeSec == 0 ? "常驻" : "\(Int(fadeSec)) 秒"))") {
                    Slider(value: $viewModel.settings.style.fadeOutDelaySeconds, in: 0...30, step: 1)
                }

                LabeledContent("静音自动断开 MAI (\(Int(viewModel.settings.idleDisconnectSeconds)) 秒)") {
                    Slider(value: $viewModel.settings.idleDisconnectSeconds, in: 5...60, step: 5)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func previewText(
        _ text: String,
        size: Double,
        weight: Font.Weight,
        color: Color,
        style: SubtitleStyle
    ) -> some View {
        let font = Font.system(size: size, weight: weight, design: style.fontFamily.swiftUIDesign)
        Group {
            if style.outlineEnabled {
                let w = style.outlineWidth
                ZStack {
                    ForEach([-w, w], id: \.self) { dx in
                        Text(text).font(font).foregroundStyle(style.outlineColor.swiftUIColor).offset(x: dx, y: 0)
                    }
                    ForEach([-w, w], id: \.self) { dy in
                        Text(text).font(font).foregroundStyle(style.outlineColor.swiftUIColor).offset(x: 0, y: dy)
                    }
                    Text(text).font(font).foregroundStyle(color)
                }
            } else {
                Text(text).font(font).foregroundStyle(color)
            }
        }
        .shadow(
            color: style.shadowEnabled ? style.shadowColor.swiftUIColor : .clear,
            radius: style.shadowEnabled ? style.shadowRadius : 0,
            x: style.shadowEnabled ? style.shadowOffsetX : 0,
            y: style.shadowEnabled ? style.shadowOffsetY : 0
        )
    }

    private func rgbaBinding(_ keyPath: WritableKeyPath<SubtitleStyle, RGBAColor>) -> Binding<Color> {
        Binding<Color>(
            get: { viewModel.settings.style[keyPath: keyPath].swiftUIColor },
            set: { viewModel.settings.style[keyPath: keyPath] = RGBAColor(swiftUIColor: $0) }
        )
    }
}
