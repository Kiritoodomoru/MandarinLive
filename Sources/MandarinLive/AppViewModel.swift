import Foundation
import SwiftUI
import Speech
import Translation
import AppKit
import Combine

@MainActor
final class AppViewModel: ObservableObject {
    // MARK: - Capture & Recognition State
    @Published var isListening: Bool = false
    @Published var audioLevel: Float = 0
    @Published var statusText: String = "Ready — Play any Mandarin video or audio and click Start"
    @Published var errorMessage: String?

    // MARK: - Live Subtitle State
    @Published var liveChinese: String = ""
    @Published var liveTokens: [AnnotatedToken] = []
    @Published var liveTranslation: String = ""

    // MARK: - Transcript & Vocabulary History
    @Published var entries: [TranscriptEntry] = []

    // MARK: - Settings
    @Published var availableSources: [AudioSourceApp] = [.allSystemAudio]
    @Published var selectedSource: AudioSourceApp = .allSystemAudio
    @Published var dialect: MandarinDialect = .traditional {
        didSet {
            guard dialect != oldValue else { return }
            rebuildTranslationConfiguration()
            if isListening {
                restartRecognitionOnly()
            }
        }
    }
    @Published var targetLanguage: TargetLanguage = .english {
        didSet {
            guard targetLanguage != oldValue else { return }
            rebuildTranslationConfiguration()
        }
    }
    @Published var preferOnDeviceSpeech: Bool = true
    @Published var showPinyin: Bool = true
    @Published var colorCodeTones: Bool = true
    @Published var showTranslation: Bool = true
    @Published var subtitleFontSize: Double = 26
    @Published var showFloatingOverlay: Bool = false {
        didSet {
            onToggleFloatingOverlay?(showFloatingOverlay)
        }
    }

    // MARK: - Permissions & Translation Session
    @Published var speechAuthStatus: SFSpeechRecognizerAuthorizationStatus = .notDetermined
    @Published var hasScreenRecordingPermission: Bool = false
    @Published var translationConfiguration: TranslationSession.Configuration?
    @Published var translationReady: Bool = false

    // MARK: - Translation, Speech & Local Model Management
    @Published var translationSettings: TranslationSettings = TranslationSettings.load() {
        didSet {
            guard translationSettings != oldValue else { return }
            translationSettings.save()
            if translationSettings.primaryProvider == .off {
                liveTranslation = ""
            }
            Task { await syncOllamaLifecycle() }
        }
    }
    @Published var speechSettings: SpeechRecognitionSettings = SpeechRecognitionSettings.load() {
        didSet {
            guard speechSettings != oldValue else { return }
            activeSpeechEngine = speechSettings.engine
            speechSettings.save()
            if isListening && speechSettings.engine != oldValue.engine {
                restartRecognitionOnly()
            }
            Task { await syncOllamaLifecycle() }
        }
    }
    @Published var lastUsedProvider: TranslationProvider?
    @Published var lastUsedFallback: Bool = false
    @Published var lastFallbackReason: String?

    let qwenManager = LocalQwenManager()
    let autoUpdater = AutoUpdater()

    // MARK: - Private Services
    private let audioCapture = SystemAudioCapture()
    private let speechRecognizer = MandarinSpeechRecognizer()
    private let localAudioRecognizer = LocalAudioServerRecognizer()
    private let appleTranslationBridge = AppleTranslationBridge()
    private lazy var translationRouter = TranslationRouter(appleBridge: appleTranslationBridge)
    private var cancellables = Set<AnyCancellable>()
    nonisolated(unsafe) private var activeSpeechEngine: SpeechRecognitionEngine = .appleWithLocalQwen

    private struct TranslationJob {
        let entryID: UUID? // nil = live partial caption
        let text: String
    }

    private var translationContinuation: AsyncStream<TranslationJob>.Continuation?
    private var translationWorkerTask: Task<Void, Never>?
    private var liveTranslateDebounceTask: Task<Void, Never>?
    private var lastLiveTranslatedText: String = ""

    private let savedEntriesURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("MandarinLive", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("saved_phrases.json")
    }()

    var onToggleFloatingOverlay: ((Bool) -> Void)?

