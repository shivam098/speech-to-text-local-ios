import Foundation
import ThumbFreeCore

/// A "from → to" pair: a word fix ("git hub" → "GitHub") or a snippet ("my signature" → "Thanks, Shivam").
public struct TextPair: Codable, Equatable, Hashable, Sendable {
    public var from: String
    public var to: String

    public init(_ from: String, _ to: String) {
        self.from = from
        self.to = to
    }
}

/// The dictation settings, shared by the app and the keyboard. The defaults are the Mac's (Jarvis for Mac's
/// `AppSettings` and ThumbFree's), so dictation behaves the same on both.
public struct FlowSettings: Equatable, Sendable {
    public static let defaultVocabulary = ["GitHub Copilot", "vibe coding", "iterate", "pull request", "commit"]
    public static let defaultReplacements = [
        TextPair("git hub", "GitHub"), TextPair("co-pilot", "Copilot"), TextPair("co pilot", "Copilot"),
    ]
    public static let idleMinuteChoices = [5, 15, 60]
    public static let defaultIdleMinutes = 5
    public static let maxDictationChoices = [60, 120, 300, 600]

    /// English or Hindi + English (typed in Roman letters).
    public var language: SpeechLanguage = .english
    /// English: fast (Parakeet 110M), live (Apple's on-device dictation model) or accurate (Parakeet 0.6B).
    public var englishTier: SpeechTier = .fast
    /// Hindi + English: fast (Whisper base) or accurate (Apex).
    public var hindiEnglishTier: SpeechTier = .fast
    /// Type as I speak: each finished phrase is typed at a pause while you go on speaking (ThumbFree's live typing).
    public var typeAsISpeak = true
    /// Show the words in the keyboard as you speak.
    public var livePreview = true
    /// A corrected time keeps only the correction ("3 PM… actually 4 PM"), emails and lists get their layout.
    public var smartFormatting = true
    public var removeFillerWords = true
    /// "comma", "question mark", "new line" become symbols.
    public var spokenPunctuation = true
    /// Words I use often: written the way they're listed, and given to the models as a hint.
    public var vocabulary = FlowSettings.defaultVocabulary
    public var replacements = FlowSettings.defaultReplacements
    public var snippets: [TextPair] = []
    /// "What do you do?": the role whose words were added to `vocabulary`.
    public var profession: String?
    /// Each dictation's text is kept on this iPhone for 30 days. Turning it off deletes History.
    public var keepHistory = true
    /// A recording still going after this long is finished and typed, so the mic can't stay on by mistake.
    public var maxDictationSeconds = 600
    /// A flow session with no dictation for this long ends, and the mic turns off: the keyboard starts one when it's
    /// needed, so nobody has to remember to end it.
    public var sessionIdleMinutes = FlowSettings.defaultIdleMinutes
    /// A tap of haptic feedback when a dictation starts and ends.
    public var haptics = true
    public var onboardingDone = false

    public init() {}

    /// The tier used for a language: Hindi + English has no live model, so its "live" is the fast one.
    public func tier(for language: SpeechLanguage) -> SpeechTier {
        let tier = language == .english ? englishTier : hindiEnglishTier
        return language.tiers.contains(tier) ? tier : .fast
    }

    public var currentTier: SpeechTier { tier(for: language) }

    public mutating func setTier(_ tier: SpeechTier, for language: SpeechLanguage) {
        guard language.tiers.contains(tier) else { return }
        if language == .english {
            englishTier = tier
        } else {
            hindiEnglishTier = tier
        }
    }

    /// What the formatter does with these settings.
    public var dictationOptions: DictationOptions {
        DictationOptions(
            removeFillerWords: removeFillerWords,
            spokenPunctuation: spokenPunctuation,
            replacements: replacements.map { (key: $0.from, value: $0.to) },
            snippets: snippets.map { (key: $0.from, value: $0.to) })
    }

