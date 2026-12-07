import Foundation
import AVFoundation

// MARK: - Speech Recognition Engine Selection

enum SpeechRecognitionEngine: String, CaseIterable, Identifiable, Codable {
    case appleSpeech = "apple_speech"
    case appleWithLocalQwen = "apple_with_local_qwen"
    case localAudioServer = "local_audio_server"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleSpeech:
            return "Apple Speech (On-Device)"
        case .appleWithLocalQwen:
            return "Apple Speech + Local Qwen3 AI"
        case .localAudioServer:
            return "Local Audio Server (Whisper / Qwen-Audio)"
        }
    }

    var shortName: String {
        switch self {
        case .appleSpeech:
            return "Apple Speech"
        case .appleWithLocalQwen:
            return "Qwen3 + Apple"
        case .localAudioServer:
            return "Local ASR"
        }
    }

    var systemImage: String {
        switch self {
        case .appleSpeech:
            return "waveform"
        case .appleWithLocalQwen:
            return "sparkles.rectangle.stack"
        case .localAudioServer:
            return "server.rack"
        }
    }

    var descriptionText: String {
        switch self {
        case .appleSpeech:
            return "Uses Apple's built-in on-device Mandarin speech recognizer directly from system audio."
        case .appleWithLocalQwen:
            return "Captures live audio with Apple Speech, then refines homophones, punctuation, and Traditional/Simplified characters locally using your downloaded Qwen3 model in Ollama."
        case .localAudioServer:
            return "Streams segmented system audio (WAV) to a local OpenAI-compatible /v1/audio/transcriptions server (such as whisper.cpp or mlx-audio / Qwen-Audio)."
        }
    }
}

struct SpeechRecognitionSettings: Codable, Equatable {
    var engine: SpeechRecognitionEngine = .appleSpeech
    var preferOnDeviceAppleSpeech: Bool = true
    /// If empty, automatically uses the active Local LLM model (e.g. `qwen3:4b`).
    var qwenModelOverride: String = ""
    var localAudioServerURL: String = "http://127.0.0.1:8080/v1/audio/transcriptions"
    var localAudioModel: String = "whisper-1"

    static let settingsURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("MandarinLive", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("speech_settings.json")
    }()

    static func load() -> SpeechRecognitionSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let decoded = try? JSONDecoder().decode(SpeechRecognitionSettings.self, from: data) else {
            return SpeechRecognitionSettings()
        }
        return decoded
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self) else { return }
        try? data.write(to: Self.settingsURL, options: .atomic)
    }
}

// MARK: - Local Qwen3 Transcript Refiner

