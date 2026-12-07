import Foundation
import Translation

// MARK: - Errors

enum TranslationServiceError: LocalizedError {
    case appleSessionUnavailable
    case missingAPIKey(String)
    case invalidEndpointURL(String)
    case missingModel(String)
    case httpError(statusCode: Int, message: String)
    case emptyResponse(String)
    case invalidResponseFormat(String)
    case bothProvidersFailed(primary: String, primaryError: String, fallback: String, fallbackError: String)

    var errorDescription: String? {
        switch self {
        case .appleSessionUnavailable:
            return "Apple Translation session is not ready. Ensure the Chinese language pack is downloaded in System Settings → General → Language & Region → Translation Languages."
        case .missingAPIKey(let provider):
            return "\(provider) API key is empty. Add your API key in Translation Settings."
        case .invalidEndpointURL(let url):
            return "Invalid endpoint URL: \(url)"
        case .missingModel(let provider):
            return "\(provider) model name is empty. Set a model in Translation Settings."
        case .httpError(let statusCode, let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "HTTP \(statusCode) error from translation server."
            }
            return "HTTP \(statusCode): \(String(trimmed.prefix(180)))"
        case .emptyResponse(let provider):
            return "\(provider) returned an empty translation."
        case .invalidResponseFormat(let provider):
            return "Could not parse response from \(provider)."
        case .bothProvidersFailed(let primary, let primaryError, let fallback, let fallbackError):
            return "\(primary) failed (\(primaryError)); Fallback \(fallback) also failed (\(fallbackError))."
        }
    }
}

// MARK: - Apple Translation Bridge

/// Safely bridges SwiftUI's `.translationTask` `TranslationSession` (which must not escape its closure)
/// to on-demand `translate(_:)` calls from `TranslationRouter` (whether Apple is Primary or Fallback).
@MainActor
final class AppleTranslationBridge {
    private struct Request {
        let text: String
        let continuation: CheckedContinuation<String, Error>
    }

    private var requestContinuation: AsyncStream<Request>.Continuation?
    private(set) var isReady: Bool = false

    func runSessionLoop(using session: TranslationSession) async {
        // Cancel any previous stream
        requestContinuation?.finish()
        isReady = false

        do {
            try await session.prepareTranslation()
        } catch {
            // Even if prepare throws, individual translate calls may still work or report a clear error
        }

        let stream = AsyncStream<Request> { continuation in
            self.requestContinuation = continuation
        }
        isReady = true

        defer {
            isReady = false
            requestContinuation?.finish()
            requestContinuation = nil
        }

        for await req in stream {
            if Task.isCancelled {
                req.continuation.resume(throwing: CancellationError())
                continue
            }
            do {
                let response = try await session.translate(req.text)
                req.continuation.resume(returning: response.targetText)
            } catch {
                req.continuation.resume(throwing: error)
            }
        }
    }

    func translate(_ text: String) async throws -> String {
        guard isReady, let continuation = requestContinuation else {
            throw TranslationServiceError.appleSessionUnavailable
        }
        return try await withCheckedThrowingContinuation { checked in
            let result = continuation.yield(Request(text: text, continuation: checked))
            if case .terminated = result {
                checked.resume(throwing: TranslationServiceError.appleSessionUnavailable)
            }
        }
    }
}

// MARK: - Translation Router

final class TranslationRouter {
    private let appleBridge: AppleTranslationBridge

    init(appleBridge: AppleTranslationBridge) {
        self.appleBridge = appleBridge
    }

    /// Translates Mandarin text using the configured primary provider, automatically falling back
    /// to the fallback provider if the primary fails.
    func translate(
        text: String,
        sourceDialect: MandarinDialect,
        targetLanguage: TargetLanguage,
        settings: TranslationSettings
    ) async throws -> TranslationOutcome {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return TranslationOutcome(
                translatedText: "",
                usedProvider: settings.primaryProvider,
                usedFallback: false,
                primaryErrorDescription: nil,
                latencyMs: 0
            )
        }

