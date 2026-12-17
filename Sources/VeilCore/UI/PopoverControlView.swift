import SwiftUI

public struct PopoverControlView: View {
    @Bindable private var viewModel: VeilViewModel
    private let onOpenSettings: () -> Void
    private let onStartLayoutEditing: () -> Void
    private let onQuit: () -> Void

    public init(
        viewModel: VeilViewModel,
        onOpenSettings: @escaping () -> Void,
        onStartLayoutEditing: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.onOpenSettings = onOpenSettings
        self.onStartLayoutEditing = onStartLayoutEditing
        self.onQuit = onQuit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerRow
            statusCard
            snoozeSection
            Divider()
            quickStyleSection
            Divider()
            footerActions
        }
        .padding(16)
        .frame(width: 328)
    }

    private var headerRow: some View {
        HStack {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 9, height: 9)
                Text("Veil")
                    .font(.system(size: 15, weight: .semibold))
                Text("实时翻译字幕")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { viewModel.settings.isEnabled },
                set: { viewModel.settings.isEnabled = $0 }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: viewModel.menuBarSymbolName)
                    .font(.system(size: 12))
                    .foregroundStyle(statusDotColor)
                Text(viewModel.phase.statusTitle)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(2)
            }

            if !viewModel.activeDeviceName.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("当前输出：\(viewModel.activeDeviceName)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if case .permissionRequired = viewModel.phase {
                VStack(alignment: .leading, spacing: 6) {
                    Text("请在「系统设置 → 隐私与安全性 → 录屏与系统录音」中开启 Veil（与 Lyre 相同的 ScreenCaptureKit 权限），开启后点重试。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("打开录屏与系统录音设置") {
                            viewModel.openSystemAudioPrivacySettings()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("重新检测") {
                            viewModel.retryPermissionCheck()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.top, 2)
            }

            if !viewModel.resolvedLarkyConfig.isConfigured {
                HStack(spacing: 6) {
                    Image(systemName: "key.slash")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text("未检测到 Larky MAI 凭证，请点击下方「设置」配置")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private var snoozeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Snooze 暂停", systemImage: "moon.zzz")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if viewModel.snoozeState.isSnoozed, let rem = viewModel.snoozeRemainingLabel {
                    Text("剩余 \(rem)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.orange)
                }
            }

            if viewModel.snoozeState.isSnoozed {
                Button {
                    viewModel.resumeFromSnooze()
                } label: {
                    Label("立即恢复字幕监听", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                HStack(spacing: 6) {
                    snoozeButton("5m", .fiveMinutes)
                    snoozeButton("15m", .fifteenMinutes)
                    snoozeButton("30m", .thirtyMinutes)
                    snoozeButton("1h", .oneHour)
                    snoozeButton("手动", .untilResumed)
                }
            }
        }
    }

    private func snoozeButton(_ title: String, _ duration: SnoozeDuration) -> some View {
        Button(title) {
            viewModel.snooze(for: duration)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .frame(maxWidth: .infinity)
        .disabled(!viewModel.settings.isEnabled)
    }

    private var quickStyleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("目标语言")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $viewModel.settings.targetLanguage) {
                    ForEach(TargetLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 140)
            }

            HStack {
                Text("显示模式")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $viewModel.settings.style.displayMode) {
                    ForEach(SubtitleDisplayMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 140)
            }

            if viewModel.availableScreenNames.count > 1 {
                HStack {
                    Text("显示屏幕")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $viewModel.settings.style.preferredScreenName) {
                        Text("主屏幕（固定）").tag("")
                        ForEach(viewModel.availableScreenNames, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 140)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("字号")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(viewModel.settings.style.translationFontSize)) pt")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Slider(value: $viewModel.settings.style.translationFontSize, in: 14...52, step: 1)
                    .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("背景不透明度")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(viewModel.settings.style.backgroundColor.alpha * 100))%")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Slider(value: $viewModel.settings.style.backgroundColor.alpha, in: 0...0.95, step: 0.05)
                    .controlSize(.small)
            }

            HStack(spacing: 6) {
                ForEach(SubtitleStylePreset.allCases) { preset in
                    Button(preset.displayName) {
                        viewModel.applyPreset(preset)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
    }

    private var footerActions: some View {
        VStack(spacing: 8) {
            Button {
                onStartLayoutEditing()
            } label: {
                Label(
                    viewModel.isEditingLayout ? "完成字幕位置调整" : "调整字幕位置与大小",
                    systemImage: "viewfinder"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)

            HStack {
                Button {
                    onOpenSettings()
                } label: {
                    Label("完整设置…", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))

                Spacer()

                if !viewModel.finalEntries.isEmpty || viewModel.activeInterim != nil {
                    Button("清空字幕") {
                        viewModel.clearSubtitles()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }

                Button("退出") {
                    onQuit()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
        }
    }

    private var statusDotColor: Color {
        switch viewModel.phase {
        case .disabled: return .gray
        case .snoozed: return .orange
        case .idle: return .secondary
        case .listening: return .blue
        case .connecting: return .yellow
        case .streaming: return .green
        case .permissionRequired, .error: return .red
        }
    }
}