    /// The idle timeout as one of the offered choices (the default for anything else).
    public var sessionIdleSeconds: TimeInterval {
        let minutes = FlowSettings.idleMinuteChoices.contains(sessionIdleMinutes)
            ? sessionIdleMinutes : FlowSettings.defaultIdleMinutes
        return TimeInterval(minutes * 60)
    }

    /// 10 s to 10 min (the Mac's default and the most offered).
    public var maxDictation: TimeInterval { TimeInterval(min(max(maxDictationSeconds, 10), 600)) }
}

/// The settings in the App Group's user defaults, one key per setting, so the keyboard switching the language never
/// overwrites a change the app made meanwhile (and the other way round).
public final class SettingsStore: @unchecked Sendable {
    enum Key: String, CaseIterable {
        case language, englishTier, hindiEnglishTier, typeAsISpeak, livePreview, smartFormatting, removeFillerWords
        case spokenPunctuation, vocabulary, replacements, snippets, profession, keepHistory, maxDictationSeconds
        case sessionIdleMinutes, haptics, onboardingDone
    }

    /// Written by the keyboard each time it shows with Full Access: how the app knows Full Access is on.
    static let keyboardFullAccessKey = "keyboardFullAccessSeenAt"
    static let keyboardSeenKey = "keyboardSeenAt"
    static let debugAudioFileKey = "debugAudioFile"
    static let keyboardHandledResultsKey = "keyboardHandledResults"
    static let keyboardLaunchKey = "keyboardLaunch"
    private static let keyboardLanguageChangeKey = "keyboardLanguageChange"
    /// The most handled results remembered: far more than `FlowSnapshot.results` can hold.
    static let maxHandledResults = 50

