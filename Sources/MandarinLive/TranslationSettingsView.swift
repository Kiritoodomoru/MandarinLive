import SwiftUI

struct TranslationSettingsView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var draft: TranslationSettings
    @State private var revealAIKey: Bool = false
    @State private var revealLocalKey: Bool = false

    // Model discovery state for Local LLM
    @State private var discoveredLocalModels: [String] = []
    @State private var isFetchingModels: Bool = false
    @State private var fetchModelsMessage: String?

    // Connection test state
    @State private var isTesting: Bool = false
    @State private var testStatusMessage: String?
    @State private var testStatusIsError: Bool = false
    @State private var testResultText: String?

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        _draft = State(initialValue: viewModel.translationSettings)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Translation Services")
                        .font(.title3.weight(.semibold))
                    Text("Choose Apple Translation, a cloud AI API, or a Local LLM — with automatic fallback.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(.bar)

            Divider()

            // Settings Form
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    routingSection
                    aiAPISection
                    localLLMSection
                    promptAndBehaviorSection
                    testSection
                }
                .padding(20)
            }

            Divider()

            // Footer Buttons
            HStack {
                Button("Reset Defaults") {
                    draft = TranslationSettings()
                    testStatusMessage = nil
                    testResultText = nil
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save Settings") {
                    viewModel.translationSettings = draft
                    viewModel.lastUsedFallback = false
                    viewModel.lastFallbackReason = nil
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .frame(width: 600, height: 640)
    }

    // MARK: - Section 1: Routing & Fallback

    private var routingSection: some View {
        settingsCard(title: "Primary & Fallback Routing", icon: "arrow.triangle.branch") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Primary Service")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker("Primary Service", selection: $draft.primaryProvider) {
                            ForEach(TranslationProvider.allCases) { provider in
                                Label(provider.displayName, systemImage: provider.systemImage)
                                    .tag(provider)
                            }
                        }
                        .labelsHidden()
                        .onChange(of: draft.primaryProvider) { _, newValue in
                            if draft.fallbackProvider.asProvider == newValue {
                                draft.fallbackProvider = (newValue == .apple) ? .none : .apple
                            }
                        }
                    }

                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                        .padding(.top, 16)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Fallback Service (if Primary fails)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker("Fallback Service", selection: $draft.fallbackProvider) {
                            ForEach(FallbackProvider.allCases) { fb in
                                if fb.asProvider != draft.primaryProvider {
                                    Text(fb.displayName).tag(fb)
                                }
                            }
                        }
                        .labelsHidden()
                    }
                }

                if let fb = draft.effectiveFallback {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.shield")
                            .foregroundStyle(.green)
                            .font(.caption)
                        Text("If **\(draft.primaryProvider.displayName)** times out, is offline, or returns an error, MandarinLive will automatically fall back to **\(fb.displayName)**.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                            .font(.caption)
                        Text("No fallback selected. Translation errors from \(draft.primaryProvider.displayName) will be shown directly.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Section 2: AI API Configuration

    private var aiAPISection: some View {
        let isActive = draft.primaryProvider == .aiAPI || draft.effectiveFallback == .aiAPI
        return settingsCard(
            title: "AI API Configuration",
            icon: "cloud",
            badge: isActive ? (draft.primaryProvider == .aiAPI ? "Primary" : "Fallback") : nil
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Provider Preset")
                        .font(.caption.weight(.medium))
                        .frame(width: 110, alignment: .leading)
                    Picker("Preset", selection: $draft.aiAPI.preset) {
                        ForEach(AIAPIPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: draft.aiAPI.preset) { oldPreset, newPreset in
                        if draft.aiAPI.baseURL.isEmpty || draft.aiAPI.baseURL == oldPreset.defaultBaseURL {
                            draft.aiAPI.baseURL = newPreset.defaultBaseURL
                        }
                        if draft.aiAPI.model.isEmpty || draft.aiAPI.model == oldPreset.defaultModel {
                            draft.aiAPI.model = newPreset.defaultModel
                        }
                    }
                }

                HStack {
                    Text("Base URL")
                        .font(.caption.weight(.medium))
                        .frame(width: 110, alignment: .leading)
                    TextField("https://api.openai.com/v1", text: $draft.aiAPI.baseURL)
                        .textFieldStyle(.roundedBorder)
                }

                HStack {
                    Text("Model")
                        .font(.caption.weight(.medium))
                        .frame(width: 110, alignment: .leading)
                    TextField("gpt-4o-mini", text: $draft.aiAPI.model)
                        .textFieldStyle(.roundedBorder)
                }

                HStack {
                    Text("API Key")
                        .font(.caption.weight(.medium))
                        .frame(width: 110, alignment: .leading)
                    Group {
                        if revealAIKey {
                            TextField("sk-...", text: $draft.aiAPI.apiKey)
                        } else {
                            SecureField("sk-...", text: $draft.aiAPI.apiKey)
                        }
                    }
                    .textFieldStyle(.roundedBorder)

                    Button {
                        revealAIKey.toggle()
                    } label: {
                        Image(systemName: revealAIKey ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(revealAIKey ? "Hide API key" : "Show API key")
                }

                Text("Stored locally in ~/Library/Application Support/MandarinLive/translation_settings.json (owner-only permissions).")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - Section 3: Local LLM Configuration

    private var localLLMSection: some View {
        let isActive = draft.primaryProvider == .localLLM || draft.effectiveFallback == .localLLM
        return settingsCard(
            title: "Local LLM Configuration",
            icon: "desktopcomputer",
            badge: isActive ? (draft.primaryProvider == .localLLM ? "Primary" : "Fallback") : nil
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Server Preset")
                        .font(.caption.weight(.medium))
                        .frame(width: 110, alignment: .leading)
                    Picker("Local Preset", selection: $draft.localLLM.preset) {
                        ForEach(LocalLLMPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: draft.localLLM.preset) { oldPreset, newPreset in
                        if draft.localLLM.baseURL.isEmpty || draft.localLLM.baseURL == oldPreset.defaultBaseURL {
                            draft.localLLM.baseURL = newPreset.defaultBaseURL
                        }
                        if draft.localLLM.model.isEmpty || draft.localLLM.model == oldPreset.defaultModel {
                            draft.localLLM.model = newPreset.defaultModel
                        }
                    }
                }

                HStack {
                    Text("Base URL")
                        .font(.caption.weight(.medium))
                        .frame(width: 110, alignment: .leading)
                    TextField("http://localhost:11434/v1", text: $draft.localLLM.baseURL)
                        .textFieldStyle(.roundedBorder)
                }

                HStack {
                    Text("Model")
                        .font(.caption.weight(.medium))
                        .frame(width: 110, alignment: .leading)
                    TextField("qwen2.5:7b", text: $draft.localLLM.model)
                        .textFieldStyle(.roundedBorder)

                    if !discoveredLocalModels.isEmpty {
                        Menu {
                            ForEach(discoveredLocalModels, id: \.self) { modelName in
                                Button(modelName) {
                                    draft.localLLM.model = modelName
                                }
                            }
                        } label: {
                            Label("Pick", systemImage: "chevron.down.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }

                    Button {
                        fetchLocalModels()
                    } label: {
                        if isFetchingModels {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Fetch Models")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isFetchingModels)
                }

                if let msg = fetchModelsMessage {
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 118)
                }

                HStack {
                    Text("API Key (opt.)")
                        .font(.caption.weight(.medium))
                        .frame(width: 110, alignment: .leading)
                    Group {
                        if revealLocalKey {
                            TextField("Optional", text: $draft.localLLM.apiKey)
                        } else {
                            SecureField("Optional", text: $draft.localLLM.apiKey)
                        }
                    }
                    .textFieldStyle(.roundedBorder)

                    Button {
                        revealLocalKey.toggle()
                    } label: {
                        Image(systemName: revealLocalKey ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    // MARK: - Section 4: Prompt & Behavior

    private var promptAndBehaviorSection: some View {
        settingsCard(title: "Behavior & Prompt", icon: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Translate live partial captions when using AI API / Local LLM", isOn: $draft.translateLivePartialsForLLM)
                    .toggleStyle(.checkbox)
                Text("When unchecked, AI API and Local LLM only translate finalized sentences (faster and saves API tokens). Apple Translation always translates live partials.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack {
                    Text("Request Timeout")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Text("\(Int(draft.requestTimeoutSeconds))s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Slider(value: $draft.requestTimeoutSeconds, in: 5...60, step: 1)
                        .frame(width: 180)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Custom System Prompt (optional)")
                        .font(.caption.weight(.medium))
                    TextField(
                        "Leave blank for default concise subtitle translation prompt. Supports {source} and {target}.",
                        text: $draft.customSystemPrompt,
                        axis: .vertical
                    )
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    // MARK: - Section 5: Test Connection

    private var testSection: some View {
        settingsCard(title: "Test Translation", icon: "bolt.horizontal.circle") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Sample: 「你好，今天的天氣真不錯！」")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        runConnectionTest()
                    } label: {
                        HStack(spacing: 6) {
                            if isTesting {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.caption2)
                            }
                            Text(isTesting ? "Testing…" : "Test Primary & Fallback")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isTesting)
                }

                if let status = testStatusMessage {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: testStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(testStatusIsError ? .red : .green)
                            .font(.caption)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(status)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(testStatusIsError ? .red : .primary)
                            if let result = testResultText, !result.isEmpty {
                                Text(result)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(testStatusIsError ? Color.red.opacity(0.08) : Color.green.opacity(0.08))
                    )
                }
            }
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private func settingsCard<Content: View>(
        title: String,
        icon: String,
        badge: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .foregroundStyle(Color.accentColor)
                    .font(.callout)
                Text(title)
                    .font(.callout.weight(.semibold))
                if let badge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        .foregroundStyle(Color.accentColor)
                }
            }

            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func fetchLocalModels() {
        isFetchingModels = true
        fetchModelsMessage = nil
        let baseURL = draft.localLLM.baseURL
        let apiKey = draft.localLLM.apiKey
        Task {
            do {
                let models = try await TranslationRouter.fetchLocalModels(baseURL: baseURL, apiKey: apiKey)
                await MainActor.run {
                    discoveredLocalModels = models
                    if models.isEmpty {
                        fetchModelsMessage = "Connected, but no models were returned."
                    } else {
                        fetchModelsMessage = "Found \(models.count) local model(s)."
                        if !models.contains(draft.localLLM.model), let first = models.first {
                            draft.localLLM.model = first
                        }
                    }
                    isFetchingModels = false
                }
            } catch {
                await MainActor.run {
                    fetchModelsMessage = "Could not reach server: \(error.localizedDescription)"
                    isFetchingModels = false
                }
            }
        }
    }

    private func runConnectionTest() {
        isTesting = true
        testStatusMessage = nil
        testResultText = nil
        let testDraft = draft
        Task {
            let result = await viewModel.testTranslation(using: testDraft)
            await MainActor.run {
                isTesting = false
                switch result {
                case .success(let outcome):
                    testStatusIsError = false
                    if outcome.usedFallback {
                        let reason = outcome.primaryErrorDescription ?? "Primary failed"
                        testStatusMessage = "Fallback succeeded via \(outcome.usedProvider.displayName) in \(outcome.latencyMs) ms (Primary failed: \(reason))"
                    } else {
                        testStatusMessage = "Success via \(outcome.usedProvider.displayName) in \(outcome.latencyMs) ms"
                    }
                    testResultText = outcome.translatedText
                case .failure(let error):
                    testStatusIsError = true
                    testStatusMessage = error.localizedDescription
                    testResultText = nil
                }
            }
        }
    }
}
