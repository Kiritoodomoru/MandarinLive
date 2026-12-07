import Foundation

// MARK: - Translation Service Providers

enum TranslationProvider: String, CaseIterable, Identifiable, Codable {
    case off = "off"
    case apple = "apple"
    case aiAPI = "ai_api"
    case localLLM = "local_llm"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "Off (Recognition Only)"
        case .apple: return "Apple Translation"
        case .aiAPI: return "AI API"
        case .localLLM: return "Local LLM (Qwen3)"
        }
    }

    var shortName: String {
        switch self {
        case .off: return "No Translate"
        case .apple: return "Apple"
        case .aiAPI: return "AI API"
        case .localLLM: return "Qwen3 LLM"
        }
    }

    var systemImage: String {
        switch self {
        case .off: return "nosign"
        case .apple: return "apple.logo"
        case .aiAPI: return "cloud"
        case .localLLM: return "desktopcomputer"
        }
    }
}

enum FallbackProvider: String, CaseIterable, Identifiable, Codable {
    case none = "none"
    case apple = "apple"
    case aiAPI = "ai_api"
    case localLLM = "local_llm"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "None (No Fallback)"
        case .apple: return "Apple Translation"
        case .aiAPI: return "AI API"
        case .localLLM: return "Local LLM"
        }
    }

    var shortName: String {
        switch self {
        case .none: return "None"
        case .apple: return "Apple"
        case .aiAPI: return "AI API"
        case .localLLM: return "Local LLM"
        }
    }

    var asProvider: TranslationProvider? {
        switch self {
        case .none: return nil
        case .apple: return .apple
        case .aiAPI: return .aiAPI
        case .localLLM: return .localLLM
        }
    }
}

// MARK: - AI API Presets

enum AIAPIPreset: String, CaseIterable, Identifiable, Codable {
    case openAICompatible = "openai"
    case gemini = "gemini"
    case anthropic = "anthropic"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAICompatible: return "OpenAI-Compatible (OpenAI / DeepSeek / OpenRouter / Groq)"
        case .gemini: return "Google Gemini API"
        case .anthropic: return "Anthropic Claude API"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openAICompatible: return "https://api.openai.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .anthropic: return "https://api.anthropic.com/v1"
        }
    }

    var defaultModel: String {
        switch self {
        case .openAICompatible: return "gpt-4o-mini"
        case .gemini: return "gemini-2.5-flash"
        case .anthropic: return "claude-3-5-haiku-latest"
        }
    }
}

// MARK: - Local LLM Presets

enum LocalLLMPreset: String, CaseIterable, Identifiable, Codable {
    case ollama = "ollama"
    case lmStudio = "lm_studio"
    case customOpenAI = "custom_openai"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ollama: return "Ollama (localhost:11434)"
        case .lmStudio: return "LM Studio (localhost:1234)"
        case .customOpenAI: return "Custom OpenAI-Compatible Server"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .ollama: return "http://localhost:11434/v1"
        case .lmStudio: return "http://localhost:1234/v1"
        case .customOpenAI: return "http://127.0.0.1:8080/v1"
        }
    }

    var defaultModel: String {
        switch self {
        case .ollama: return "qwen3:4b"
        case .lmStudio: return "local-model"
        case .customOpenAI: return "local-model"
        }
    }
}

// MARK: - Persisted Settings

struct AIAPIConfig: Codable, Equatable {
    var preset: AIAPIPreset = .openAICompatible
    var baseURL: String = AIAPIPreset.openAICompatible.defaultBaseURL
    var model: String = AIAPIPreset.openAICompatible.defaultModel
    var apiKey: String = ""
}

struct LocalLLMConfig: Codable, Equatable {
    var preset: LocalLLMPreset = .ollama
    var baseURL: String = LocalLLMPreset.ollama.defaultBaseURL
    var model: String = LocalLLMPreset.ollama.defaultModel
    var apiKey: String = ""
    var instantNoThinkMode: Bool = true

    enum CodingKeys: String, CodingKey {
        case preset, baseURL, model, apiKey, instantNoThinkMode
    }

    init(
        preset: LocalLLMPreset = .ollama,
        baseURL: String = LocalLLMPreset.ollama.defaultBaseURL,
        model: String = LocalLLMPreset.ollama.defaultModel,
        apiKey: String = "",
        instantNoThinkMode: Bool = true
    ) {
        self.preset = preset
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.instantNoThinkMode = instantNoThinkMode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preset = try container.decodeIfPresent(LocalLLMPreset.self, forKey: .preset) ?? .ollama
        baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? preset.defaultBaseURL
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? preset.defaultModel
        apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        instantNoThinkMode = try container.decodeIfPresent(Bool.self, forKey: .instantNoThinkMode) ?? true
    }
}

struct TranslationSettings: Codable, Equatable {
    var primaryProvider: TranslationProvider = .apple
    var fallbackProvider: FallbackProvider = .none
    var aiAPI: AIAPIConfig = AIAPIConfig()
    var localLLM: LocalLLMConfig = LocalLLMConfig()
    var translateLivePartialsForLLM: Bool = false
    var requestTimeoutSeconds: Double = 15.0
    var customSystemPrompt: String = ""

    /// Effective fallback provider (nil if primary is off, fallback is none, or identical to primary).
    var effectiveFallback: TranslationProvider? {
        guard primaryProvider != .off,
              let fallback = fallbackProvider.asProvider,
              fallback != primaryProvider else {
            return nil
        }
        return fallback
    }

    static let settingsURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("MandarinLive", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("translation_settings.json")
    }()

    static func load() -> TranslationSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let decoded = try? JSONDecoder().decode(TranslationSettings.self, from: data) else {
            return TranslationSettings()
        }
        return decoded
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self) else { return }
        do {
            try data.write(to: Self.settingsURL, options: .atomic)
            // Restrict permissions to owner read/write since API keys may be stored here
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: 0o600)],
                ofItemAtPath: Self.settingsURL.path
            )
        } catch {
            // Ignore write errors silently
        }
    }
}

// MARK: - Translation Result

struct TranslationOutcome: Sendable {
    let translatedText: String
    let usedProvider: TranslationProvider
    let usedFallback: Bool
    let primaryErrorDescription: String?
    let latencyMs: Int
}