    public let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The App Group's settings (the app's own without the App Group).
    public static var shared: SettingsStore { SettingsStore(defaults: AppGroup.sharedDefaults ?? .standard) }

    public func load() -> FlowSettings {
        var s = FlowSettings()
        s.language = storedKeyboardLanguage().language

        if let raw = defaults.string(forKey: Key.englishTier.rawValue), let value = SpeechTier(rawValue: raw) {
            s.englishTier = value
        }

        if let raw = defaults.string(forKey: Key.hindiEnglishTier.rawValue), let value = SpeechTier(rawValue: raw),
           SpeechLanguage.hindiEnglish.tiers.contains(value) {
            s.hindiEnglishTier = value
        }

        s.typeAsISpeak = bool(.typeAsISpeak, s.typeAsISpeak)
        s.livePreview = bool(.livePreview, s.livePreview)
        s.smartFormatting = bool(.smartFormatting, s.smartFormatting)
        s.removeFillerWords = bool(.removeFillerWords, s.removeFillerWords)
        s.spokenPunctuation = bool(.spokenPunctuation, s.spokenPunctuation)
        if let text = defaults.string(forKey: Key.vocabulary.rawValue) {
            s.vocabulary = Vocabulary.parse(text)
        }

        s.replacements = pairs(.replacements) ?? s.replacements
        s.snippets = pairs(.snippets) ?? s.snippets
        s.profession = defaults.string(forKey: Key.profession.rawValue)
        s.keepHistory = bool(.keepHistory, s.keepHistory)
        s.maxDictationSeconds = int(.maxDictationSeconds, s.maxDictationSeconds)
        s.sessionIdleMinutes = int(.sessionIdleMinutes, s.sessionIdleMinutes)
        s.haptics = bool(.haptics, s.haptics)
        s.onboardingDone = bool(.onboardingDone, s.onboardingDone)
        return s
    }

    /// Writes the settings that differ from `base`: what the caller had before its change (by default, what's stored
    /// now). With a base, a setting changed elsewhere meanwhile (the keyboard's language key) stays as it was set there.
    public func save(_ settings: FlowSettings, changedFrom base: FlowSettings? = nil) {
        let current = base ?? load()
        func set<T: Equatable>(_ key: Key, _ value: KeyPath<FlowSettings, T>, _ stored: () -> Any?) {
            if current[keyPath: value] != settings[keyPath: value] {
                defaults.set(stored(), forKey: key.rawValue)
            }
        }

        if current.language != settings.language {
            defaults.set(settings.language.rawValue, forKey: Key.language.rawValue)
            // A newer explicit setting in the app supersedes the keyboard's outstanding choice.
            defaults.removeObject(forKey: Self.keyboardLanguageChangeKey)
        }
        set(.englishTier, \.englishTier) { settings.englishTier.rawValue }
        set(.hindiEnglishTier, \.hindiEnglishTier) { settings.hindiEnglishTier.rawValue }
        set(.typeAsISpeak, \.typeAsISpeak) { settings.typeAsISpeak }
        set(.livePreview, \.livePreview) { settings.livePreview }
        set(.smartFormatting, \.smartFormatting) { settings.smartFormatting }
        set(.removeFillerWords, \.removeFillerWords) { settings.removeFillerWords }
        set(.spokenPunctuation, \.spokenPunctuation) { settings.spokenPunctuation }
        set(.vocabulary, \.vocabulary) { settings.vocabulary.joined(separator: "\n") }
        set(.replacements, \.replacements) { settings.replacements.map { [$0.from, $0.to] } }
        set(.snippets, \.snippets) { settings.snippets.map { [$0.from, $0.to] } }
        if current.profession != settings.profession {
            defaults.set(settings.profession, forKey: Key.profession.rawValue)
        }

        set(.keepHistory, \.keepHistory) { settings.keepHistory }
        set(.maxDictationSeconds, \.maxDictationSeconds) { settings.maxDictationSeconds }
        set(.sessionIdleMinutes, \.sessionIdleMinutes) { settings.sessionIdleMinutes }
        set(.haptics, \.haptics) { settings.haptics }
        set(.onboardingDone, \.onboardingDone) { settings.onboardingDone }
    }

    /// Changes some settings, keeping whatever else is stored now.
    public func update(_ change: (inout FlowSettings) -> Void) {
        var settings = load()
        change(&settings)
        save(settings)
    }

    /// Back to the defaults (the onboarding flag included).
    public func reset() {
        for key in Key.allCases {
            defaults.removeObject(forKey: key.rawValue)
        }

        defaults.removeObject(forKey: Self.keyboardFullAccessKey)
        defaults.removeObject(forKey: Self.keyboardSeenKey)
        defaults.removeObject(forKey: Self.keyboardLanguageChangeKey)
        defaults.removeObject(forKey: Self.keyboardLaunchKey)
    }

    // MARK: Written by the keyboard

    private func storedKeyboardLanguage() -> KeyboardLanguage {
        if let data = defaults.data(forKey: Self.keyboardLanguageChangeKey),
           let outstanding = try? JSONDecoder().decode(KeyboardLanguage.self, from: data) {
            return outstanding
        }
        let saved = defaults.string(forKey: Key.language.rawValue).flatMap(SpeechLanguage.init(rawValue:))
        return KeyboardLanguage(saved ?? .english)
    }

    /// Restores the latest choice on every keyboard (including a replacement extension process) and persists the
    /// command identity *before* the caller sends it. Normal reads and repeated snapshots don't write preferences.
    public func keyboardLanguage(
        with snapshot: FlowSnapshot?, togglingFrom displayed: SpeechLanguage? = nil, now: Date = Date()
    ) -> (language: SpeechLanguage, command: FlowCommand?) {
        let previous = storedKeyboardLanguage()
        var state = displayed.map(KeyboardLanguage.init) ?? previous
        let command = displayed == nil ? state.sync(with: snapshot, now: now) : state.toggle(with: snapshot, now: now)
        if state.hasPendingChoice, state != previous, let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: Self.keyboardLanguageChangeKey)
        }
        if displayed != nil {
            defaults.set(state.language.rawValue, forKey: Key.language.rawValue)
        } else if previous.hasPendingChoice && !state.hasPendingChoice {
            // The tap already saved the preference. The snapshot carrying its receipt may describe another dictation.
            defaults.removeObject(forKey: Self.keyboardLanguageChangeKey)
        }
        return (state.language, command)
    }

    /// The keyboard was shown; with Full Access it can write here, so `keyboardHasFullAccess` turns true.
    public func noteKeyboardShown(hasFullAccess: Bool, now: Date = Date()) {
        defaults.set(now.timeIntervalSince1970, forKey: Self.keyboardSeenKey)
        if hasFullAccess {
            defaults.set(now.timeIntervalSince1970, forKey: Self.keyboardFullAccessKey)
        } else {
            defaults.removeObject(forKey: Self.keyboardFullAccessKey)
        }
    }

    /// The keyboard has been seen with Full Access since it was last seen without it.
    public var keyboardHasFullAccess: Bool { defaults.object(forKey: Self.keyboardFullAccessKey) != nil }

    public var keyboardLastSeen: Date? {
        let value = defaults.double(forKey: Self.keyboardSeenKey)
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    /// Keyboard dictations a keyboard typed, or whose "Insert" offer was dismissed: never offered again, also not by a
    /// keyboard process started later.
    public func handledResults() -> Set<UUID> {
        Set((defaults.stringArray(forKey: Self.keyboardHandledResultsKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    public func noteHandled(_ requestID: UUID) {
        var ids = (defaults.stringArray(forKey: Self.keyboardHandledResultsKey) ?? []).filter {
            $0 != requestID.uuidString
        }
        ids.append(requestID.uuidString)
        defaults.set(Array(ids.suffix(Self.maxHandledResults)), forKey: Self.keyboardHandledResultsKey)
    }

    /// The dictation the keyboard last opened the app for (`KeyboardLaunch`), until that keyboard is done with it.
    public var keyboardLaunch: KeyboardLaunch? {
        guard let data = defaults.data(forKey: Self.keyboardLaunchKey) else { return nil }
        return try? JSONDecoder().decode(KeyboardLaunch.self, from: data)
    }

    /// Written before the keyboard opens the app, replacing any older one.
    public func saveKeyboardLaunch(_ launch: KeyboardLaunch) {
        guard let data = try? JSONEncoder().encode(launch) else { return }
        defaults.set(data, forKey: Self.keyboardLaunchKey)
    }

    /// The keyboard is done with this dictation (typed, cancelled or given up): a newer launch is left alone.
    public func clearKeyboardLaunch(_ requestID: UUID) {
        guard keyboardLaunch?.requestID == requestID else { return }
        defaults.removeObject(forKey: Self.keyboardLaunchKey)
    }

    // MARK: DEBUG audio input

    /// DEBUG builds only: an audio file (a name in DebugAudio, or a full path) that stands in for the microphone.
    public var debugAudioFile: String? {
        get { defaults.string(forKey: Self.debugAudioFileKey) }
        set { defaults.set(newValue, forKey: Self.debugAudioFileKey) }
    }

    // MARK: Helpers

    private func bool(_ key: Key, _ fallback: Bool) -> Bool {
        defaults.object(forKey: key.rawValue) == nil ? fallback : defaults.bool(forKey: key.rawValue)
    }

    private func int(_ key: Key, _ fallback: Int) -> Int {
        defaults.object(forKey: key.rawValue) == nil ? fallback : defaults.integer(forKey: key.rawValue)
    }

    private func pairs(_ key: Key) -> [TextPair]? {
        guard let raw = defaults.array(forKey: key.rawValue) as? [[String]] else { return nil }
        return raw.compactMap { $0.count == 2 ? TextPair($0[0], $0[1]) : nil }
    }
}