/// Uses the locally downloaded Qwen model (via Ollama) to correct Mandarin ASR errors
/// (homophones, missing punctuation, Traditional/Simplified script consistency).
enum QwenTranscriptRefiner {
    static func refine(
        rawTranscript: String,
        dialect: MandarinDialect,
        localLLMConfig: LocalLLMConfig,
        modelOverride: String = "",
        timeout: Double = 10.0
    ) async throws -> String {
        let trimmed = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        let chosenModel = modelOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? localLLMConfig.model.trimmingCharacters(in: .whitespacesAndNewlines)
            : modelOverride.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !chosenModel.isEmpty else { return trimmed }

        let scriptRule: String
        switch dialect {
        case .traditional:
            scriptRule = "Traditional Chinese (Taiwan standard, 繁體中文)"
        case .simplified:
            scriptRule = "Simplified Chinese (简体中文)"
        }

        let systemPrompt = """
        You are a Mandarin Chinese speech recognition post-processor.
        Fix only obvious ASR homophone mistakes, add natural Chinese punctuation, and ensure the output uses \(scriptRule).
        Keep the exact meaning and spoken wording. Do NOT translate, do NOT explain, do NOT add quotes or notes. Output ONLY the corrected Chinese sentence.
        """

        let host = LocalQwenManager.ollamaHostURL(from: localLLMConfig.baseURL)
        guard let url = URL(string: "\(host)/api/chat") else {
            return trimmed
        }

        var request = URLRequest(url: url, timeoutInterval: max(4, timeout))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let userContent = localLLMConfig.instantNoThinkMode ? "\(trimmed) /no_think" : trimmed
        var body: [String: Any] = [
            "model": chosenModel,
            "stream": false,
            "keep_alive": "15m",
            "options": [
                "temperature": 0.1
            ],
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userContent]
            ]
        ]
        if localLLMConfig.instantNoThinkMode {
            body["think"] = false
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["message"] as? [String: Any],
              let content = message["content"] as? String else {
            return trimmed
        }

        let cleaned = stripThinkTags(content)
        // Sanity check: avoid hallucinated empty or wildly longer outputs
        guard !cleaned.isEmpty, cleaned.count <= max(trimmed.count * 2 + 12, 24) else {
            return trimmed
        }
        return cleaned
    }

    /// Single-pass Ollama call that refines Mandarin ASR text AND translates it in one inference,
    /// cutting latency in half when Qwen3 is selected for both sound recognition and translation.
    static func refineAndTranslate(
        rawTranscript: String,
        dialect: MandarinDialect,
        targetLanguage: TargetLanguage,
        localLLMConfig: LocalLLMConfig,
        modelOverride: String = "",
        timeout: Double = 15.0
    ) async throws -> (refinedChinese: String, translation: String) {
        let trimmed = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (trimmed, "") }

        let chosenModel = modelOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? localLLMConfig.model.trimmingCharacters(in: .whitespacesAndNewlines)
            : modelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chosenModel.isEmpty else { return (trimmed, "") }

        let scriptRule: String
        switch dialect {
        case .traditional:
            scriptRule = "Traditional Chinese (Taiwan standard, 繁體中文)"
        case .simplified:
            scriptRule = "Simplified Chinese (简体中文)"
        }

        let systemPrompt = """
        You are a fast Mandarin ASR corrector and subtitle translator.
        Given raw Mandarin speech recognition text:
        1. Fix obvious homophone mistakes, add natural punctuation, and use \(scriptRule).
        2. Translate the corrected sentence into natural, concise \(targetLanguage.displayName).
        Return ONLY valid JSON with two string keys: {"chinese":"...","translation":"..."} and nothing else.
        """

        let host = LocalQwenManager.ollamaHostURL(from: localLLMConfig.baseURL)
        guard let url = URL(string: "\(host)/api/chat") else {
            return (trimmed, "")
        }

        var request = URLRequest(url: url, timeoutInterval: max(5, timeout))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let userContent = localLLMConfig.instantNoThinkMode ? "\(trimmed) /no_think" : trimmed
        var body: [String: Any] = [
            "model": chosenModel,
            "stream": false,
            "format": "json",
            "keep_alive": "5m",
            "options": [
                "temperature": 0.15
            ],
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userContent]
            ]
        ]
        if localLLMConfig.instantNoThinkMode {
            body["think"] = false
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw TranslationServiceError.invalidResponseFormat("Ollama (\(chosenModel))")
        }

        let cleaned = stripThinkTags(content)
        if let contentData = cleaned.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: contentData) as? [String: Any] {
            let zh = (parsed["chinese"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? trimmed
            let tr = (parsed["translation"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let safeZh = (!zh.isEmpty && zh.count <= max(trimmed.count * 2 + 12, 24)) ? zh : trimmed
            return (safeZh, tr)
        }
        throw TranslationServiceError.invalidResponseFormat("Ollama (\(chosenModel))")
    }

    static func stripThinkTags(_ raw: String) -> String {
        var text = raw
        if let regex = try? NSRegularExpression(pattern: "<think>[\\s\\S]*?</think>", options: []) {
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        }
        if let unclosedRange = text.range(of: "<think>") {
            text = String(text[..<unclosedRange.lowerBound])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Local Audio Server Recognizer (Whisper / Qwen-Audio OpenAI-compatible)

/// Accumulates system audio PCM buffers, detects speech pauses (VAD), encodes to 16 kHz mono WAV,
/// and posts to a local `/v1/audio/transcriptions` server.
final class LocalAudioServerRecognizer {
    private let queue = DispatchQueue(label: "com.mandarinlive.localasr", qos: .userInitiated)
    private var isRunning = false
    private var dialect: MandarinDialect = .traditional
    private var endpointURLString: String = "http://127.0.0.1:8080/v1/audio/transcriptions"
    private var modelName: String = "whisper-1"

    private var pcmSamples16k: [Int16] = []
    private var speechDetectedInSegment = false
    private var silenceFrameCount = 0
    private let targetSampleRate: Double = 16000.0
    private let silenceThresholdRMS: Float = 0.012
    private let silenceSamplesToCommit: Int = 16000 * 1 // ~1.0s silence
    private let maxSegmentSamples: Int = 16000 * 12     // max 12s per chunk

    var onFinalTranscript: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onStatusChange: ((String) -> Void)?

    func start(dialect: MandarinDialect, endpointURL: String, model: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.dialect = dialect
            self.endpointURLString = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
            self.modelName = model.trimmingCharacters(in: .whitespacesAndNewlines)
            self.pcmSamples16k.removeAll(keepingCapacity: true)
            self.speechDetectedInSegment = false
            self.silenceFrameCount = 0
            self.isRunning = true
            self.onStatusChange?("Listening (Local ASR · \(dialect.shortName))")
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isRunning = false
            self.flushSegmentIfNeeded()
        }
    }

    func appendAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        queue.async { [weak self] in
            guard let self, self.isRunning else { return }
            let mono16k = self.downsampleTo16kMonoInt16(buffer)
            guard !mono16k.isEmpty else { return }

            let rms = self.computeRMS(mono16k)
            if rms >= self.silenceThresholdRMS {
                self.speechDetectedInSegment = true
                self.silenceFrameCount = 0
                self.pcmSamples16k.append(contentsOf: mono16k)
            } else if self.speechDetectedInSegment {
                self.pcmSamples16k.append(contentsOf: mono16k)
                self.silenceFrameCount += mono16k.count
            }

            if self.speechDetectedInSegment &&
                (self.silenceFrameCount >= self.silenceSamplesToCommit || self.pcmSamples16k.count >= self.maxSegmentSamples) {
                self.flushSegmentIfNeeded()
            }
        }
    }

    private func flushSegmentIfNeeded() {
        guard speechDetectedInSegment, pcmSamples16k.count >= 4800 else { // at least 0.3s
            pcmSamples16k.removeAll(keepingCapacity: true)
            speechDetectedInSegment = false
            silenceFrameCount = 0
            return
        }

        let samples = pcmSamples16k
        pcmSamples16k.removeAll(keepingCapacity: true)
        speechDetectedInSegment = false
        silenceFrameCount = 0

        let wavData = buildWAVData(samples: samples, sampleRate: Int(targetSampleRate))
        let endpoint = endpointURLString
        let model = modelName.isEmpty ? "whisper-1" : modelName
        let lang = dialect == .traditional ? "zh" : "zh"

        Task { [weak self] in
            do {
                let text = try await Self.transcribeWAV(
                    wavData: wavData,
                    endpointURL: endpoint,
                    model: model,
                    language: lang
                )
                if !text.isEmpty {
                    self?.onFinalTranscript?(text)
                }
            } catch {
                self?.onError?("Local ASR error: \(error.localizedDescription)")
            }
        }
    }

    private func downsampleTo16kMonoInt16(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        guard let floatData = buffer.floatChannelData else { return [] }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return [] }

        let channels = Int(buffer.format.channelCount)
        let srcRate = buffer.format.sampleRate
        let ratio = max(1.0, srcRate / targetSampleRate)
        let outCount = Int(Double(frameLength) / ratio)
        guard outCount > 0 else { return [] }

        var output = [Int16]()
        output.reserveCapacity(outCount)

        for i in 0..<outCount {
            let srcIdx = min(frameLength - 1, Int(Double(i) * ratio))
            var sample: Float = 0
            for ch in 0..<channels {
                sample += floatData[ch][srcIdx]
            }
            sample /= Float(max(1, channels))
            let clamped = max(-1.0, min(1.0, sample))
            output.append(Int16(clamped * Float(Int16.max)))
        }
        return output
    }

    private func computeRMS(_ samples: [Int16]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSq: Float = 0
        for s in samples {
            let f = Float(s) / Float(Int16.max)
            sumSq += f * f
        }
        return sqrt(sumSq / Float(samples.count))
    }

    private func buildWAVData(samples: [Int16], sampleRate: Int) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate * Int(numChannels) * Int(bitsPerSample) / 8)
        let blockAlign = UInt16(numChannels * bitsPerSample / 8)
        let dataSize = UInt32(samples.count * MemoryLayout<Int16>.size)
        let chunkSize = UInt32(36) + dataSize

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        data.append(contentsOf: withUnsafeBytes(of: chunkSize.littleEndian) { Array($0) })
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        data.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) }) // PCM
        data.append(contentsOf: withUnsafeBytes(of: numChannels.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: byteRate.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: blockAlign.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: bitsPerSample.littleEndian) { Array($0) })
        data.append(contentsOf: "data".utf8)
        data.append(contentsOf: withUnsafeBytes(of: dataSize.littleEndian) { Array($0) })
        samples.withUnsafeBufferPointer { ptr in
            data.append(UnsafeBufferPointer(start: UnsafeRawPointer(ptr.baseAddress)?.assumingMemoryBound(to: UInt8.self), count: Int(dataSize)))
        }
        return data
    }

    private static func transcribeWAV(
        wavData: Data,
        endpointURL: String,
        model: String,
        language: String
    ) async throws -> String {
        guard let url = URL(string: endpointURL) else {
            throw URLError(.badURL)
        }
        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func appendField(name: String, value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField(name: "model", value: model)
        appendField(name: "language", value: language)

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wavData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP error"
            throw NSError(domain: "LocalASR", code: (response as? HTTPURLResponse)?.statusCode ?? -1, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = json["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
