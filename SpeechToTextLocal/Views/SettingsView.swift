import DictationKit
import SwiftUI
import ThumbFreeCore

/// The Mac's dictation settings: models, type as I speak, smart formatting, My words (also on the Flow tab), word
/// fixes, snippets, History, and the session's idle timeout.
struct SettingsView: View {
    @EnvironmentObject private var flow: FlowController
    @Binding var showSetup: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("Speech") {
                    NavigationLink {
                        ModelPickerView()
                    } label: {
                        LabeledContent("Models") {
                            Text(modelsSummary)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    .accessibilityIdentifier("settings.models")

                    Picker("Language", selection: binding(\.language)) {
                        ForEach(SpeechLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }

                Section {
                    Toggle("Type as I speak", isOn: binding(\.typeAsISpeak))
                    Toggle("Show words as I speak", isOn: binding(\.livePreview))
                    Toggle("Smart formatting", isOn: binding(\.smartFormatting))
                    Toggle("Remove filler words", isOn: binding(\.removeFillerWords))
                    Toggle("Spoken punctuation", isOn: binding(\.spokenPunctuation))
                    Toggle("Haptics", isOn: binding(\.haptics))
                } header: {
                    Text("Dictation")
                } footer: {
                    Text("Type as I speak types each phrase at a pause while you keep talking. Smart formatting keeps only a corrected time (\"3 pm, actually 4 pm\") and lays out emails and lists. Spoken punctuation turns \"comma\", \"question mark\" and \"new line\" into symbols.")
                }

                Section {
                    NavigationLink {
                        VocabularyView()
                    } label: {
                        LabeledContent("My words", value: "\(flow.settings.vocabulary.count)")
                    }
                    .accessibilityIdentifier("settings.vocabulary")

                    NavigationLink {
                        PairsView(
                            title: "Word fixes", fromLabel: "Heard", toLabel: "Write",
                            footer: "When a dictation has the heard words, they're written the other way (\"git hub\" → \"GitHub\").",
                            pairs: binding(\.replacements))
                    } label: {
                        LabeledContent("Word fixes", value: "\(flow.settings.replacements.count)")
                    }

                    NavigationLink {
                        PairsView(
                            title: "Snippets", fromLabel: "Say", toLabel: "Type",
                            footer: "Say the trigger on its own and the whole text is typed (\"my address\" → your address).",
                            pairs: binding(\.snippets))
                    } label: {
                        LabeledContent("Snippets", value: "\(flow.settings.snippets.count)")
                    }
                } header: {
                    Text("Words")
                } footer: {
                    Text("My words are written exactly as listed, and given to the Hindi + English models as a hint. They're on the Flow tab too.")
                }

                Section {
                    Picker("End session after", selection: binding(\.sessionIdleMinutes)) {
                        ForEach(FlowSettings.idleMinuteChoices, id: \.self) { minutes in
                            Text(FlowSettings.idleTitle(minutes)).tag(minutes)
                        }
                    }
                    .accessibilityIdentifier("settings.idle")

                    Picker("Longest dictation", selection: binding(\.maxDictationSeconds)) {
                        ForEach(FlowSettings.maxDictationChoices, id: \.self) { seconds in
                            Text("\(seconds / 60) min").tag(seconds)
                        }
                    }
                } header: {
                    Text("Session")
                } footer: {
                    Text("The keyboard's mic turns the microphone on (opening ThumbFree if it's off). It stays on for your next dictation and turns off by itself after this long without one. A dictation still going at the limit is finished and typed.")
                }

                Section {
                    Toggle("Keep history", isOn: binding(\.keepHistory))
                        .accessibilityIdentifier("settings.keepHistory")
                } header: {
                    Text("History")
                } footer: {
                    Text("Dictations are kept on this device for 30 days. Turning this off deletes History.")
                }

                Section {
                    Button("Setup guide") { showSetup = true }
                        .accessibilityIdentifier("settings.setup")
                    NavigationLink("Privacy & data use") { privacyDetails }
                        .accessibilityIdentifier("settings.privacy")
                    LabeledContent("Engine", value: flow.engine.name)
                    LabeledContent("Version", value: Self.version)
                    NavigationLink("Acknowledgements") {
                        AcknowledgementsView()
                    }
                    .accessibilityIdentifier("settings.acknowledgements")
                    #if DEBUG
                    LabeledContent("Test audio", value: AudioPipeline.testAudioURL?.lastPathComponent ?? "Off (microphone)")
                    #endif
                } header: {
                    HStack(spacing: 12) {
                        AppIconImage(size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("ThumbFree")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("Version \(Self.version)")
                                .font(.caption)
                        }
                    }
                    .textCase(nil)
                    .padding(.bottom, 4)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("settings.about")
                } footer: {
                    Text("Speech is turned into text on this device. Dictation does not send your audio to a server.")
                }
            }
            .navigationTitle("Settings")
        }
    }

    private var privacyDetails: some View {
        List {
            if let value = Bundle.main.object(forInfoDictionaryKey: "STTPrivacyPolicyURL") as? String,
               let url = URL(string: value), url.scheme?.lowercased() == "https",
               let host = url.host, !host.isEmpty {
                Link("Publisher's privacy policy", destination: url)
                    .accessibilityIdentifier("privacy.policy")
            }
            Section("Microphone and keyboard") {
                Text("The app turns speech into text on this device. A voice session keeps the microphone active until you end the session or it times out. The keyboard opens ThumbFree only when you tap its mic with the microphone off.")
                Text("You can type without Full Access. Voice and History use Full Access so the keyboard can communicate with the app. Text you insert goes to the app you are typing in.")
            }
            Section("History and copies") {
                Text("Turn off Keep history in Settings to delete saved History, or delete individual entries in History. This does not erase the dictation pad, text already inserted into other apps, or copies on the clipboard.")
                    .accessibilityIdentifier("privacy.history")
            }
        }
        .navigationTitle("Privacy & data use")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var modelsSummary: String {
        SpeechLanguage.allCases.map { "\($0.title) · \(flow.settings.tier(for: $0).title)" }.joined(separator: "\n")
    }

    private func binding<Value>(_ path: WritableKeyPath<FlowSettings, Value>) -> Binding<Value> {
        Binding(
            get: { flow.settings[keyPath: path] },
            set: { value in flow.updateSettings { $0[keyPath: path] = value } })
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

/// My words: names and jargon, written the way they're listed (the Flow tab's list is the same). Picking what you do adds
/// its words.
struct VocabularyView: View {
    @EnvironmentObject private var flow: FlowController
    @State private var newWords = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Add words (comma between them)", text: $newWords)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                        .accessibilityIdentifier("vocabulary.new")
                    Button("Add", action: add)
                        .disabled(newWords.trimmingCharacters(in: .whitespaces).isEmpty || full)
                }
            } footer: {
                Text("Up to \(Vocabulary.maxEntries) words or phrases.")
            }

            Section("Words") {
                ForEach(flow.settings.vocabulary, id: \.self) { word in
                    Text(word)
                }
                .onDelete { offsets in
                    flow.updateSettings { $0.vocabulary.remove(atOffsets: offsets) }
                }
            }

            Section {
                Picker("What do you do?", selection: Binding(
                    get: { flow.settings.profession ?? "" },
                    set: { role in addRole(role) })
                ) {
                    Text("Not set").tag("")
                    ForEach(Professions.all.map(\.role), id: \.self) { Text($0).tag($0) }
                }
            } footer: {
                Text("Adds names and jargon from your field. Nothing is removed.")
            }

            Section {
                Button("Restore the default words") {
                    flow.updateSettings {
                        $0.vocabulary = Vocabulary.parse(
                            ($0.vocabulary + FlowSettings.defaultVocabulary).joined(separator: "\n"))
                    }
                }
            }
        }
        .navigationTitle("My words")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
    }

