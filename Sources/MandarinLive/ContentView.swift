import SwiftUI
import Translation
import AppKit

struct ContentView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var selectedTab: StudyTab = .transcript
    @State private var copiedExportNotice: Bool = false
    @State private var showTranslationSettings: Bool = false

    enum StudyTab: String, CaseIterable, Identifiable {
        case transcript = "Live Transcript"
        case saved = "Saved Phrases"
        var id: String { rawValue }
    }

    private var displayedEntries: [TranscriptEntry] {
        switch selectedTab {
        case .transcript:
            return viewModel.entries
        case .saved:
            return viewModel.entries.filter { $0.isSaved }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topControlBar
            Divider()

            if case .available(let release) = viewModel.autoUpdater.state {
                updateAvailableBanner(release)
                Divider()
            } else if case .downloading(let msg) = viewModel.autoUpdater.state {
                updateProgressBanner(msg)
                Divider()
            } else if case .installing(let msg) = viewModel.autoUpdater.state {
                updateProgressBanner(msg)
                Divider()
            }

            if needsPermissionBanner {
                permissionBanner
                Divider()
            }

            if let errorMessage = viewModel.errorMessage {
                errorBanner(errorMessage)
                Divider()
            }

            liveSubtitleStage
            Divider()

            historyToolbar
            Divider()

            historyList
        }
        .frame(minWidth: 760, minHeight: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .translationTask(viewModel.translationConfiguration) { session in
            await viewModel.runTranslationLoop(using: session)
        }
        .sheet(isPresented: $showTranslationSettings) {
            TranslationSettingsView(viewModel: viewModel)
        }
    }

    // MARK: - Top Control Bar

    private var topControlBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                // Start / Stop Listening Button
                Button {
                    viewModel.toggleListening()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: viewModel.isListening ? "stop.circle.fill" : "waveform.circle.fill")
                            .font(.system(size: 16, weight: .semibold))
                        Text(viewModel.isListening ? "Stop Listening" : "Listen to System Audio")
                            .fontWeight(.semibold)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                }
                .buttonStyle(.borderedProminent)
                .tint(viewModel.isListening ? .red : .accentColor)

                // Live Audio Level Meter
                AudioLevelMeter(level: viewModel.audioLevel, isActive: viewModel.isListening)
                    .frame(width: 72, height: 14)
                    .help("Live system audio level")

                // Audio Source Picker
                HStack(spacing: 4) {
                    Picker("Source", selection: Binding(
                        get: { viewModel.selectedSource },
                        set: { viewModel.selectSource($0) }
                    )) {
                        ForEach(viewModel.availableSources) { source in
                            Text(source.name).tag(source)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 190)
                    .help("Choose all system audio or a specific app")

                    Button {
                        Task { await viewModel.refreshSourcesAndPermissions() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Refresh running apps")
                }

                Spacer()

                // Floating Subtitle Overlay Toggle
                Toggle(isOn: $viewModel.showFloatingOverlay) {
                    Label("Floating Subtitles", systemImage: "pip")
                }
                .toggleStyle(.button)
                .help("Show always-on-top subtitle bar over videos")
            }

            // Second row: Language, Pinyin & Learning toggles
            HStack(spacing: 14) {
                Picker("Dialect", selection: $viewModel.dialect) {
                    ForEach(MandarinDialect.allCases) { d in
                        Text(d.shortName).tag(d)
                    }
                }
                .labelsHidden()
                .frame(width: 115)

                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Translate to", selection: $viewModel.targetLanguage) {
                    ForEach(TargetLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .labelsHidden()
                .frame(width: 100)

                Divider().frame(height: 16)

                // Quick Mode Preset Menu
                Menu {
                    Button("Apple Live (Fast · Ollama Asleep)") {
                        viewModel.applyQuickPreset(.appleFastLive)
                    }
                    Button("Recognition Only · No Translation (Ollama Asleep)") {
                        viewModel.applyQuickPreset(.recognitionOnly)
                    }
                    Divider()
                    Button("Qwen3 Recognition Only (No Translation)") {
                        viewModel.applyQuickPreset(.qwenRecognitionOnly)
                    }
                    Button("Qwen3 Recognition + Translation (Single-Pass)") {
                        viewModel.applyQuickPreset(.qwenRecognitionAndTranslation)
                    }
                } label: {
                    Label("Mode", systemImage: "wand.and.stars")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Quickly switch between fast Apple live mode, recognition-only, or local Qwen3 modes")

                // Speech Recognition Engine Selector
                Picker("Speech", selection: Binding(
                    get: { viewModel.speechSettings.engine },
                    set: { viewModel.selectSpeechEngine($0) }
                )) {
                    ForEach(SpeechRecognitionEngine.allCases) { engine in
                        Text(engine.shortName).tag(engine)
                    }
                }
                .labelsHidden()
                .frame(width: 112)
                .help("Sound & speech recognition engine (\(viewModel.speechSettings.engine.displayName))")

                // Translation Service Selector + Settings button
                HStack(spacing: 4) {
                    Picker("Service", selection: Binding(
                        get: { viewModel.translationSettings.primaryProvider },
                        set: { viewModel.selectPrimaryProvider($0) }
                    )) {
                        ForEach(TranslationProvider.allCases) { provider in
                            Text(provider.shortName).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 106)
                    .help("Primary translation service (\(viewModel.activeServiceSummary))")

                    Button {
                        showTranslationSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .buttonStyle(.borderless)
                    .help("Manage local Qwen3 model, speech recognition, translation services, and updates")
                }

                Divider().frame(height: 16)

                Toggle("Pinyin", isOn: $viewModel.showPinyin)
                    .toggleStyle(.checkbox)

                Toggle("Tone Colors", isOn: $viewModel.colorCodeTones)
                    .toggleStyle(.checkbox)
                    .disabled(!viewModel.showPinyin)

                Toggle("Translation", isOn: $viewModel.showTranslation)
                    .toggleStyle(.checkbox)

                Spacer()

                HStack(spacing: 4) {
                    Image(systemName: "textformat.size.smaller")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Slider(value: $viewModel.subtitleFontSize, in: 18...40, step: 2)
                        .frame(width: 82)
                    Image(systemName: "textformat.size.larger")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .help("Adjust Mandarin subtitle font size")
            }
            .font(.callout)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Permissions, Update & Error Banners

    private var needsPermissionBanner: Bool {
        let needsSpeech = viewModel.speechSettings.engine != .localAudioServer && viewModel.speechAuthStatus != .authorized
        return !viewModel.hasScreenRecordingPermission || needsSpeech
    }

    private func updateAvailableBanner(_ release: UpdateReleaseInfo) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(Color.accentColor)
            Text("MandarinLive **v\(release.version)** is available (you have v\(viewModel.autoUpdater.currentVersion)).")
                .font(.caption)
            Spacer()
            Button("Update & Relaunch") {
                Task { await viewModel.autoUpdater.installUpdate(release) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                viewModel.autoUpdater.state = .idle
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.09))
    }

    private func updateProgressBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.06))
    }

    private var permissionBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield")
                .font(.title3)
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text("Permissions needed for system audio & Mandarin transcription")
                    .font(.callout.weight(.semibold))
                Text("No microphone is used. macOS requires Screen & System Audio Recording (to tap desktop audio) and Speech Recognition.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !viewModel.hasScreenRecordingPermission {
                Button("Screen & Audio Settings") {
                    viewModel.openScreenRecordingSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if viewModel.speechAuthStatus != .authorized {
                Button("Allow Speech") {
                    Task {
                        if viewModel.speechAuthStatus == .denied || viewModel.speechAuthStatus == .restricted {
                            viewModel.openSpeechRecognitionSettings()
                        } else {
                            await viewModel.requestSpeechPermission()
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.09))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer()
            Button {
                viewModel.errorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.08))
    }

    // MARK: - Live Subtitle Stage

    private var liveSubtitleStage: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(viewModel.isListening ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 8, height: 8)
                    Text(viewModel.statusText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                // Local Qwen / Ollama status pill
                Button {
                    showTranslationSettings = true
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(viewModel.isOllamaNeeded ? viewModel.qwenManager.status.color : Color.secondary.opacity(0.5))
                            .frame(width: 6, height: 6)
                        Text(
                            !viewModel.isOllamaNeeded
                                ? "Ollama Asleep"
                                : (viewModel.qwenManager.status.isRunning
                                   ? "Qwen · \(viewModel.translationSettings.localLLM.model)"
                                   : viewModel.qwenManager.status.label)
                        )
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(viewModel.isOllamaNeeded && viewModel.qwenManager.status.isRunning
                                  ? Color.green.opacity(0.12)
                                  : Color.secondary.opacity(0.12))
                    )
                    .foregroundStyle(viewModel.isOllamaNeeded && viewModel.qwenManager.status.isRunning ? .green : .secondary)
                }
                .buttonStyle(.plain)
                .help(viewModel.isOllamaNeeded
                      ? "Local Ollama status: \(viewModel.qwenManager.status.label). Click to manage local Qwen models."
                      : "Ollama is kept asleep while not selected. Select a Qwen3 mode to wake it automatically.")

                // Active translation service / fallback status pill
                Button {
                    showTranslationSettings = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: viewModel.lastUsedFallback
                              ? "exclamationmark.arrow.trianglehead.counterclockwise.rotate.90"
                              : viewModel.translationSettings.primaryProvider.systemImage)
                            .font(.caption2)
                        Text(viewModel.lastUsedFallback
                             ? "Fallback: \(viewModel.lastUsedProvider?.shortName ?? "")"
                             : viewModel.activeServiceSummary)
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(viewModel.lastUsedFallback
                                  ? Color.orange.opacity(0.16)
                                  : Color.secondary.opacity(0.12))
                    )
                    .foregroundStyle(viewModel.lastUsedFallback ? .orange : .secondary)
                }
                .buttonStyle(.plain)
                .help(viewModel.lastUsedFallback
                      ? "Primary failed (\(viewModel.lastFallbackReason ?? "error")). Click to configure."
                      : "Active translation service: \(viewModel.activeServiceSummary). Click to configure.")

                if viewModel.showPinyin && viewModel.colorCodeTones {
                    ToneLegendView()
                }
            }

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(
                                viewModel.isListening ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08),
                                lineWidth: 1
                            )
                    )

                VStack(alignment: .leading, spacing: 12) {
                    if !viewModel.liveTokens.isEmpty {
                        RubyMandarinView(
                            tokens: viewModel.liveTokens,
                            fontSize: viewModel.subtitleFontSize,
                            showPinyin: viewModel.showPinyin,
                            colorCodeTones: viewModel.colorCodeTones
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if viewModel.showTranslation && viewModel.translationSettings.primaryProvider != .off {
                            Text(viewModel.liveTranslation.isEmpty ? "Translating…" : viewModel.liveTranslation)
                                .font(.system(size: max(15, viewModel.subtitleFontSize * 0.62), weight: .regular))
                                .foregroundStyle(viewModel.liveTranslation.isEmpty ? .tertiary : .secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else if let latest = viewModel.entries.first {
                        RubyMandarinView(
                            tokens: latest.tokens,
                            fontSize: viewModel.subtitleFontSize,
                            showPinyin: viewModel.showPinyin,
                            colorCodeTones: viewModel.colorCodeTones
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if viewModel.showTranslation && (!latest.translation.isEmpty || viewModel.translationSettings.primaryProvider != .off) {
                            Text(latest.translation.isEmpty ? "Translating…" : latest.translation)
                                .font(.system(size: max(15, viewModel.subtitleFontSize * 0.62), weight: .regular))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "headphones")
                                .font(.system(size: 28))
                                .foregroundStyle(.tertiary)
                            Text("Play any Mandarin video, drama, podcast, or livestream on your Mac")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                            Text("Click \"Listen to System Audio\" above — live Chinese characters, tone-colored Pinyin, and translations will appear here.")
                                .font(.callout)
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                            Button("Try Sample Sentence") {
                                viewModel.addDemoSample()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .padding(.top, 4)
                        }
                        .frame(maxWidth: .infinity, minHeight: 120)
                    }
                }
                .padding(18)
            }
            .frame(minHeight: 145)
        }
        .padding(16)
    }

    // MARK: - History & Saved Phrases

    private var historyToolbar: some View {
        HStack {
            Picker("Tab", selection: $selectedTab) {
                ForEach(StudyTab.allCases) { tab in
                    if tab == .saved {
                        let count = viewModel.entries.filter { $0.isSaved }.count
                        Text("Saved Phrases (\(count))").tag(tab)
                    } else {
                        Text("Live Transcript (\(viewModel.entries.count))").tag(tab)
                    }
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 320)

            Spacer()

            if selectedTab == .saved {
                Button {
                    let tsv = viewModel.exportSavedAsTSV()
                    guard !tsv.isEmpty else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(tsv, forType: .string)
                    copiedExportNotice = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        copiedExportNotice = false
                    }
                } label: {
                    Label(copiedExportNotice ? "Copied TSV!" : "Copy for Anki (TSV)", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.entries.filter { $0.isSaved }.isEmpty)
            } else {
                Button("Test Sample") {
                    viewModel.addDemoSample()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Clear") {
                    viewModel.clearUnsavedTranscript()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.entries.filter { !$0.isSaved }.isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var historyList: some View {
        Group {
            if displayedEntries.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Text(selectedTab == .saved
                         ? "No saved phrases yet — click the star on any sentence to save it for study."
                         : "Spoken Mandarin sentences will be archived here automatically.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(displayedEntries) { entry in
                            TranscriptRowCard(
                                entry: entry,
                                showPinyin: viewModel.showPinyin,
                                colorCodeTones: viewModel.colorCodeTones,
                                showTranslation: viewModel.showTranslation && (viewModel.translationSettings.primaryProvider != .off || !entry.translation.isEmpty),
                                onToggleSave: { viewModel.toggleSave(entry: entry) },
                                onRetranslate: { viewModel.retranslateEntry(entry) },
                                onCopy: { viewModel.copyEntryToClipboard(entry) },
                                onDelete: { viewModel.deleteEntry(entry) }
                            )
                        }
                    }
                    .padding(16)
                }
            }
        }
    }
}

struct TranscriptRowCard: View {
    let entry: TranscriptEntry
    let showPinyin: Bool
    let colorCodeTones: Bool
    let showTranslation: Bool
    let onToggleSave: () -> Void
    let onRetranslate: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.timeStyle = .medium
        return df
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                RubyMandarinView(
                    tokens: entry.tokens,
                    fontSize: 19,
                    showPinyin: showPinyin,
                    colorCodeTones: colorCodeTones
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    Text(Self.timeFormatter.string(from: entry.timestamp))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)

                    Button(action: onToggleSave) {
                        Image(systemName: entry.isSaved ? "star.fill" : "star")
                            .foregroundStyle(entry.isSaved ? .yellow : .secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(entry.isSaved ? "Remove from Saved Phrases" : "Save phrase for study")

                    Button(action: onRetranslate) {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Re-translate with current service")

                    Button(action: onCopy) {
                        Image(systemName: "doc.on.doc")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Copy Chinese, Pinyin, and Translation")

                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Delete entry")
                }
            }

            if showTranslation {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.translation.isEmpty ? "Translating…" : entry.translation)
                        .font(.callout)
                        .foregroundStyle(entry.translation.isEmpty ? .tertiary : .secondary)

                    if let recognizedBy = entry.recognizedBy, !recognizedBy.isEmpty {
                        Text(recognizedBy)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule()
                                    .fill(Color.accentColor.opacity(0.12))
                            )
                            .foregroundStyle(Color.accentColor)
                    }

                    if let translatedBy = entry.translatedBy, !translatedBy.isEmpty {
                        Text(translatedBy)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule()
                                    .fill(translatedBy.contains("Fallback") || translatedBy == "Error"
                                          ? Color.orange.opacity(0.15)
                                          : Color.secondary.opacity(0.12))
                            )
                            .foregroundStyle(translatedBy.contains("Fallback") || translatedBy == "Error" ? .orange : .secondary)
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}

struct AudioLevelMeter: View {
    let level: Float
    let isActive: Bool
    private let barCount = 10

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<barCount, id: \.self) { index in
                let threshold = Float(index) / Float(barCount)
                let filled = isActive && level > threshold
                RoundedRectangle(cornerRadius: 2)
                    .fill(barColor(index: index, filled: filled))
                    .frame(width: 4)
            }
        }
        .animation(.linear(duration: 0.06), value: level)
    }

    private func barColor(index: Int, filled: Bool) -> Color {
        guard filled else { return Color.secondary.opacity(0.18) }
        if index >= 8 { return .red }
        if index >= 6 { return .orange }
        return .green
    }
}
