import Foundation
import SwiftUI
import Speech
import Translation
import AppKit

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

    // MARK: - Private Services
    private let audioCapture = SystemAudioCapture()
    private let speechRecognizer = MandarinSpeechRecognizer()

    private struct TranslationJob {
        let entryID: UUID? // nil = live partial caption
        let text: String
    }

    private var translationContinuation: AsyncStream<TranslationJob>.Continuation?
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
        loadSavedPhrases()
        wireCallbacks()
        rebuildTranslationConfiguration()
        Task {
            await refreshSourcesAndPermissions()
        }
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        audioCapture.onAudioBuffer = { [weak self] buffer in
            self?.speechRecognizer.appendAudioBuffer(buffer)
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

        if speechAuthStatus != .authorized {
            await requestSpeechPermission()
            guard speechAuthStatus == .authorized else {
                errorMessage = "Speech Recognition permission is required to transcribe Mandarin audio."
                return
            }
        }

        statusText = "Starting system audio capture…"
        do {
            try await audioCapture.start(source: selectedSource)
            hasScreenRecordingPermission = true
            speechRecognizer.start(dialect: dialect, preferOnDevice: preferOnDeviceSpeech)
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
        await audioCapture.stop()
        audioLevel = 0
        statusText = "Paused"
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
        speechRecognizer.stop()
        speechRecognizer.start(dialect: dialect, preferOnDevice: preferOnDeviceSpeech)
    }

    // MARK: - Translation Loop (Apple Translation Framework)

    func rebuildTranslationConfiguration() {
        translationReady = false
        translationConfiguration = TranslationSession.Configuration(
            source: dialect.sourceLanguage,
            target: targetLanguage.language
        )
    }

    /// Runs inside SwiftUI's `.translationTask(viewModel.translationConfiguration)` modifier.
    func runTranslationLoop(using session: TranslationSession) async {
        // Prepare offline language pack (prompts macOS download sheet automatically if needed)
        do {
            try await session.prepareTranslation()
        } catch {
            // Even if prepare throws, individual translate calls will report a clear status
        }
        translationReady = true

        // Translate any untranslated entries already in the list
        for entry in entries where entry.translation.isEmpty {
            await translateAndStore(text: entry.chinese, entryID: entry.id, using: session)
        }

        let stream = AsyncStream<TranslationJob> { continuation in
            self.translationContinuation = continuation
        }

        for await job in stream {
            if Task.isCancelled { break }
            await translateAndStore(text: job.text, entryID: job.entryID, using: session)
        }
    }

    private func translateAndStore(text: String, entryID: UUID?, using session: TranslationSession) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let response = try await session.translate(trimmed)
            if let entryID {
                if let idx = entries.firstIndex(where: { $0.id == entryID }) {
                    entries[idx].translation = response.targetText
                    if entries[idx].isSaved {
                        persistSavedPhrases()
                    }
                }
            } else {
                // Only update live translation if the live caption hasn't been cleared
                if !liveChinese.isEmpty {
                    liveTranslation = response.targetText
                }
            }
        } catch {
            if let entryID, let idx = entries.firstIndex(where: { $0.id == entryID }) {
                if entries[idx].translation.isEmpty {
                    entries[idx].translation = "Translation unavailable (download Chinese–\(targetLanguage.displayName) pack in System Settings → General → Language & Region → Translation Languages)"
                }
            }
        }
    }

    private func scheduleLiveTranslation(for text: String) {
        liveTranslateDebounceTask?.cancel()
        liveTranslateDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 420_000_000)
            guard !Task.isCancelled, let self else { return }
            guard text != self.lastLiveTranslatedText else { return }
            self.lastLiveTranslatedText = text
            self.translationContinuation?.yield(TranslationJob(entryID: nil, text: text))
        }
    }

    // MARK: - Utterance & Saved Phrases

    private func commitFinalUtterance(_ text: String) {
        let tokens = PinyinConverter.tokenize(text, dialect: dialect)
        let pinyinFull = PinyinConverter.fullPinyin(for: text)
        let entry = TranscriptEntry(
            chinese: text,
            pinyinFull: pinyinFull,
            tokens: tokens,
            translation: ""
        )
        entries.insert(entry, at: 0)
        // Keep history manageable (preserve saved entries)
        if entries.count > 200 {
            if let lastUnsaved = entries.lastIndex(where: { !$0.isSaved }) {
                entries.remove(at: lastUnsaved)
            }
        }
        translationContinuation?.yield(TranslationJob(entryID: entry.id, text: text))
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
