import Foundation

public enum SpeechLanguage: String, Codable, CaseIterable, Sendable {
    case english
    case hindiEnglish

    public var title: String {
        switch self {
        case .english: return "English"
        case .hindiEnglish: return "Hindi + English"
        }
    }
}