        let start = Date()
        do {
            let translated = try await translateWithProvider(
                settings.primaryProvider,
                text: trimmed,
                sourceDialect: sourceDialect,
                targetLanguage: targetLanguage,
                settings: settings
            )
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            return TranslationOutcome(
                translatedText: translated,
                usedProvider: settings.primaryProvider,
                usedFallback: false,
                primaryErrorDescription: nil,
                latencyMs: elapsed
            )
        } catch {
            if Task.isCancelled { throw error }
            let primaryErrorMsg = error.localizedDescription

            guard let fallback = settings.effectiveFallback else {
                throw error
            }

            do {
                let fallbackTranslated = try await translateWithProvider(
                    fallback,
                    text: trimmed,
                    sourceDialect: sourceDialect,
                    targetLanguage: targetLanguage,
                    settings: settings
                )
                let elapsed = Int(Date().timeIntervalSince(start) * 1000)
                return TranslationOutcome(
                    translatedText: fallbackTranslated,
                    usedProvider: fallback,
                    usedFallback: true,
                    primaryErrorDescription: primaryErrorMsg,
                    latencyMs: elapsed
                )
            } catch let fallbackError {
                if Task.isCancelled { throw fallbackError }
                throw TranslationServiceError.bothProvidersFailed(
                    primary: settings.primaryProvider.shortName,
                    primaryError: primaryErrorMsg,
                    fallback: fallback.shortName,
                    fallbackError: fallbackError.localizedDescription
                )
            }
        }
    }

    private func translateWithProvider(
        _ provider: TranslationProvider,
        text: String,
        sourceDialect: MandarinDialect,
        targetLanguage: TargetLanguage,
        settings: TranslationSettings
    ) async throws -> String {
        switch provider {
        case .off:
            return ""

        case .apple:
            return try await appleBridge.translate(text)

        case .aiAPI:
            return try await translateWithAIAPI(
                text: text,
                sourceDialect: sourceDialect,
                targetLanguage: targetLanguage,
                config: settings.aiAPI,
                customPrompt: settings.customSystemPrompt,
                timeout: settings.requestTimeoutSeconds
            )

        case .localLLM:
            return try await translateWithLocalLLM(
                text: text,
                sourceDialect: sourceDialect,
                targetLanguage: targetLanguage,
                config: settings.localLLM,
                customPrompt: settings.customSystemPrompt,
                timeout: settings.requestTimeoutSeconds
            )
        }
    }

    // MARK: - Prompt Builder

    private func buildSystemPrompt(
        sourceDialect: MandarinDialect,
        targetLanguage: TargetLanguage,
        customPrompt: String
    ) -> String {
        let trimmedCustom = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            return trimmedCustom
                .replacingOccurrences(of: "{source}", with: sourceDialect.displayName)
                .replacingOccurrences(of: "{target}", with: targetLanguage.displayName)
        }
        return "You are a real-time subtitle translator. Translate the user's \(sourceDialect.displayName) speech into natural, concise \(targetLanguage.displayName). Output ONLY the translation text with no quotes, explanations, pinyin, or markdown."
    }

    // MARK: - AI API Translation

    private func translateWithAIAPI(
        text: String,
        sourceDialect: MandarinDialect,
        targetLanguage: TargetLanguage,
        config: AIAPIConfig,
        customPrompt: String,
        timeout: Double
    ) async throws -> String {
        let apiKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw TranslationServiceError.missingAPIKey("AI API")
        }
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw TranslationServiceError.missingModel("AI API")
        }

        let systemPrompt = buildSystemPrompt(
            sourceDialect: sourceDialect,
            targetLanguage: targetLanguage,
            customPrompt: customPrompt
        )

        switch config.preset {
        case .openAICompatible:
            return try await callOpenAICompatibleChat(
                baseURL: config.baseURL,
                apiKey: apiKey,
                model: model,
                systemPrompt: systemPrompt,
                userText: text,
                timeout: timeout,
                providerLabel: "AI API"
            )
        case .gemini:
            return try await callGeminiAPI(
                baseURL: config.baseURL,
                apiKey: apiKey,
                model: model,
                systemPrompt: systemPrompt,
                userText: text,
                timeout: timeout
            )
        case .anthropic:
            return try await callAnthropicAPI(
                baseURL: config.baseURL,
                apiKey: apiKey,
                model: model,
                systemPrompt: systemPrompt,
                userText: text,
                timeout: timeout
            )
        }
    }

    // MARK: - Local LLM Translation

    private func translateWithLocalLLM(
        text: String,
        sourceDialect: MandarinDialect,
        targetLanguage: TargetLanguage,
        config: LocalLLMConfig,
        customPrompt: String,
        timeout: Double
    ) async throws -> String {
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw TranslationServiceError.missingModel("Local LLM")
        }

        let systemPrompt = buildSystemPrompt(
            sourceDialect: sourceDialect,
            targetLanguage: targetLanguage,
            customPrompt: customPrompt
        )

        let effectiveUserText = config.instantNoThinkMode ? "\(text) /no_think" : text

        // For Ollama, prefer native /api/chat so `think: false` and `keep_alive` are natively honored by Qwen3.
        if config.preset == .ollama {
            return try await callOllamaNativeChat(
                baseURL: config.baseURL,
                model: model,
                systemPrompt: systemPrompt,
                userText: effectiveUserText,
                timeout: timeout,
                disableThinking: config.instantNoThinkMode
            )
        }

        return try await callOpenAICompatibleChat(
            baseURL: config.baseURL,
            apiKey: config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model,
            systemPrompt: systemPrompt,
            userText: effectiveUserText,
            timeout: timeout,
            providerLabel: "Local LLM",
            disableThinking: false
        )
    }

    // MARK: - Ollama Native Chat (/api/chat)

    private func callOllamaNativeChat(
        baseURL: String,
        model: String,
        systemPrompt: String,
        userText: String,
        timeout: Double,
        disableThinking: Bool
    ) async throws -> String {
        let host = LocalQwenManager.ollamaHostURL(from: baseURL)
        guard let url = URL(string: "\(host)/api/chat") else {
            throw TranslationServiceError.invalidEndpointURL("\(host)/api/chat")
        }

        var request = URLRequest(url: url, timeoutInterval: max(3, timeout))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = [
            "model": model,
            "stream": false,
            "keep_alive": "15m",
            "options": [
                "temperature": 0.2
            ],
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userText]
            ]
        ]
        if disableThinking {
            body["think"] = false
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateHTTPResponse(response, data: data)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw TranslationServiceError.invalidResponseFormat("Ollama (\(model))")
        }

        let cleaned = cleanLLMOutput(content)
        guard !cleaned.isEmpty else {
            throw TranslationServiceError.emptyResponse("Ollama (\(model))")
        }
        return cleaned
    }

    // MARK: - HTTP Clients

    private func callOpenAICompatibleChat(
        baseURL: String,
        apiKey: String,
        model: String,
        systemPrompt: String,
        userText: String,
        timeout: Double,
        providerLabel: String,
        disableThinking: Bool = false
    ) async throws -> String {
        let cleanBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let endpointString: String
        if cleanBase.hasSuffix("/chat/completions") {
            endpointString = cleanBase
        } else {
            endpointString = "\(cleanBase)/chat/completions"
        }

        guard let url = URL(string: endpointString) else {
            throw TranslationServiceError.invalidEndpointURL(endpointString)
        }

        var request = URLRequest(url: url, timeoutInterval: max(3, timeout))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        var body: [String: Any] = [
            "model": model,
            "temperature": 0.2,
            "stream": false,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userText]
            ]
        ]
        if disableThinking {
            body["think"] = false
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateHTTPResponse(response, data: data)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw TranslationServiceError.invalidResponseFormat(providerLabel)
        }

        let cleaned = cleanLLMOutput(content)
        guard !cleaned.isEmpty else {
            throw TranslationServiceError.emptyResponse(providerLabel)
        }
        return cleaned
    }

    private func callGeminiAPI(
        baseURL: String,
        apiKey: String,
        model: String,
        systemPrompt: String,
        userText: String,
        timeout: Double
    ) async throws -> String {
        let cleanBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let modelPath = model.hasPrefix("models/") ? model : "models/\(model)"
        let encodedKey = apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? apiKey
        let endpointString = "\(cleanBase)/\(modelPath):generateContent?key=\(encodedKey)"

        guard let url = URL(string: endpointString) else {
            throw TranslationServiceError.invalidEndpointURL(cleanBase)
        }

        var request = URLRequest(url: url, timeoutInterval: max(3, timeout))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "system_instruction": [
                "parts": [["text": systemPrompt]]
            ],
            "contents": [
                [
                    "role": "user",
                    "parts": [["text": userText]]
                ]
            ],
            "generationConfig": [
                "temperature": 0.2
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateHTTPResponse(response, data: data)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let firstCandidate = candidates.first,
              let content = firstCandidate["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let text = parts.compactMap({ $0["text"] as? String }).first else {
            throw TranslationServiceError.invalidResponseFormat("Gemini API")
        }

        let cleaned = cleanLLMOutput(text)
        guard !cleaned.isEmpty else {
            throw TranslationServiceError.emptyResponse("Gemini API")
        }
        return cleaned
    }

    private func callAnthropicAPI(
        baseURL: String,
        apiKey: String,
        model: String,
        systemPrompt: String,
        userText: String,
        timeout: Double
    ) async throws -> String {
        let cleanBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let endpointString = cleanBase.hasSuffix("/messages") ? cleanBase : "\(cleanBase)/messages"

        guard let url = URL(string: endpointString) else {
            throw TranslationServiceError.invalidEndpointURL(endpointString)
        }

        var request = URLRequest(url: url, timeoutInterval: max(3, timeout))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let body: [String: Any] = [
            "model": model,
            "max_tokens": 512,
            "temperature": 0.2,
            "system": systemPrompt,
            "messages": [
                ["role": "user", "content": userText]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateHTTPResponse(response, data: data)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]],
              let text = content.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String else {
            throw TranslationServiceError.invalidResponseFormat("Anthropic API")
        }

        let cleaned = cleanLLMOutput(text)
        guard !cleaned.isEmpty else {
            throw TranslationServiceError.emptyResponse("Anthropic API")
        }
        return cleaned
    }

    private func validateHTTPResponse(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200...299).contains(http.statusCode) else {
            // Try to extract structured error message from JSON if available
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let errObj = json["error"] as? [String: Any], let msg = errObj["message"] as? String {
                    throw TranslationServiceError.httpError(statusCode: http.statusCode, message: msg)
                }
                if let errStr = json["error"] as? String {
                    throw TranslationServiceError.httpError(statusCode: http.statusCode, message: errStr)
                }
                if let msg = json["message"] as? String {
                    throw TranslationServiceError.httpError(statusCode: http.statusCode, message: msg)
                }
            }
            let raw = String(data: data, encoding: .utf8) ?? ""
            throw TranslationServiceError.httpError(statusCode: http.statusCode, message: raw)
        }
    }

    /// Strips `<think>...</think>` reasoning blocks (including unclosed `<think>` blocks)
    /// and surrounding whitespace.
    private func cleanLLMOutput(_ raw: String) -> String {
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

    // MARK: - Local Model Discovery

    /// Queries `/v1/models` (OpenAI-compatible / LM Studio / Ollama) and falls back to Ollama's `/api/tags`.
    static func fetchLocalModels(baseURL: String, apiKey: String = "") async throws -> [String] {
        let cleanBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        // 1. Try OpenAI-compatible /models endpoint
        let modelsURLString = cleanBase.hasSuffix("/v1") ? "\(cleanBase)/models" : "\(cleanBase)/v1/models"
        if let url = URL(string: modelsURLString) {
            var request = URLRequest(url: url, timeoutInterval: 6)
            if !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            if let (data, response) = try? await URLSession.shared.data(for: request),
               let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let items = json["data"] as? [[String: Any]] {
                let ids = items.compactMap { $0["id"] as? String }.sorted()
                if !ids.isEmpty {
                    return ids
                }
            }
        }

        // 2. Fallback to Ollama native /api/tags
        let hostBase = cleanBase.hasSuffix("/v1") ? String(cleanBase.dropLast(3)) : cleanBase
        guard let tagsURL = URL(string: "\(hostBase)/api/tags") else {
            throw TranslationServiceError.invalidEndpointURL(baseURL)
        }
        let (data, response) = try await URLSession.shared.data(from: tagsURL)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw TranslationServiceError.httpError(statusCode: http.statusCode, message: "Could not list local models")
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let models = json["models"] as? [[String: Any]] {
            return models.compactMap { $0["name"] as? String }.sorted()
        }
        return []
    }
}
