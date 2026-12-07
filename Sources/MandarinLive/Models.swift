import Foundation
import SwiftUI

enum MandarinDialect: String, CaseIterable, Identifiable, Codable {
    case simplified = "zh-CN"
    case traditional = "zh-TW"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .simplified: return "Mandarin (Simplified · zh-CN)"
        case .traditional: return "Mandarin (Traditional · zh-TW)"
        }
    }

    var shortName: String {
        switch self {
        case .simplified: return "简体 zh-CN"
        case .traditional: return "繁體 zh-TW"
        }
    }

    var sourceLanguage: Locale.Language {
        switch self {
        case .simplified: return Locale.Language(identifier: "zh-Hans")
        case .traditional: return Locale.Language(identifier: "zh-Hant")
        }
    }
}

enum TargetLanguage: String, CaseIterable, Identifiable, Codable {
    case english = "en"
    case japanese = "ja"
    case korean = "ko"
    case spanish = "es"
    case french = "fr"
    case german = "de"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .english: return "English"
        case .japanese: return "Japanese"
        case .korean: return "Korean"
        case .spanish: return "Spanish"
        case .french: return "French"
        case .german: return "German"
        }
    }

    var language: Locale.Language {
        Locale.Language(identifier: rawValue)
    }
}

struct AudioSourceApp: Identifiable, Hashable {
    let id: String // bundleIdentifier or "all"
    let pid: pid_t?
    let name: String
    let bundleIdentifier: String?

    static let allSystemAudio = AudioSourceApp(
        id: "all",
        pid: nil,
        name: "All System Audio",
        bundleIdentifier: nil
    )
}

struct PinyinSyllable: Identifiable, Hashable, Codable {
    let id: UUID
    let text: String
    let tone: Int // 1..4, 5 = neutral, 0 = non-chinese/punctuation

    init(id: UUID = UUID(), text: String, tone: Int) {
        self.id = id
        self.text = text
        self.tone = tone
    }

    var toneColor: Color {
        switch tone {
        case 1: return Color(red: 0.94, green: 0.33, blue: 0.31) // 1st tone: Coral Red
        case 2: return Color(red: 0.25, green: 0.78, blue: 0.45) // 2nd tone: Emerald Green
        case 3: return Color(red: 0.33, green: 0.58, blue: 0.98) // 3rd tone: Sky Blue
        case 4: return Color(red: 0.96, green: 0.65, blue: 0.22) // 4th tone: Amber Orange
        case 5: return Color.secondary                           // Neutral tone
        default: return Color.secondary
        }
    }
}

struct AnnotatedToken: Identifiable, Hashable, Codable {
    let id: UUID
    let surface: String
    let pinyin: String
    let syllables: [PinyinSyllable]
    let isChinese: Bool

    init(
        id: UUID = UUID(),
        surface: String,
        pinyin: String,
        syllables: [PinyinSyllable],
        isChinese: Bool
    ) {
        self.id = id
        self.surface = surface
        self.pinyin = pinyin
        self.syllables = syllables
        self.isChinese = isChinese
    }

    /// Primary tone for tinting single-character or word-level highlights.
    var primaryTone: Int {
        syllables.first?.tone ?? 0
    }
}

struct TranscriptEntry: Identifiable, Codable, Hashable {
    let id: UUID
    let timestamp: Date
    var chinese: String
    var pinyinFull: String
    var tokens: [AnnotatedToken]
    var translation: String
    var translatedBy: String?
    var recognizedBy: String?
    var isSaved: Bool

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        chinese: String,
        pinyinFull: String,
        tokens: [AnnotatedToken],
        translation: String = "",
        translatedBy: String? = nil,
        recognizedBy: String? = nil,
        isSaved: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.chinese = chinese
        self.pinyinFull = pinyinFull
        self.tokens = tokens
        self.translation = translation
        self.translatedBy = translatedBy
        self.recognizedBy = recognizedBy
        self.isSaved = isSaved
    }
}
