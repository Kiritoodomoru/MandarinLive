import Foundation
import AVFoundation
import Speech

/// Streams AVAudioPCMBuffer into Apple's SFSpeechRecognizer for Mandarin (zh-CN / zh-TW),
/// automatically segmenting utterances on pauses and rotating sessions before Apple's 60s limit.
final class MandarinSpeechRecognizer {
    private let queue = DispatchQueue(label: "com.mandarinlive.speech", qos: .userInitiated)

    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    private var isRunning = false
    private var dialect: MandarinDialect = .traditional
    private var preferOnDevice: Bool = true

    private var sessionGeneration: Int = 0
    private var latestPartialText: String = ""
    private var segmentStartTime: Date = Date()
    private var silenceWorkItem: DispatchWorkItem?
    private var maxDurationWorkItem: DispatchWorkItem?

    var onPartialTranscript: ((String) -> Void)?
    var onFinalTranscript: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onStatusChange: ((String) -> Void)?

    static func authorizationStatus() -> SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    static func requestAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    func start(dialect: MandarinDialect, preferOnDevice: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.dialect = dialect
            self.preferOnDevice = preferOnDevice
            self.isRunning = true
            self.startNewRecognitionSession()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isRunning = false
            self.flushCurrentPartialIfNeeded()
            self.teardownCurrentSession()
        }
    }

    func appendAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        queue.async { [weak self] in
            guard let self, self.isRunning else { return }
            self.recognitionRequest?.append(buffer)
        }
    }

    // MARK: - Internal Session Management

    private func startNewRecognitionSession() {
        teardownCurrentSession()

        guard isRunning else { return }

        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: dialect.rawValue))
        guard let recognizer else {
            onError?("Mandarin speech recognizer (\(dialect.rawValue)) is unavailable on this Mac.")
            return
        }
        guard recognizer.isAvailable else {
            onError?("Mandarin speech recognition is currently unavailable. Check Dictation/Speech settings.")
            return
        }

        self.speechRecognizer = recognizer
        self.sessionGeneration += 1
        let currentGen = self.sessionGeneration
        self.latestPartialText = ""
        self.segmentStartTime = Date()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if preferOnDevice && recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
            onStatusChange?("Listening (On-Device · \(dialect.shortName))")
        } else {
            request.requiresOnDeviceRecognition = false
            onStatusChange?("Listening (\(dialect.shortName))")
        }
        self.recognitionRequest = request

        // Schedule max segment rotation at 42 seconds to stay safely under Apple's 60s task limit
        let maxItem = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning, self.sessionGeneration == currentGen else { return }
            self.rotateSession()
        }
        self.maxDurationWorkItem = maxItem
        queue.asyncAfter(deadline: .now() + 42, execute: maxItem)

        self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            self.queue.async {
                guard self.sessionGeneration == currentGen else { return }

                if let result {
                    let text = result.bestTranscription.formattedString
                        .trimmingCharacters(in: .whitespacesAndNewlines)

                    if !text.isEmpty && text != self.latestPartialText {
                        self.latestPartialText = text
                        self.onPartialTranscript?(text)
                        self.resetSilenceTimer(for: currentGen)
                    }

                    if result.isFinal {
                        self.flushCurrentPartialIfNeeded()
                        if self.isRunning {
                            self.startNewRecognitionSession()
                        }
                        return
                    }
                }

                if let error {
                    // Error 1110 = "No speech detected", Error 216/203 = cancelled/retry
                    let nsError = error as NSError
                    let isBenignSilence = (nsError.domain == "kAFAssistantErrorDomain" &&
                                           (nsError.code == 1110 || nsError.code == 216 || nsError.code == 203 || nsError.code == 301))

                    if !isBenignSilence {
                        self.onError?(error.localizedDescription)
                    }

                    self.flushCurrentPartialIfNeeded()
                    if self.isRunning {
                        // Brief delay before restarting to avoid tight spin loops
                        self.queue.asyncAfter(deadline: .now() + 0.35) { [weak weakSelf = self] in
                            guard let strongSelf = weakSelf, strongSelf.isRunning, strongSelf.sessionGeneration == currentGen else { return }
                            strongSelf.startNewRecognitionSession()
                        }
                    }
                }
            }
        }
    }

    private func resetSilenceTimer(for generation: Int) {
        silenceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning, self.sessionGeneration == generation else { return }
            // Pause detected after speech — commit sentence and start fresh
            if !self.latestPartialText.isEmpty {
                self.rotateSession()
            }
        }
        silenceWorkItem = item
        queue.asyncAfter(deadline: .now() + 2.0, execute: item)
    }

    private func rotateSession() {
        flushCurrentPartialIfNeeded()
        startNewRecognitionSession()
    }

    private func flushCurrentPartialIfNeeded() {
        let finalized = latestPartialText.trimmingCharacters(in: .whitespacesAndNewlines)
        latestPartialText = ""
        if !finalized.isEmpty {
            onPartialTranscript?("")
            onFinalTranscript?(finalized)
        }
    }

    private func teardownCurrentSession() {
        silenceWorkItem?.cancel()
        silenceWorkItem = nil
        maxDurationWorkItem?.cancel()
        maxDurationWorkItem = nil

        recognitionRequest?.endAudio()
        recognitionRequest = nil

        recognitionTask?.cancel()
        recognitionTask = nil
    }
}