    init() {
        speechAuthStatus = MandarinSpeechRecognizer.authorizationStatus()
        activeSpeechEngine = speechSettings.engine
        loadSavedPhrases()
        wireCallbacks()
        startTranslationWorker()
        rebuildTranslationConfiguration()

        // Forward nested ObservableObject updates so views refresh seamlessly
        qwenManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        autoUpdater.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Ensure Ollama is shut down cleanly and synchronously when MandarinLive quits
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.qwenManager.shutdownOllamaOnAppQuit()
            }
        }

        Task {
            await refreshSourcesAndPermissions()
            await bootstrapLocalQwen()
        }
        autoUpdater.scheduleLaunchCheckIfEnabled()
    }

    /// True only when the user has actively selected Ollama/Qwen3 for speech recognition or translation.
    var isOllamaNeeded: Bool {
        let translationUsesOllama = (translationSettings.primaryProvider == .localLLM
            || translationSettings.effectiveFallback == .localLLM)
            && translationSettings.localLLM.preset == .ollama
        let speechUsesQwen = (speechSettings.engine == .appleWithLocalQwen)
        return translationUsesOllama || speechUsesQwen
    }

    func bootstrapLocalQwen() async {
        await syncOllamaLifecycle()
    }

    /// Wakes Ollama ONLY when Qwen3/Ollama is selected, and shuts it down when not needed.
    func syncOllamaLifecycle() async {
        let baseURL = translationSettings.localLLM.baseURL
        await qwenManager.refreshStatus(baseURL: baseURL)

        if isOllamaNeeded {
            if !qwenManager.status.isRunning && qwenManager.autoStartOllama {
                await qwenManager.ensureRunning(baseURL: baseURL)
            }
            // Auto-select downloaded Qwen model (e.g. qwen3:4b) if current model isn't installed
            if !qwenManager.installedModels.isEmpty,
               !qwenManager.isModelInstalled(translationSettings.localLLM.model),
               let preferred = qwenManager.preferredQwenModel {
                translationSettings.localLLM.model = preferred
            }
        } else {
            // Do not keep Ollama awake when it is not selected
            if qwenManager.status.isRunning && qwenManager.autoShutdownOllama {
                await qwenManager.shutdownOllama(baseURL: baseURL)
            }
        }
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        audioCapture.onAudioBuffer = { [weak self] buffer in
            guard let self else { return }
            switch self.activeSpeechEngine {
            case .appleSpeech, .appleWithLocalQwen:
                self.speechRecognizer.appendAudioBuffer(buffer)
            case .localAudioServer:
                self.localAudioRecognizer.appendAudioBuffer(buffer)
            }
        }

        audioCapture.onAudioLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Smooth decay for meter
                self.audioLevel = max(level, self.audioLevel * 0.72)
            }
        }

        audioCapture.onError = { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isListening = false
                self.speechRecognizer.stop()
                self.errorMessage = "System audio capture stopped: \(error.localizedDescription)"
                self.statusText = "Stopped"
            }
        }

        audioCapture.onStopped = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isListening {
                    self.isListening = false
                    self.speechRecognizer.stop()
                    self.statusText = "Stopped"
                }
            }
        }

        speechRecognizer.onPartialTranscript = { [weak self] text in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.liveChinese = text
                if text.isEmpty {
                    self.liveTokens = []
                    self.liveTranslation = ""
                    self.lastLiveTranslatedText = ""
                } else {
                    self.liveTokens = PinyinConverter.tokenize(text, dialect: self.dialect)
                    self.scheduleLiveTranslation(for: text)
                }
            }
        }

        speechRecognizer.onFinalTranscript = { [weak self] text in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.commitFinalUtterance(text)
            }
        }

        speechRecognizer.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.errorMessage = message
            }
        }

        speechRecognizer.onStatusChange = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.speechSettings.engine == .appleWithLocalQwen {
                    let model = self.activeQwenModelName
                    self.statusText = "\(status) + Qwen3 (\(model))"
                } else {
                    self.statusText = status
                }
            }
        }

        localAudioRecognizer.onFinalTranscript = { [weak self] text in
            Task { @MainActor [weak self] in
                self?.commitFinalUtterance(text)
            }
        }

        localAudioRecognizer.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.errorMessage = message
            }
        }

        localAudioRecognizer.onStatusChange = { [weak self] status in
            Task { @MainActor [weak self] in
                self?.statusText = status
            }
        }
    }

    // MARK: - Permissions & Sources

    func refreshSourcesAndPermissions() async {
        speechAuthStatus = MandarinSpeechRecognizer.authorizationStatus()
        do {
            let apps = try await SystemAudioCapture.fetchAvailableApps()
            self.availableSources = apps
            self.hasScreenRecordingPermission = true
            if !apps.contains(where: { $0.id == selectedSource.id }) {
                self.selectedSource = .allSystemAudio
            }
        } catch {
            self.hasScreenRecordingPermission = false
            self.availableSources = [.allSystemAudio]
        }
    }

    func requestSpeechPermission() async {
        let status = await MandarinSpeechRecognizer.requestAuthorization()
        self.speechAuthStatus = status
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func openSpeechRecognitionSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Start / Stop

    func toggleListening() {
        if isListening {
            Task { await stopListening() }
        } else {
            Task { await startListening() }
        }
    }

    func startListening() async {
        errorMessage = nil

        if speechSettings.engine != .localAudioServer && speechAuthStatus != .authorized {
            await requestSpeechPermission()
            guard speechAuthStatus == .authorized else {
                errorMessage = "Speech Recognition permission is required to transcribe Mandarin audio."
                return
            }
        }

        // Wake local Ollama ONLY if Qwen3/Ollama is selected
        if isOllamaNeeded && !qwenManager.status.isRunning && qwenManager.autoStartOllama {
            let baseURL = translationSettings.localLLM.baseURL
            Task { await qwenManager.ensureRunning(baseURL: baseURL) }
        }

        statusText = "Starting system audio capture…"
        do {
            try await audioCapture.start(source: selectedSource)
            hasScreenRecordingPermission = true
            startActiveRecognizer()
            isListening = true
        } catch {
            isListening = false
            hasScreenRecordingPermission = false
            errorMessage = "Could not capture system audio. Grant Screen & System Audio Recording permission in System Settings, then relaunch MandarinLive. (\(error.localizedDescription))"
            statusText = "Permission needed"
        }
    }

    func stopListening() async {
        isListening = false
        speechRecognizer.stop()
        localAudioRecognizer.stop()
        await audioCapture.stop()
        audioLevel = 0
        statusText = "Paused"
    }

    private func startActiveRecognizer() {
        speechRecognizer.stop()
        localAudioRecognizer.stop()
        switch speechSettings.engine {
        case .appleSpeech, .appleWithLocalQwen:
            speechRecognizer.start(dialect: dialect, preferOnDevice: speechSettings.preferOnDeviceAppleSpeech)
        case .localAudioServer:
            localAudioRecognizer.start(
                dialect: dialect,
                endpointURL: speechSettings.localAudioServerURL,
                model: speechSettings.localAudioModel
            )
        }
    }

    func selectSource(_ source: AudioSourceApp) {
        selectedSource = source
        if isListening {
            Task {
                await stopListening()
                await startListening()
            }
        }
    }

    private func restartRecognitionOnly() {
        startActiveRecognizer()
    }

    func selectSpeechEngine(_ engine: SpeechRecognitionEngine) {
        speechSettings.engine = engine
    }

    func selectLocalModel(_ modelName: String) {
        translationSettings.localLLM.model = modelName
    }

    var activeQwenModelName: String {
        let override = speechSettings.qwenModelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !override.isEmpty { return override }
        let localModel = translationSettings.localLLM.model.trimmingCharacters(in: .whitespacesAndNewlines)
        return localModel.isEmpty ? "qwen3:4b" : localModel
    }

    // MARK: - Translation Loop & Service Routing

    func rebuildTranslationConfiguration() {
        translationReady = false
        translationConfiguration = TranslationSession.Configuration(
            source: dialect.sourceLanguage,
            target: targetLanguage.language
        )
    }

    /// Runs inside SwiftUI's `.translationTask(viewModel.translationConfiguration)` modifier
    /// to keep Apple's `TranslationSession` alive for both Primary and Fallback Apple Translation.
    func runTranslationLoop(using session: TranslationSession) async {
        translationReady = true
        // Kick off any untranslated entries that were waiting on Apple Translation
        for entry in entries where entry.translation.isEmpty {
            translationContinuation?.yield(TranslationJob(entryID: entry.id, text: entry.chinese))
        }
        await appleTranslationBridge.runSessionLoop(using: session)
        translationReady = false
    }

    private func startTranslationWorker() {
        translationWorkerTask?.cancel()
        let stream = AsyncStream<TranslationJob> { continuation in
            self.translationContinuation = continuation
        }
        translationWorkerTask = Task { [weak self] in
            for await job in stream {
                if Task.isCancelled { break }
                guard let self else { break }
                await self.translateAndStore(text: job.text, entryID: job.entryID)
            }
        }
    }

    private func translateAndStore(text: String, entryID: UUID?) async {
        guard translationSettings.primaryProvider != .off else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let currentSettings = translationSettings
        let currentDialect = dialect
        let currentTarget = targetLanguage

        do {
            let outcome = try await translationRouter.translate(
                text: trimmed,
                sourceDialect: currentDialect,
                targetLanguage: currentTarget,
                settings: currentSettings
            )

            lastUsedProvider = outcome.usedProvider
            lastUsedFallback = outcome.usedFallback
            lastFallbackReason = outcome.primaryErrorDescription

            let badgeLabel = outcome.usedFallback
                ? "\(outcome.usedProvider.shortName) (Fallback)"
                : outcome.usedProvider.shortName

            if let entryID {
                if let idx = entries.firstIndex(where: { $0.id == entryID }) {
                    entries[idx].translation = outcome.translatedText
                    entries[idx].translatedBy = badgeLabel
                    if entries[idx].isSaved {
                        persistSavedPhrases()
                    }
                }
            } else {
                if !liveChinese.isEmpty {
                    liveTranslation = outcome.translatedText
                }
            }
        } catch {
            if Task.isCancelled { return }
            let errText = "Translation failed: \(error.localizedDescription)"
            if let entryID, let idx = entries.firstIndex(where: { $0.id == entryID }) {
                entries[idx].translation = errText
                entries[idx].translatedBy = "Error"
            } else if !liveChinese.isEmpty {
                liveTranslation = errText
            }
        }
    }

    private func scheduleLiveTranslation(for text: String) {
        guard translationSettings.primaryProvider != .off else {
            liveTranslation = ""
            return
        }
        // For AI API or Local LLM, respect user preference on whether to translate live partial captions
        if translationSettings.primaryProvider != .apple && !translationSettings.translateLivePartialsForLLM {
            return
        }

        liveTranslateDebounceTask?.cancel()
        let debounceNs: UInt64 = translationSettings.primaryProvider == .apple ? 420_000_000 : 750_000_000
        liveTranslateDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: debounceNs)
            guard !Task.isCancelled, let self else { return }
            guard text != self.lastLiveTranslatedText else { return }
            self.lastLiveTranslatedText = text
            self.translationContinuation?.yield(TranslationJob(entryID: nil, text: text))
        }
    }

    func selectPrimaryProvider(_ provider: TranslationProvider) {
        translationSettings.primaryProvider = provider
        if provider == .off {
            translationSettings.fallbackProvider = .none
            liveTranslation = ""
        } else if translationSettings.fallbackProvider.asProvider == provider {
            translationSettings.fallbackProvider = (provider == .apple) ? .none : .apple
        }
        lastUsedFallback = false
        lastFallbackReason = nil
    }

    enum QuickPreset {
        case recognitionOnly
        case appleFastLive
        case qwenRecognitionOnly
        case qwenRecognitionAndTranslation
    }

    func applyQuickPreset(_ preset: QuickPreset) {
        switch preset {
        case .recognitionOnly:
            speechSettings.engine = .appleSpeech
            translationSettings.primaryProvider = .off
            translationSettings.fallbackProvider = .none
        case .appleFastLive:
            speechSettings.engine = .appleSpeech
            translationSettings.primaryProvider = .apple
            translationSettings.fallbackProvider = .none
        case .qwenRecognitionOnly:
            speechSettings.engine = .appleWithLocalQwen
            translationSettings.primaryProvider = .off
            translationSettings.fallbackProvider = .none
        case .qwenRecognitionAndTranslation:
            speechSettings.engine = .appleWithLocalQwen
            translationSettings.localLLM.preset = .ollama
            translationSettings.primaryProvider = .localLLM
            translationSettings.fallbackProvider = .apple
        }
        lastUsedFallback = false
        lastFallbackReason = nil
    }

    func retranslateEntry(_ entry: TranscriptEntry) {
        guard let idx = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[idx].translation = ""
        entries[idx].translatedBy = nil
        translationContinuation?.yield(TranslationJob(entryID: entry.id, text: entry.chinese))
    }

    func testTranslation(using settings: TranslationSettings, sampleText: String = "你好，今天的天氣真不錯！") async -> Result<TranslationOutcome, Error> {
        do {
            let outcome = try await translationRouter.translate(
                text: sampleText,
                sourceDialect: dialect,
                targetLanguage: targetLanguage,
                settings: settings
            )
            return .success(outcome)
        } catch {
            return .failure(error)
        }
    }

    var activeServiceSummary: String {
        let primary = translationSettings.primaryProvider
        var detail: String
        switch primary {
        case .off:
            return "Recognition Only (No Translation)"
        case .apple:
            detail = "Apple Translation"
        case .aiAPI:
            let model = translationSettings.aiAPI.model.trimmingCharacters(in: .whitespacesAndNewlines)
            detail = model.isEmpty ? "AI API" : "AI API · \(model)"
        case .localLLM:
            let model = translationSettings.localLLM.model.trimmingCharacters(in: .whitespacesAndNewlines)
            detail = model.isEmpty ? "Local LLM" : "Local LLM · \(model)"
        }
        if let fb = translationSettings.effectiveFallback {
            detail += " → \(fb.shortName)"
        }
        return detail
    }

    // MARK: - Utterance & Saved Phrases

    private func commitFinalUtterance(_ text: String) {
        let tokens = PinyinConverter.tokenize(text, dialect: dialect)
        let pinyinFull = PinyinConverter.fullPinyin(for: text)
        let initialRecognizerBadge: String? = {
            switch speechSettings.engine {
            case .appleSpeech: return nil
            case .appleWithLocalQwen: return "Qwen3 Refining…"
            case .localAudioServer: return "Local ASR"
            }
        }()

        let entry = TranscriptEntry(
            chinese: text,
            pinyinFull: pinyinFull,
            tokens: tokens,
            translation: "",
            recognizedBy: initialRecognizerBadge
        )
        entries.insert(entry, at: 0)
        // Keep history manageable (preserve saved entries)
        if entries.count > 200 {
            if let lastUnsaved = entries.lastIndex(where: { !$0.isSaved }) {
                entries.remove(at: lastUnsaved)
            }
        }

        if speechSettings.engine == .appleWithLocalQwen {
            let entryID = entry.id
            let currentDialect = dialect
            let currentTarget = targetLanguage
            let currentPrimary = translationSettings.primaryProvider
            let localConfig = translationSettings.localLLM
            let modelOverride = speechSettings.qwenModelOverride
            let timeout = translationSettings.requestTimeoutSeconds

            Task { [weak self] in
                guard let self else { return }

                if !self.qwenManager.status.isRunning && self.qwenManager.autoStartOllama {
                    await self.qwenManager.ensureRunning(baseURL: localConfig.baseURL)
                }

                // Single-pass optimization when Qwen3 (Ollama) is selected for BOTH recognition and translation
                if currentPrimary == .localLLM && localConfig.preset == .ollama {
                    do {
                        let result = try await QwenTranscriptRefiner.refineAndTranslate(
                            rawTranscript: text,
                            dialect: currentDialect,
                            targetLanguage: currentTarget,
                            localLLMConfig: localConfig,
                            modelOverride: modelOverride,
                            timeout: timeout
                        )
                        if let idx = self.entries.firstIndex(where: { $0.id == entryID }) {
                            if result.refinedChinese != self.entries[idx].chinese {
                                self.entries[idx].chinese = result.refinedChinese
                                self.entries[idx].tokens = PinyinConverter.tokenize(result.refinedChinese, dialect: currentDialect)
                                self.entries[idx].pinyinFull = PinyinConverter.fullPinyin(for: result.refinedChinese)
                            }
                            self.entries[idx].recognizedBy = "Qwen3 ASR"
                            if !result.translation.isEmpty {
                                self.entries[idx].translation = result.translation
                                self.entries[idx].translatedBy = "Qwen3 LLM"
                                self.lastUsedProvider = .localLLM
                                self.lastUsedFallback = false
                                return
                            }
                        }
                    } catch {
                        // Fall through to standard router (which will trigger configured fallback if any)
                    }
                    if let idx = self.entries.firstIndex(where: { $0.id == entryID }) {
                        self.entries[idx].recognizedBy = "Apple Speech"
                    }
                    self.translationContinuation?.yield(TranslationJob(entryID: entryID, text: text))
                    return
                }

                // Recognition-only refinement (either No Translation, or using Apple/AI API for translation)
                var finalChinese = text
                var refinedByQwen = false

                do {
                    let refined = try await QwenTranscriptRefiner.refine(
                        rawTranscript: text,
                        dialect: currentDialect,
                        localLLMConfig: localConfig,
                        modelOverride: modelOverride,
                        timeout: min(10.0, timeout)
                    )
                    if !refined.isEmpty {
                        finalChinese = refined
                        refinedByQwen = true
                    }
                } catch {
                    // Gracefully keep raw Apple Speech text on error
                }

                if let idx = self.entries.firstIndex(where: { $0.id == entryID }) {
                    if finalChinese != self.entries[idx].chinese {
                        self.entries[idx].chinese = finalChinese
                        self.entries[idx].tokens = PinyinConverter.tokenize(finalChinese, dialect: currentDialect)
                        self.entries[idx].pinyinFull = PinyinConverter.fullPinyin(for: finalChinese)
                    }
                    self.entries[idx].recognizedBy = refinedByQwen ? "Qwen3 ASR" : "Apple Speech"
                }

                if currentPrimary != .off {
                    self.translationContinuation?.yield(TranslationJob(entryID: entryID, text: finalChinese))
                }
            }
        } else if translationSettings.primaryProvider != .off {
            translationContinuation?.yield(TranslationJob(entryID: entry.id, text: text))
        }
    }

    func toggleSave(entry: TranscriptEntry) {
        guard let idx = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[idx].isSaved.toggle()
        persistSavedPhrases()
    }

    func deleteEntry(_ entry: TranscriptEntry) {
        entries.removeAll { $0.id == entry.id }
        persistSavedPhrases()
    }

    func clearUnsavedTranscript() {
        entries.removeAll { !$0.isSaved }
    }

    func addDemoSample() {
        let samples = [
            "你好！我正在用這個軟體學習中文，非常方便。",
            "今天的天氣真不錯，我們一起去公園散步吧。",
            "請問附近有沒有好吃的牛肉麵店？"
        ]
        let sample = samples[entries.count % samples.count]
        commitFinalUtterance(sample)
    }

    func copyEntryToClipboard(_ entry: TranscriptEntry) {
        let text = """
        \(entry.chinese)
        \(entry.pinyinFull)
        \(entry.translation)
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func exportSavedAsTSV() -> String {
        let saved = entries.filter { $0.isSaved }
        let rows = saved.map { entry in
            let zh = entry.chinese.replacingOccurrences(of: "\t", with: " ")
            let py = entry.pinyinFull.replacingOccurrences(of: "\t", with: " ")
            let tr = entry.translation.replacingOccurrences(of: "\t", with: " ")
            return "\(zh)\t\(py)\t\(tr)"
        }
        return rows.joined(separator: "\n")
    }

    private func persistSavedPhrases() {
        let saved = entries.filter { $0.isSaved }
        if let data = try? JSONEncoder().encode(saved) {
            try? data.write(to: savedEntriesURL, options: .atomic)
        }
    }

    private func loadSavedPhrases() {
        guard let data = try? Data(contentsOf: savedEntriesURL),
              let saved = try? JSONDecoder().decode([TranscriptEntry].self, from: data) else {
            return
        }
        self.entries = saved
    }
}