    private var full: Bool { flow.settings.vocabulary.count >= Vocabulary.maxEntries }

    private func add() {
        flow.addWords(newWords)
        newWords = ""
    }

    private func addRole(_ role: String) {
        flow.updateSettings {
            $0.profession = role.isEmpty ? nil : role
            if !role.isEmpty {
                $0.vocabulary = Vocabulary.parse(Professions.addTo($0.vocabulary.joined(separator: "\n"), role))
            }
        }
    }
}

/// Word fixes and snippets: "from → to" pairs.
struct PairsView: View {
    let title: String
    let fromLabel: String
    let toLabel: String
    let footer: String
    @Binding var pairs: [TextPair]
    @State private var from = ""
    @State private var to = ""

    var body: some View {
        List {
            Section {
                TextField(fromLabel, text: $from)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField(toLabel, text: $to, axis: .vertical)
                    .autocorrectionDisabled()
                Button("Add") {
                    pairs.append(TextPair(from.trimmingCharacters(in: .whitespaces), to))
                    from = ""
                    to = ""
                }
                .disabled(from.trimmingCharacters(in: .whitespaces).isEmpty || to.isEmpty)
            } footer: {
                Text(footer)
            }

            Section {
                ForEach(pairs, id: \.self) { pair in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pair.from)
                            .font(.body.weight(.medium))
                        Text("→ \(pair.to)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                }
                .onDelete { pairs.remove(atOffsets: $0) }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
    }
}
